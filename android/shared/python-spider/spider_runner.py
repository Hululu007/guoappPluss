"""糖果 Python 爬虫运行器：宿主桥 / Python 引擎的调用入口。

源码在 android/shared/python-spider，宿主内置兜底与 Python 运行时
模块 APK 同一份（chaquopy sourceSets 指到共享目录），不漂移。
新版 FongMi .py（五入口）与旧版 TVBox .py（init/fetch/regStr 等
老面，见 base/spider.py）同一运行器：入口参数个数按签名截断，
返回 dict/list/str/bytes/None 都容忍，统一转 JSON 字符串。

- ``validate(script_path)``：只编译/加载脚本类并查入口，不实例化、不 init
  （避免触发网络）。注意脚本顶层代码仍会执行，这是加载 .py 的固有行为。
- ``call(script_path, ext, method, args_json, site_key)``：按
  scriptPath+ext+siteKey（+文件 mtime/大小）缓存已 init 的实例，
  init 前注入 siteKey/缓存目录，调用入口，dict/str 结果统一转 JSON。
- ``proxy_dispatch(params_json)``：宿主 9978 服务把
  getProxyUrl 拼出的请求分发回来，按 siteKey/最近播放顺序试
  各实例的 proxy/localProxy，结果转 JSON（正文 base64）给宿主。

args 形态（与 Dart 契约一致）：
homeContent[true]、homeVideoContent[]、categoryContent[tid,pg,true,extendMap]、
detailContent[[id]]、searchContent[key,false,pg]、playerContent[flag,id,[]]。

安全提示：.py 是任意代码，与 App 同进程同权限运行，无沙箱隔离。
"""

import base64
import hashlib
import importlib.util
import inspect
import json
import os
import sys
import threading
import traceback

from base.spider import Spider as _BaseSpider

_ENTRY_METHODS = (
    "homeContent",
    "homeVideoContent",
    "categoryContent",
    "detailContent",
    "searchContent",
    "playerContent",
    # 新版 FongMi 扩展入口与旧版 localProxy（9978 分发走
    # proxy_dispatch，不经 call，这里放行供宿主直调）。
    "action",
    "liveContent",
    "danmaku",
    "proxy",
    "localProxy",
)

# 宿主可直调的控制面（嗅探判定/站点名/依赖清单），不算入口方法，
# validate 不靠它们判定脚本有效。
_EXTRA_METHODS = (
    "getName",
    "getDependence",
    "isVideoFormat",
    "manualVideoCheck",
)

_instances = {}
_locks = {}
_guard = threading.Lock()
# 9978 proxy 路由表：已 init 实例，队首为最近 playerContent 的。
_proxy_instances = []


class SpiderError(Exception):
    """给 Kotlin 侧的简洁中文错误（不带堆栈）。"""


def _fail(action, exc):
    detail = str(exc).strip().splitlines()
    tail = detail[-1][:200] if detail else ""
    suffix = "：" + tail if tail else ""
    raise SpiderError("%s失败（%s）%s" % (action, type(exc).__name__, suffix))


def _load_class(script_path):
    """编译并执行脚本模块，返回其中的 Spider 子类（不实例化）。"""
    if not os.path.isfile(script_path):
        raise SpiderError("Python 脚本不存在：%s" % script_path)
    try:
        with open(script_path, "rb") as handle:
            source = handle.read()
        code = compile(source, script_path, "exec")
    except SyntaxError as exc:
        raise SpiderError(
            "Python 脚本语法错误（第 %s 行）：%s" % (exc.lineno, exc.msg)
        )
    except OSError as exc:
        _fail("读取 Python 脚本", exc)

    # 脚本同目录可能有它自己的依赖模块，放进 sys.path 头部；
    # 每次加载都提到最前，平名 import 优先拿到本脚本目录的版本，
    # 不被先前加载的其它站点同名模块遮挡。
    script_dir = os.path.dirname(os.path.abspath(script_path))
    if script_dir:
        if script_dir in sys.path:
            sys.path.remove(script_dir)
        sys.path.insert(0, script_dir)

    digest = hashlib.md5(os.path.abspath(script_path).encode("utf-8")).hexdigest()[:12]
    module_name = "guoapp_spider_%s" % digest
    spec = importlib.util.spec_from_loader(module_name, loader=None)
    module = importlib.util.module_from_spec(spec)
    module.__file__ = script_path
    sys.modules[module_name] = module
    try:
        exec(code, module.__dict__)
    except Exception as exc:  # 脚本顶层 import/初始化失败
        traceback.print_exc()
        _fail("加载 Python 爬虫", exc)

    found = _find_spider(vars(module), module_name)
    if found is None:
        raise SpiderError("Python 脚本中未找到 Spider 子类：%s" % script_path)
    return found


def _find_spider(namespace, module_name):
    """在脚本命名空间里找 Spider 子类（或已实例化的 Spider）。

    不能只认 ``__module__ == 本模块名``：下载器壳脚本常见形态是
    下载主脚本后 ``exec(main_code, g)`` 再 ``Spider = g["Spider"]``，
    主脚本类定义在 exec 的 globals 里，``__module__`` 是壳给的
    任意名字（"__main__"/下载文件名/builtins），与 runner 的
    模块名无关；依赖拆分时主类也可能在依赖模块里再 import 回来。
    故按优先级找，import 进来的无关类靠后：

    1. 名为 Spider 且定义在本模块的基类子类
    2. 名为 Spider 的基类子类（exec 壳/依赖模块形态）
    3. 定义在本模块的基类子类（类名不是 Spider）
    4. 任意基类子类
    5. 已实例化的 Spider（``Spider = Spider()`` 形态）
    6. 命名空间里模块/dict 值中藏着的 Spider 子类
       （壳 exec 后没赋值回顶层）
    7. 没继承基类、但有入口方法的类（鸭子类型兜底）
    """
    classes = []
    instances = []
    for value in namespace.values():
        if inspect.isclass(value):
            if value is not _BaseSpider and issubclass(value, _BaseSpider):
                classes.append(value)
        elif isinstance(value, _BaseSpider):
            instances.append(value)

    def pick(predicate):
        for candidate in classes:
            if predicate(candidate):
                return candidate
        return None

    found = (
        pick(lambda c: c.__name__ == "Spider"
             and c.__module__ == module_name)
        or pick(lambda c: c.__name__ == "Spider")
        or pick(lambda c: c.__module__ == module_name)
        or (classes[0] if classes else None)
    )
    if found is not None:
        return found
    for instance in instances:
        if type(instance).__name__ == "Spider":
            return instance
    if instances:
        return instances[0]
    # 壳把主脚本 exec 进子模块/dict 后没把 Spider 赋值回顶层。
    for value in namespace.values():
        inner = None
        if inspect.ismodule(value) and value.__name__ != module_name:
            inner = vars(value)
        elif isinstance(value, dict):
            inner = value
        if not inner:
            continue
        for candidate in inner.values():
            if (inspect.isclass(candidate)
                    and candidate is not _BaseSpider
                    and candidate.__name__ == "Spider"
                    and issubclass(candidate, _BaseSpider)):
                return candidate
    for value in namespace.values():
        if (inspect.isclass(value) and value is not _BaseSpider
                and any(hasattr(value, name) for name in _ENTRY_METHODS)):
            return value
    return None


def validate(script_path):
    """只加载类 + 查入口，不实例化、不 init。成功返回 True。

    exec 壳形态下顶层代码本身可能已下载/执行主脚本，这是
    加载 .py 的固有行为，validate 无法避免。
    """
    clazz = _load_class(script_path)
    target = clazz if inspect.isclass(clazz) else type(clazz)
    if inspect.isclass(target) and issubclass(target, _BaseSpider):
        # 基类给每个入口都有默认实现，光 hasattr 恒真；
        # 至少覆写一个入口才算真爬虫（也防选错 helper 子类）。
        overridden = any(
            getattr(target, name, None) is not getattr(_BaseSpider, name, None)
            for name in _ENTRY_METHODS
        )
        if not overridden:
            raise SpiderError(
                "Python 爬虫未覆写任何入口方法（homeContent 等）：%s"
                % script_path)
    elif not any(hasattr(clazz, name) for name in _ENTRY_METHODS):
        raise SpiderError("Python 爬虫未实现入口方法（homeContent 等）：%s" % script_path)
    return True


def _instance(script_path, ext, site_key=""):
    try:
        stat = os.stat(script_path)
        stamp = "%d|%d" % (int(stat.st_mtime), stat.st_size)
    except OSError:
        stamp = "0|0"
    key = "%s|%s|%s|%s" % (script_path, stamp, site_key or "", ext or "")
    with _guard:
        if key in _instances:
            return key, _instances[key]
    clazz = _load_class(script_path)
    try:
        instance = _construct(clazz, ext or "")
        _ensure_base_attrs(instance)
        _inject_host_attrs(instance, script_path, site_key)
        _preload_dependence(instance)
        _call_set_extend_info(instance, ext or "")
        _call_init(instance, ext or "")
    except SpiderError:
        raise
    except Exception as exc:
        traceback.print_exc()
        _fail("初始化 Python 爬虫", exc)
    with _guard:
        # 并发下以先放入的为准，避免同一站点 init 两次。
        existing = _instances.get(key)
        if existing is not None:
            return key, existing
        _instances[key] = instance
        _locks[key] = threading.Lock()
        if all(item is not instance for item in _proxy_instances):
            _proxy_instances.append(instance)
        return key, instance


def _inject_host_attrs(instance, script_path, site_key):
    """init 前注入宿主面：siteKey（缓存隔离/9978 路由）与缓存目录
    （脚本目录旁 .spider-cache/，与脚本同在 App files 下可写）。"""
    try:
        if site_key:
            instance.siteKey = site_key
    except Exception:
        pass
    try:
        script_dir = os.path.dirname(os.path.abspath(script_path))
        instance._cache_dir = os.path.join(script_dir, ".spider-cache")
        # loadModule 靠脚本目录找同目录依赖模块。
        instance._script_path = os.path.abspath(script_path)
        instance._script_dir = script_dir
    except Exception:
        pass


def _preload_dependence(instance):
    """init 前按 getDependence() 预加载依赖模块（旧版执行顺位：
    getDependence 检查 -> siteKey -> init）。

    返回值容忍 list/tuple/单个字符串/None，名字带 .py 也可。
    缺文件只告警不中断：脚本可能在部分入口才用到依赖，
    真正 loadModule 时会抛带已找目录的明确错误。
    """
    getter = getattr(instance, "getDependence", None)
    if getter is None:
        return
    try:
        dependence = getter()
    except Exception:
        traceback.print_exc()
        return
    if not dependence:
        return
    if isinstance(dependence, str):
        dependence = [dependence]
    loader = getattr(instance, "loadModule", None)
    if loader is None:
        return
    for name in dependence:
        if not name:
            continue
        try:
            loader(str(name))
        except Exception as exc:
            print("Python 爬虫依赖模块加载失败（%s）：%s" % (name, exc))


def _call_set_extend_info(instance, ext):
    """子类覆写了 setExtendInfo 时 init 前调用一次（旧壳面）；
    只继承基类默认时不调，免得覆盖构造器已存的 extend。"""
    method = getattr(type(instance), "setExtendInfo", None)
    if method is None or method is getattr(_BaseSpider, "setExtendInfo", None):
        return
    params = _positional_params(getattr(instance, "setExtendInfo"))
    if params == 0:
        instance.setExtendInfo()
    else:
        instance.setExtendInfo(ext)


def _touch_proxy(instance):
    """playerContent 后把实例提到 9978 路由队首（与 jar 侧同序）。"""
    with _guard:
        _proxy_instances[:] = [
            item for item in _proxy_instances if item is not instance
        ]
        _proxy_instances.insert(0, instance)


def _construct(clazz, ext):
    """构造器容忍：无参为主，个别老脚本 __init__(extend) 也接。

    _load_class 也可能返回已实例化的 Spider（壳形态
    ``Spider = Spider()``），原样用，不再构造。
    """
    if not inspect.isclass(clazz):
        return clazz
    params = _positional_params(clazz)
    if params is not None and params >= 1:
        return clazz(ext)
    return clazz()


def _ensure_base_attrs(instance):
    """子类 __init__ 没调 super().__init__() 时补基类默认属性，
    免得 fetch/session/header 因缺 _session 等属性直接崩。"""
    defaults = {
        "extend": "",
        "_session": None,
        "header": {"User-Agent": "Mozilla/5.0 (Linux; Android 13) "
                                 "AppleWebKit/537.36 (KHTML, like Gecko) "
                                 "Chrome/120.0 Mobile Safari/537.36"},
        "_headers": None,
        "proxy_url": "http://127.0.0.1:9978/proxy",
        "siteKey": "",
        "_cache_dir": None,
        "_local_store": None,
        "_dialog": None,
        "_net": None,
        "_js": None,
        "_ttl": {},
        "_script_path": None,
        "_script_dir": None,
        "_loaded_modules": {},
        "cache": {},
    }
    for name, value in defaults.items():
        if not hasattr(instance, name):
            try:
                setattr(instance, name, value)
            except Exception:
                pass


def _call_init(instance, ext):
    """init 容忍：init(extend) / init() / init(context, extend)。"""
    init = getattr(instance, "init", None)
    if init is None:
        return
    params = _positional_params(init)
    if params is None or params == 1:
        init(ext)
    elif params == 0:
        init()
    else:
        # Java 形态 init(context, extend)：Python 侧无 context，传 None。
        init(None, ext)


def _positional_params(func):
    """可位置传入的参数个数；含 *args 时返回 None（视为不限）。"""
    try:
        signature = inspect.signature(func)
    except (TypeError, ValueError):
        return None
    count = 0
    for param in signature.parameters.values():
        if param.kind == inspect.Parameter.VAR_POSITIONAL:
            return None
        if param.kind in (
            inspect.Parameter.POSITIONAL_ONLY,
            inspect.Parameter.POSITIONAL_OR_KEYWORD,
        ):
            count += 1
    return count


def _invoke(instance, method, args):
    func = getattr(instance, method, None)
    if func is None:
        raise SpiderError("Python 爬虫未实现方法：%s" % method)
    values = _adapt_args(method, args)
    params = _positional_params(func)
    if params is not None:
        values = values[:params]
    result = func(*values)
    if method == "danmaku" and not isinstance(result, (list, dict)):
        # danmaku(id, emit) 形态：emit 收集到的弹幕即结果，
        # 返回的停止函数不序列化。直接返回 list/dict 时以返回为准。
        collected = values[1].__self__ if len(values) > 1 else []
        return list(collected)
    return result


def _adapt_args(method, args):
    """把契约 args 规整成入口签名：页码转字符串、extend 保证 dict 等。"""
    args = list(args or [])

    def at(index, fallback):
        return args[index] if index < len(args) and args[index] is not None else fallback

    if method == "homeContent":
        return [bool(at(0, True))]
    if method == "homeVideoContent":
        return []
    if method == "categoryContent":
        extend = at(3, {})
        if not isinstance(extend, dict):
            extend = {}
        return [str(at(0, "")), str(at(1, "1")), bool(at(2, True)), extend]
    if method == "detailContent":
        ids = at(0, [])
        if not isinstance(ids, list):
            ids = [ids]
        return [[str(item) for item in ids]]
    if method == "searchContent":
        return [str(at(0, "")), bool(at(1, False)), str(at(2, "1"))]
    if method == "playerContent":
        vip_flags = at(2, [])
        if not isinstance(vip_flags, list):
            vip_flags = []
        return [str(at(0, "")), str(at(1, "")), [str(item) for item in vip_flags]]
    if method == "action":
        return [str(at(0, ""))]
    if method == "liveContent":
        return [str(at(0, ""))]
    if method == "danmaku":
        # 宿主暂无即时弹幕通道：emit 收集后随结果返回 list。
        collected = []
        return [str(at(0, "")), collected.append]
    if method in ("proxy", "localProxy"):
        param = at(0, {})
        return [param if isinstance(param, dict) else {"param": param}]
    if method == "isVideoFormat":
        return [str(at(0, ""))]
    if method in ("getName", "getDependence", "manualVideoCheck"):
        return []
    raise SpiderError("不支持的爬虫方法：%s" % method)


def call(script_path, ext, method, args_json, site_key=""):
    """调用爬虫入口，返回 JSON 字符串。site_key 为配置里的站点 key，
    注入实例 siteKey（缓存隔离/9978 路由）；旧宿主不传时为空。"""
    if method not in _ENTRY_METHODS and method not in _EXTRA_METHODS:
        raise SpiderError("不支持的爬虫方法：%s" % method)
    try:
        args = json.loads(args_json) if args_json else []
    except (TypeError, ValueError):
        args = []
    key, instance = _instance(script_path, ext, site_key or "")
    if method == "playerContent":
        # 播放地址多半是它用 getProxyUrl 拼的，分片请求优先回它。
        _touch_proxy(instance)
    with _guard:
        lock = _locks.setdefault(key, threading.Lock())
    # 同一实例串行执行：多数 .py 爬虫有内部状态，不是线程安全的。
    with lock:
        try:
            result = _invoke(instance, method, args)
        except SpiderError:
            raise
        except Exception as exc:
            traceback.print_exc()
            _fail("Python 爬虫执行", exc)
    return _result_json(result, method)


def _result_json(result, method=""):
    """入口返回容忍：dict/list 转 JSON，str 原样（应为 JSON 文本），
    bytes 按 utf-8 解，None/标量按空对象，免得宿主解析崩。"""
    if result is None:
        return "{}"
    if isinstance(result, bytes):
        result = result.decode("utf-8", "replace")
    if isinstance(result, bool):
        return "true" if result else "false"
    if isinstance(result, (int, float)):
        return json.dumps(result)
    if isinstance(result, str):
        if method in _EXTRA_METHODS:
            # getName 等控制面返回纯字符串，JSON 编码后给宿主。
            return json.dumps(result, ensure_ascii=False)
        return result if result.strip() else "{}"
    if isinstance(result, (dict, list)):
        try:
            return json.dumps(result, ensure_ascii=False)
        except (TypeError, ValueError):
            # 值里混了 bytes/自定义对象等：降级转字符串再序列化。
            try:
                return json.dumps(
                    result, ensure_ascii=False,
                    default=lambda obj: obj.decode("utf-8", "replace")
                    if isinstance(obj, bytes) else str(obj),
                )
            except (TypeError, ValueError) as exc:
                _fail("Python 爬虫结果序列化", exc)
    return "{}"


def proxy_dispatch(params_json):
    """宿主 9978 /proxy 分发：params 为 query 参数 dict 的 JSON。

    按 siteKey 命中优先、其余最近播放顺序，逐个试覆写了
    proxy/localProxy 的实例（基类默认 404 不参与，免得遮挡
    真正处理者）；首个非空结果胜出。返回 JSON 字符串
    {code, type, body_b64, headers}，无人处理返回空串。
    不加实例锁：爬虫入口内部可能同步请求自己的代理地址，
    加锁会自死锁（与 jar 侧分发同口径）。
    """
    try:
        params = json.loads(params_json) if params_json else {}
    except (TypeError, ValueError):
        params = {}
    if not isinstance(params, dict):
        params = {"param": params}
    params = {str(k): str(v) for k, v in params.items()}
    with _guard:
        instances = list(_proxy_instances)
    site_key = params.get("siteKey") or ""
    if site_key:
        instances.sort(
            key=lambda item: 0
            if getattr(item, "siteKey", "") == site_key
            else 1
        )
    for instance in instances:
        handler = _proxy_handler(instance)
        if handler is None:
            continue
        try:
            params_count = _positional_params(handler)
            result = handler() if params_count == 0 else handler(dict(params))
        except Exception:
            traceback.print_exc()
            continue
        normalized = _proxy_result(result)
        if normalized is not None:
            return json.dumps(normalized, ensure_ascii=False)
    return ""


def _proxy_handler(instance):
    """实例覆写的 proxy/localProxy；只继承基类默认时返回 None。"""
    clazz = type(instance)
    if getattr(clazz, "proxy", None) is not getattr(_BaseSpider, "proxy", None):
        return getattr(instance, "proxy", None)
    if getattr(clazz, "localProxy", None) is not getattr(
        _BaseSpider, "localProxy", None
    ):
        return getattr(instance, "localProxy", None)
    # 没继承基类的脚本：有 proxy/localProxy 就用。
    if not issubclass(clazz, _BaseSpider):
        return getattr(instance, "proxy", None) or getattr(
            instance, "localProxy", None
        )
    return None


def _proxy_result(result):
    """proxy 返回规整：[code, type, body, headers?] / dict / str / bytes。

    None 与 404 空正文视为未处理（继续试下一个实例）。
    """
    if result is None:
        return None
    code, content_type, body, headers = 200, None, result, {}
    if isinstance(result, (list, tuple)):
        if not result:
            return None
        code = result[0] if len(result) > 0 else 200
        content_type = result[1] if len(result) > 1 else None
        body = result[2] if len(result) > 2 else ""
        headers = result[3] if len(result) > 3 else {}
    elif isinstance(result, dict):
        code = result.get("code", result.get("status", 200))
        content_type = result.get("type", result.get("contentType"))
        body = result.get("body", result.get("content", result.get("data", "")))
        headers = result.get("headers") or {}
    payload = _proxy_body_bytes(body)
    try:
        code = int(code)
    except (TypeError, ValueError):
        code = 200
    if code == 404 and not payload:
        return None
    if not content_type:
        content_type = (
            "text/plain; charset=utf-8"
            if isinstance(body, str)
            else "application/octet-stream"
        )
    clean_headers = {}
    if isinstance(headers, dict):
        for name, value in headers.items():
            if name is not None and value is not None:
                if isinstance(value, (list, tuple)):
                    value = ", ".join(str(item) for item in value)
                clean_headers[str(name)] = str(value)
    return {
        "code": code,
        "type": str(content_type),
        "body_b64": base64.b64encode(payload).decode("ascii"),
        "headers": clean_headers,
    }


def _proxy_body_bytes(body):
    if body is None:
        return b""
    if isinstance(body, bytes):
        return body
    if isinstance(body, bytearray):
        return bytes(body)
    if isinstance(body, str):
        return body.encode("utf-8")
    # requests 响应对象 / 文件对象 / 分片迭代器。
    content = getattr(body, "content", None)
    if isinstance(content, (bytes, bytearray)):
        return bytes(content)
    if isinstance(content, str):
        return content.encode("utf-8")
    read = getattr(body, "read", None)
    if callable(read):
        data = read()
        return _proxy_body_bytes(data)
    try:
        chunks = []
        for chunk in body:
            chunks.append(_proxy_body_bytes(chunk))
        return b"".join(chunks)
    except TypeError:
        return str(body).encode("utf-8")


def dispose():
    """释放已 init 实例缓存并逐个 destroy()（解释器本身不关）。"""
    with _guard:
        instances = list(_instances.values())
        _instances.clear()
        _locks.clear()
        _proxy_instances.clear()
    for instance in instances:
        destroy = getattr(instance, "destroy", None)
        if destroy is None:
            continue
        try:
            params = _positional_params(destroy)
            destroy() if params in (0, None) else destroy(None)
        except Exception:
            pass
    return True
