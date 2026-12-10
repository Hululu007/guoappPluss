"""糖果 Python 爬虫运行器：宿主桥 / Python 引擎的调用入口。

源码在 android/shared/python-spider，宿主内置兜底与 Python 运行时
模块 APK 同一份（chaquopy sourceSets 指到共享目录），不漂移。
新版 FongMi .py（五入口）与旧版 TVBox .py（init/fetch/regStr 等
老面，见 base/spider.py）同一运行器：入口参数个数按签名截断，
返回 dict/list/str/bytes/None 都容忍，统一转 JSON 字符串。

- ``validate(script_path)``：只编译/加载脚本类并查入口，不实例化、不 init
  （避免触发网络）。注意脚本顶层代码仍会执行，这是加载 .py 的固有行为。
- ``call(script_path, ext, method, args_json)``：按 scriptPath+ext（+文件
  mtime/大小）缓存已 init 的实例，调用入口，dict/str 结果统一转 JSON 字符串。

args 形态（与 Dart 契约一致）：
homeContent[true]、homeVideoContent[]、categoryContent[tid,pg,true,extendMap]、
detailContent[[id]]、searchContent[key,false,pg]、playerContent[flag,id,[]]。

安全提示：.py 是任意代码，与 App 同进程同权限运行，无沙箱隔离。
"""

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
    # 新版 FongMi 扩展入口与旧版 localProxy：宿主暂未调用，
    # 先放行，宿主接上时引擎不用再改。
    "action",
    "liveContent",
    "proxy",
    "localProxy",
)

_instances = {}
_locks = {}
_guard = threading.Lock()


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

    # 脚本同目录可能有它自己的依赖模块，临时放进 sys.path 头部。
    script_dir = os.path.dirname(os.path.abspath(script_path))
    if script_dir and script_dir not in sys.path:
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

    candidates = []
    for value in vars(module).values():
        if not inspect.isclass(value) or value is _BaseSpider:
            continue
        if value.__module__ != module_name:
            continue  # import 进来的类不算本脚本的爬虫
        if issubclass(value, _BaseSpider):
            candidates.append(value)
    if not candidates:
        # 兜底：没继承基类、但长得像爬虫的类（有入口方法）。
        for value in vars(module).values():
            if not inspect.isclass(value) or value.__module__ != module_name:
                continue
            if any(hasattr(value, name) for name in _ENTRY_METHODS):
                candidates.append(value)
    if not candidates:
        raise SpiderError("Python 脚本中未找到 Spider 子类：%s" % script_path)
    # 优先名为 Spider 的类，其次第一个。
    for candidate in candidates:
        if candidate.__name__ == "Spider":
            return candidate
    return candidates[0]


def validate(script_path):
    """只加载类 + 查入口，不实例化、不 init。成功返回 True。"""
    clazz = _load_class(script_path)
    if not any(hasattr(clazz, name) for name in _ENTRY_METHODS):
        raise SpiderError("Python 爬虫未实现入口方法（homeContent 等）：%s" % script_path)
    return True


def _instance(script_path, ext):
    try:
        stat = os.stat(script_path)
        stamp = "%d|%d" % (int(stat.st_mtime), stat.st_size)
    except OSError:
        stamp = "0|0"
    key = "%s|%s|%s" % (script_path, stamp, ext or "")
    with _guard:
        if key in _instances:
            return key, _instances[key]
    clazz = _load_class(script_path)
    try:
        instance = _construct(clazz, ext or "")
        _ensure_base_attrs(instance)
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
        return key, instance


def _construct(clazz, ext):
    """构造器容忍：无参为主，个别老脚本 __init__(extend) 也接。"""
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
        "proxy_url": "",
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
    return func(*values)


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
    if method in ("proxy", "localProxy"):
        param = at(0, {})
        return [param if isinstance(param, dict) else {"param": param}]
    raise SpiderError("不支持的爬虫方法：%s" % method)


def call(script_path, ext, method, args_json):
    """调用爬虫入口，返回 JSON 字符串。"""
    if method not in _ENTRY_METHODS:
        raise SpiderError("不支持的爬虫方法：%s" % method)
    try:
        args = json.loads(args_json) if args_json else []
    except (TypeError, ValueError):
        args = []
    key, instance = _instance(script_path, ext)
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
    return _result_json(result)


def _result_json(result):
    """入口返回容忍：dict/list 转 JSON，str 原样（应为 JSON 文本），
    bytes 按 utf-8 解，None/标量按空对象，免得宿主解析崩。"""
    if result is None:
        return "{}"
    if isinstance(result, bytes):
        result = result.decode("utf-8", "replace")
    if isinstance(result, str):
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


def dispose():
    """释放已 init 实例缓存并逐个 destroy()（解释器本身不关）。"""
    with _guard:
        instances = list(_instances.values())
        _instances.clear()
        _locks.clear()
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
