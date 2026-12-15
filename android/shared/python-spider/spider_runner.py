"""糖果 Python 爬虫运行器：宿主桥 / Python 引擎的调用入口。

源码在 android/shared/python-spider，安卓内置 Chaquopy 与 PC 内置离线包同一份，不漂移。
新版 FongMi .py（五入口）与旧版 TVBox .py（init/fetch/regStr 等
老面，见 base/spider.py）同一运行器：入口参数个数按签名截断，
返回 dict/list/str/bytes/None 都容忍，统一转 JSON 字符串。

- ``validate(script_path)``：仅 ast.parse/compile 查语法与 Spider
  入口痕迹，绝不 exec 顶层代码——确认安装前校验不能先把未确认
  脚本跑起来（顶层联网/落盘/任意代码）。真加载只发生在 call。
- ``call(script_path, ext, method, args_json, site_key)``：按
  scriptPath+ext+siteKey（+文件 mtime/大小）缓存已 init 的实例，
  init 前注入 siteKey/缓存目录，调用入口，dict/str 结果统一转 JSON。
proxy/localProxy 由 base.spider 的回环随机端口代理服务分发
（getProxyUrl 生成地址），runner 也放行直调。

args 形态（与 Dart 契约一致）：
homeContent[true]、homeVideoContent[]、categoryContent[tid,pg,true,extendMap]、
detailContent[[id]]、searchContent[key,false,pg]、playerContent[flag,id,[]]。

安全提示：.py 是任意代码，与 App 同进程同权限运行，无沙箱隔离。
"""

import ast
import contextlib
import hashlib
import importlib.util
import inspect
import json
import os
import sys
import tempfile
import threading
import traceback
from collections import OrderedDict

from base.spider import Spider as _BaseSpider


def _install_java_stub():
    """PC/无 Chaquopy 时给 `java` 垫片：脚本顶层无保护
    `from java import jclass`（实测 py.json PDF阅读）不再整站
    加载失败，非 Java 功能照常跑；真调用 jclass 时抛明确错误，
    脚本自身的 try/except 降级分支也能接住。安卓 Chaquopy
    自带真 java 模块，import 成功时不注入、不遮挡。"""
    if "java" in sys.modules:
        return
    try:
        import java  # noqa: F401
        return
    except Exception:
        pass
    import types

    def _unavailable(*args, **kwargs):
        raise RuntimeError("当前平台无 Java 桥（java.jclass 不可用）")

    stub = types.ModuleType("java")
    stub.jclass = _unavailable
    stub.dynamic_proxy = _unavailable
    stub.cast = lambda cls, obj: obj
    stub.jarray = _unavailable
    lang = types.ModuleType("java.lang")
    for name in ("Runnable", "Thread", "String", "Object", "System"):
        setattr(lang, name, type(name, (), {}))
    stub.lang = lang
    sys.modules.setdefault("java", stub)
    sys.modules.setdefault("java.lang", lang)


_install_java_stub()

_ENTRY_METHODS = (
    "homeContent",
    "homeVideoContent",
    "categoryContent",
    "detailContent",
    "searchContent",
    "playerContent",
    # 新版 FongMi 扩展入口；proxy/localProxy 放行供直调，
    # 本地代理服务在 base.spider 内分发。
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

# 实例/类缓存有界 LRU：此前每用一个站就永久驻留一个已 init
# 实例（session/缓存/代理服务线程全留着），接口里 20 个
# Python 站轮着点开后 Chaquopy 堆只涨不落，播放时再叠
# Exo 缓冲+Go 预取，低内存机被系统杀进程闪退。超限淘汰
# 最久未用且当前空闲的实例并 destroy 释放。
_MAX_INSTANCES = 8
_MAX_CLASSES = 16
_instances = OrderedDict()
_locks = {}
_guard = threading.Lock()
# 脚本类缓存：首次 call exec 顶层后缓存类，后续 call 复用。
# 加载器形态脚本顶层会联网下载主脚本，每次 exec 都重下是导入
# 超时/识别失败的主因之一；按路径+mtime+大小缓存，文件变了重载。
# validate 不进此缓存：它不 exec，只做静态检查。
_classes = OrderedDict()
_load_lock = threading.Lock()
_create_lock = threading.Lock()
# 锁等待上限：坏脚本在顶层/init/入口挂死时，等待同一把锁的
# 其他站不能无限占住宿主线程池排队；等满即报超时释放线程，
# 挂死的那次由宿主超时废弃线程/杀进程，熔断后快速失败。
_LOCK_WAIT_SECONDS = 55.0


@contextlib.contextmanager
def _acquire(lock, what):
    if not lock.acquire(timeout=_LOCK_WAIT_SECONDS):
        raise SpiderError("Python 爬虫%s等待超时，已跳过该站点" % what)
    try:
        yield
    finally:
        lock.release()


class SpiderError(Exception):
    """给 Kotlin 侧的简洁中文错误（不带堆栈）。"""


def _fail(action, exc):
    detail = str(exc).strip().splitlines()
    tail = detail[-1][:200] if detail else ""
    suffix = "：" + tail if tail else ""
    raise SpiderError("%s失败（%s）%s" % (action, type(exc).__name__, suffix))


def _load_class(script_path):
    """编译并执行脚本模块，返回其中的 Spider 子类（不实例化）。

    串行加载：exec 期间要改 sys.path 并注册模块，批量导入并发
    执行会互相串扰（平名 import 拿到别站的同名依赖）。
    结果按路径+mtime+大小缓存，首次 call exec 后后续不再
    重复执行顶层（加载器脚本不再二次联网下载主脚本）。
    """
    try:
        stat = os.stat(script_path)
        stamp = (os.path.abspath(script_path), int(stat.st_mtime),
                 stat.st_size)
    except OSError:
        stamp = None
    if stamp is not None:
        with _guard:
            cached = _classes.get(stamp)
            if cached is not None:
                _classes.move_to_end(stamp)
        if cached is not None:
            return cached
    with _acquire(_load_lock, "加载"):
        if stamp is not None:
            with _guard:
                cached = _classes.get(stamp)
                if cached is not None:
                    _classes.move_to_end(stamp)
            if cached is not None:
                return cached
        clazz = _load_class_locked(script_path)
        if stamp is not None:
            with _guard:
                _classes[stamp] = clazz
                while len(_classes) > _MAX_CLASSES:
                    _classes.popitem(last=False)
        return clazz


def _decode_legacy_source(source):
    """本地 py 文件编码兜底：Windows 记事本存的 UTF-16
    （带/不带 BOM）与 ANSI/GBK（无 coding cookie）直接
    compile(bytes) 恒报编码语法错误、站点未载入。只在
    原生解析报编码类错误时才走到这里转码，正常 UTF-8/
    带 cookie 的脚本不改一字节。转码后去掉 coding cookie
    行（Unicode 源码里留 cookie 反而报错）。"""
    text = None
    if source.startswith((b"\xff\xfe", b"\xfe\xff")):
        text = source.decode("utf-16")
    elif len(source) >= 16:
        sample = source[:512]
        even_nul = sum(1 for i in range(0, len(sample), 2)
                       if sample[i] == 0)
        odd_nul = sum(1 for i in range(1, len(sample), 2)
                      if sample[i] == 0)
        pairs = len(sample) // 2
        if odd_nul > pairs // 3 and even_nul == 0:
            text = source.decode("utf-16-le")
        elif even_nul > pairs // 3 and odd_nul == 0:
            text = source.decode("utf-16-be")
    if text is None:
        text = source.decode("gb18030")
    lines = text.splitlines(True)
    for index in range(min(2, len(lines))):
        if "coding" in lines[index] and lines[index].lstrip().startswith("#"):
            lines[index] = "#\n"
    return "".join(lines).lstrip("\ufeff")


def _is_encoding_error(exc):
    message = str(getattr(exc, "msg", exc)).lower()
    return ("encoding" in message or "non-utf-8" in message
            or "decode" in message or "null bytes" in message)


def _parse_source(source, script_path):
    try:
        return ast.parse(source, script_path)
    except (SyntaxError, ValueError) as exc:
        if not _is_encoding_error(exc):
            raise
        return ast.parse(_decode_legacy_source(source), script_path)


def _compile_source(source, script_path):
    try:
        return compile(source, script_path, "exec")
    except (SyntaxError, ValueError) as exc:
        if not _is_encoding_error(exc):
            raise
        return compile(_decode_legacy_source(source), script_path, "exec")


def _load_class_locked(script_path):
    if not os.path.isfile(script_path):
        raise SpiderError("Python 脚本不存在：%s" % script_path)
    try:
        with open(script_path, "rb") as handle:
            source = handle.read()
        code = _compile_source(source, script_path)
    except SyntaxError as exc:
        raise SpiderError(
            "Python 脚本语法错误（第 %s 行）：%s" % (exc.lineno, exc.msg)
        )
    except ValueError as exc:
        raise SpiderError("Python 脚本无法解析：%s" % exc)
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
    """静态校验：只 ast.parse/compile 查语法与 Spider 入口痕迹。

    绝不 exec 顶层代码：validate 在用户确认安装前就跑（导入
    后台校验/刷新校验），顶层联网下载、落盘或任意副作用不能
    先于确认发生。真加载（exec+init）只在 call 时。
    入口痕迹认：Spider 类定义/赋值/import、带入口方法的类、
    继承 *Spider 的类、顶层 exec/eval 加载器壳（主体运行时
    才下载，静态看不到 Spider，凭壳痕迹放行，call 时再真判）。
    """
    if not os.path.isfile(script_path):
        raise SpiderError("Python 脚本不存在：%s" % script_path)
    try:
        with open(script_path, "rb") as handle:
            source = handle.read()
    except OSError as exc:
        _fail("读取 Python 脚本", exc)
    try:
        tree = _parse_source(source, script_path)
        compile(tree, script_path, "exec")
    except SyntaxError as exc:
        raise SpiderError(
            "Python 脚本语法错误（第 %s 行）：%s" % (exc.lineno, exc.msg)
        )
    except ValueError as exc:  # 源码含 NUL 等 ast 拒绝的形态
        raise SpiderError("Python 脚本无法解析：%s" % exc)
    if not _has_spider_trace(tree):
        raise SpiderError(
            "Python 脚本中未找到 Spider 入口（类定义/赋值/import）：%s"
            % script_path)
    return True


def _base_name(node):
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        return node.attr
    if isinstance(node, ast.Subscript):
        return _base_name(node.value)
    return ""


def _has_spider_trace(tree):
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef):
            if node.name == "Spider":
                return True
            if any(_base_name(base).endswith("Spider")
                   for base in node.bases):
                return True
            if any(isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef))
                   and item.name in _ENTRY_METHODS
                   for item in node.body):
                return True
        elif isinstance(node, (ast.Assign, ast.AnnAssign)):
            targets = node.targets if isinstance(node, ast.Assign) \
                else [node.target]
            if any(isinstance(target, ast.Name) and target.id == "Spider"
                   for target in targets):
                return True
        elif isinstance(node, ast.ImportFrom):
            if any((alias.asname or alias.name) == "Spider"
                   for alias in node.names):
                return True
    # 加载器壳：顶层（含顶层 if/try/with 内，不进函数/类体）
    # exec/eval 主体脚本，Spider 只在运行时出现。
    stack = list(tree.body)
    while stack:
        node = stack.pop()
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef,
                             ast.ClassDef, ast.Lambda)):
            continue
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) \
                and node.func.id in ("exec", "eval"):
            return True
        stack.extend(ast.iter_child_nodes(node))
    return False


def _ext_text(ext):
    """ext 对象/数组转 JSON 字符串传 init（新版契约）；字符串原样。"""
    if ext is None:
        return ""
    if isinstance(ext, str):
        return ext
    return json.dumps(ext, ensure_ascii=False)


def _instance(script_path, ext, site_key=""):
    ext = _ext_text(ext)
    try:
        stat = os.stat(script_path)
        stamp = "%d|%d" % (int(stat.st_mtime), stat.st_size)
    except OSError:
        stamp = "0|0"
    key = "%s|%s|%s|%s" % (script_path, stamp, site_key or "", ext or "")
    with _guard:
        if key in _instances:
            _instances.move_to_end(key)
            return key, _instances[key]
    # 同站并发首调（推荐+分类同时进）只 init 一次：设备注册类
    # 脚本 init 有副作用，并发双 init 会互相覆盖 token/缓存。
    evicted = []
    with _acquire(_create_lock, "初始化"):
        with _guard:
            if key in _instances:
                _instances.move_to_end(key)
                return key, _instances[key]
        key, instance, evicted = _create_instance(
            key, script_path, ext, site_key)
    # 淘汰实例的 destroy 可能关 session/代理服务甚至联网，
    # 放到创建锁外执行，不堵其他站首调。
    _destroy_evicted(evicted)
    return key, instance


def _create_instance(key, script_path, ext, site_key):
    clazz = _load_class(script_path)
    try:
        instance = _construct(clazz, ext or "")
        _ensure_base_attrs(instance)
        _inject_host_attrs(instance, script_path, site_key)
        # init 前先把 ext 放进 extend：init() 无参或覆写 init
        # 没调 super().__init__(extend) 的脚本，方法里读
        # self.ext/self.extend 也能拿到站点配置原文。
        if ext:
            try:
                instance.extend = ext
            except Exception:
                pass
        _preload_dependence(instance)
        _call_set_extend_info(instance, ext or "")
        _call_init(instance, ext or "")
        if ext and not getattr(instance, "extend", ""):
            try:
                instance.extend = ext
            except Exception:
                pass
    except SpiderError:
        raise
    except Exception as exc:
        traceback.print_exc()
        _fail("初始化 Python 爬虫", exc)
    with _guard:
        # 并发下以先放入的为准，避免同一站点 init 两次。
        existing = _instances.get(key)
        if existing is not None:
            _instances.move_to_end(key)
            return key, existing, []
        _instances[key] = instance
        _locks.setdefault(key, threading.Lock())
        evicted = _collect_evicted_locked(keep=key)
        return key, instance, evicted


def _collect_evicted_locked(keep):
    """超限时挑最久未用且空闲的实例淘汰（调用方持 _guard）。

    只摘除 _instances 登记、保留 _locks 条目：已拿到旧实例
    的并发 call 靠同一把锁与 destroy 串行，并在进锁后复查
    登记、发现已被淘汰就重试取新实例，不会在已 destroy 的
    实例上执行。正在执行的实例跳过（软上限，宁可暂时超限
    也不杀在途调用）。返回 [(instance, lock)]，lock 已持有，
    调用方 destroy 后释放。
    """
    evicted = []
    while len(_instances) > _MAX_INSTANCES:
        victim = None
        for candidate in list(_instances.keys()):
            if candidate == keep:
                continue
            lock = _locks.setdefault(candidate, threading.Lock())
            if lock.acquire(blocking=False):
                victim = (candidate, lock)
                break
        if victim is None:
            break
        candidate, lock = victim
        evicted.append((_instances.pop(candidate), lock))
    return evicted


def _destroy_evicted(evicted):
    for instance, lock in evicted:
        try:
            _destroy_instance(instance)
        finally:
            lock.release()


def _destroy_instance(instance):
    destroy = getattr(instance, "destroy", None)
    if destroy is not None:
        try:
            params = _positional_params(destroy)
            destroy() if params in (0, None) else destroy(None)
        except Exception:
            pass
        # 子类覆写 destroy 没调 super() 时，基类清理
        # （代理服务/session/WS）仍要执行。
        if getattr(type(instance), "destroy", None) is not getattr(
                _BaseSpider, "destroy", None):
            try:
                _BaseSpider.destroy(instance)
            except Exception:
                pass


def _ensure_writable_env(cache_dir):
    """TMPDIR/HOME 兜底：加载器类脚本把主体脚本缓存到
    tempfile.gettempdir()、设备身份落 expanduser 下；安卓
    Chaquopy 若未设 TMPDIR/HOME，gettempdir 回退 /tmp 不可写，
    主体下载/身份落盘每次失败（FongMi 正常、糖果详情空）。
    探活不可写时指向脚本旁 .spider-cache 下的稳定目录，
    身份与主体缓存跨重启保留。"""
    try:
        tmp = tempfile.gettempdir()
        probe = os.path.join(tmp, ".candy-write-probe")
        with open(probe, "w") as handle:
            handle.write("ok")
        os.remove(probe)
    except Exception:
        try:
            fallback = os.path.join(cache_dir, "tmp")
            os.makedirs(fallback, exist_ok=True)
            tempfile.tempdir = fallback
            os.environ["TMPDIR"] = fallback
        except Exception:
            pass
    home = os.environ.get("HOME") or ""
    if not home or not os.path.isdir(home):
        try:
            os.makedirs(cache_dir, exist_ok=True)
            os.environ["HOME"] = cache_dir
        except Exception:
            pass


def _inject_host_attrs(instance, script_path, site_key):
    """init 前注入宿主面：siteKey（缓存隔离）与缓存目录
    （脚本目录旁 .spider-cache/，与脚本同在 App files 下可写）。"""
    try:
        if site_key:
            instance.siteKey = site_key
    except Exception:
        pass
    try:
        script_dir = os.path.dirname(os.path.abspath(script_path))
        instance._cache_dir = os.path.join(script_dir, ".spider-cache")
        _ensure_writable_env(instance._cache_dir)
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
        # 子类 def header() 方法形态不补 dict 遮挡它。
        if name == "header" and callable(
                getattr(type(instance), "header", None)):
            continue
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


def _as_bool(value, fallback):
    """bool 容忍：字符串 "false"/"0" 不能按 bool() 当真。"""
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    if isinstance(value, str):
        text = value.strip().lower()
        if text in ("true", "1", "yes"):
            return True
        if text in ("false", "0", "no", ""):
            return False
    return fallback


def _as_page(value):
    """页码归一：0/负数/非数字回第 1 页（与 type4 同口径），
    避免把脏 pg 透传给站点接口拿到空页或报错。"""
    try:
        page = int(float(str(value).strip()))
    except (TypeError, ValueError):
        return "1"
    return str(page) if page > 0 else "1"


def _adapt_args(method, args):
    """把契约 args 规整成入口签名：页码转字符串、extend 保证 dict 等。"""
    args = list(args or [])

    def at(index, fallback):
        return args[index] if index < len(args) and args[index] is not None else fallback

    if method == "homeContent":
        return [_as_bool(at(0, True), True)]
    if method == "homeVideoContent":
        return []
    if method == "categoryContent":
        extend = at(3, {})
        if not isinstance(extend, dict):
            extend = {}
        # 筛选值统一字符串（FongMi extend 值恒为字符串，
        # 脚本常与 "2024" 等字面量比较）；None 归空串。
        extend = {
            str(key): "" if value is None else
            value if isinstance(value, (dict, list)) else str(value)
            for key, value in extend.items()
        }
        return [str(at(0, "")), _as_page(at(1, "1")),
                _as_bool(at(2, True), True), extend]
    if method == "detailContent":
        ids = at(0, [])
        if not isinstance(ids, list):
            ids = [ids]
        return [[str(item) for item in ids]]
    if method == "searchContent":
        # 缺省 quick=False、pg="1"：宿主只传 [key] 也成立。
        return [str(at(0, "")), _as_bool(at(1, False), False),
                _as_page(at(2, "1"))]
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
    注入实例 siteKey（缓存隔离）；旧宿主不传时为空。"""
    if method not in _ENTRY_METHODS and method not in _EXTRA_METHODS:
        raise SpiderError("不支持的爬虫方法：%s" % method)
    try:
        args = json.loads(args_json) if args_json else []
    except (TypeError, ValueError):
        args = []
    # 实例可能在取到后、进锁前被 LRU 淘汰 destroy：进锁后
    # 复查登记，不一致就重试取新实例，不在已释放实例上执行。
    for _attempt in range(3):
        key, instance = _instance(script_path, ext, site_key or "")
        with _guard:
            lock = _locks.setdefault(key, threading.Lock())
        # 同一实例串行执行：多数 .py 爬虫有内部状态，不是线程安全的。
        with _acquire(lock, "执行"):
            with _guard:
                if _instances.get(key) is not instance:
                    continue
            try:
                result = _invoke(instance, method, args)
            except SpiderError:
                raise
            except Exception as exc:
                traceback.print_exc()
                _fail("Python 爬虫执行", exc)
        return _result_json(result, method)
    raise SpiderError("Python 爬虫实例反复被淘汰，请重试")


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
        result = _normalize_result(result, method)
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


def _join_lines(value):
    """vod_play_from/url 的数组形态 -> $$$ 连接字符串。"""
    if isinstance(value, (list, tuple)):
        return "$$$".join(str(item) for item in value)
    return value


def _normalize_result(result, method):
    """入口返回形态归一（FongMi/webhtv 脚本常见变体）：

    - detail: vod_play_from/vod_play_url 数组 -> $$$ 字符串；
      vod_id 数字保留（宿主转文本）。
    - home: class[].type_id 数字 -> 字符串（筛选 filters 的
      key 同步转字符串，否则宿主按字符串 id 查不到筛选组）。
    - player: url 数组 [名称,地址,...] / [地址] 原样保留，
      宿主侧拆解；parse 字符串数字转 int。
    """
    if not isinstance(result, dict):
        return result
    try:
        if method == "detailContent":
            for vod in result.get("list") or []:
                if isinstance(vod, dict):
                    for field in ("vod_play_from", "vod_play_url"):
                        if field in vod:
                            vod[field] = _join_lines(vod[field])
        elif method == "homeContent":
            for row in result.get("class") or []:
                if isinstance(row, dict) and "type_id" in row:
                    row["type_id"] = str(row["type_id"])
            filters = result.get("filters")
            if isinstance(filters, dict):
                result["filters"] = {
                    str(key): value for key, value in filters.items()
                }
        elif method == "playerContent":
            parse = result.get("parse")
            if isinstance(parse, str) and parse.strip().isdigit():
                result["parse"] = int(parse.strip())
    except Exception:
        pass
    return result


def dispose():
    """释放已 init 实例缓存并逐个 destroy()（解释器本身不关）。

    destroy 与在途 call 串行：引擎重建（configureFlutterEngine
    再次调用）时 dispose 若直接 destroy，正在 playerContent
    的实例 session/代理服务会被并发关掉。等锁最多 2 秒，
    等不到就放弃 destroy（登记已清，新调用走新实例，旧实例
    随引用释放回收），不堵宿主重建。
    """
    with _guard:
        entries = [(key, instance, _locks.get(key))
                   for key, instance in _instances.items()]
        _instances.clear()
        _locks.clear()
        _classes.clear()
    for _key, instance, lock in entries:
        if lock is None:
            _destroy_instance(instance)
        elif lock.acquire(timeout=2.0):
            try:
                _destroy_instance(instance)
            finally:
                lock.release()
    return True
