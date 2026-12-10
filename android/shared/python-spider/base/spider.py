"""糖果 Python 爬虫基类：新版 FongMi 与旧版 TVBox .py 脚本同一套面。

源码在 android/shared/python-spider，宿主内置兜底与 Python 运行时
模块 APK 都指到这里（chaquopy sourceSets），保证同一份不漂移。

站点脚本通常这样写::

    from base.spider import Spider

    class Spider(Spider):
        def homeContent(self, filter):
            html = self.fetch("https://example.com/")
            return {"class": [...], "list": [...]}

新旧兼容要点：

- 入口：homeContent/homeVideoContent/categoryContent/detailContent/
  searchContent/playerContent，另有新版 FongMi 的 action/liveContent/
  proxy 与旧版 localProxy 默认实现；子类只覆写需要的，
  参数个数差异由 spider_runner 截断容忍。
- 生命周期：init(extend) 与 init() 都可（runner 按签名传参），
  getName/getDependence/isVideoFormat/manualVideoCheck/destroy
  都有默认实现，老脚本不覆写也不会缺方法。
- 网络：fetch/get/post 返回 SpiderResponse——它是 str 子类，
  直接当文本用（旧宿主行为）和当 requests 响应对象用
  （``rsp.text`` / ``rsp.content`` / ``rsp.json()`` /
  ``rsp.status_code``，旧版 TVBox 基类行为）都成立。
  headers/cookies/params 都支持，cookies 可传 dict 或
  ``"a=b; c=d"`` 字符串。
- 工具：regStr/reg、json_loads/json_dumps、getProxy、md5 等别名。
- 宿主面（新版 FongMi）：siteKey（runner 注入站点 key）、
  getCache/setCache/delCache 与 local.get/set/delete（按站点隔离的
  持久缓存，落脚本目录旁 .spider-cache/）、getProxyUrl/proxyUrl
  （9978 本地代理地址，带 do=py 与 siteKey，宿主把请求分发回
  本实例的 proxy/localProxy）、dialog（无交互界面时降级返回
  None，让爬虫走默认分支，不中断流程）。

入口返回值可以是 dict/list 或 JSON 字符串，spider_runner 会统一转
JSON。requests 只在真正发请求时才 import，validate/加载类不依赖它。
"""

import base64
import hashlib
import json
import os
import re
import tempfile
import threading
import time
from urllib.parse import urlencode

DEFAULT_UA = (
    "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"
)
DEFAULT_TIMEOUT = 20

# 宿主 9978 本地代理（与 jar 爬虫 Proxy.getUrl 同一服务）：
# getProxyUrl/proxyUrl 在此基址上拼 do=py&siteKey=...，
# 宿主按 siteKey 把请求分发回本实例的 proxy/localProxy。
DEFAULT_PROXY_URL = "http://127.0.0.1:9978/proxy"

# 缓存文件锁（按文件路径）与文件不可写时的进程内兜底。
_CACHE_LOCKS = {}
_CACHE_LOCKS_GUARD = threading.Lock()
_CACHE_MEMORY = {}


def _cache_lock(path):
    with _CACHE_LOCKS_GUARD:
        lock = _CACHE_LOCKS.get(path)
        if lock is None:
            lock = threading.Lock()
            _CACHE_LOCKS[path] = lock
        return lock


def _cache_encode(value):
    if isinstance(value, bytes):
        return {"__candy_bytes__": base64.b64encode(value).decode("ascii")}
    return value


def _cache_decode(value):
    if isinstance(value, dict) and set(value) == {"__candy_bytes__"}:
        try:
            return base64.b64decode(value["__candy_bytes__"])
        except Exception:
            return None
    return value


class _LocalStore:
    """self.local：新版 FongMi 的本地存储面，与 getCache 同一份缓存。

    get(key)/set(key, value)/delete(key)，按站点隔离、持久落盘；
    读不到返回 None（与 JS 侧 local.get 同语义）。
    """

    def __init__(self, spider):
        self._spider = spider

    def get(self, key, default=None):
        return self._spider.getCache(key, default)

    def set(self, key, value):
        self._spider.setCache(key, value)
        return value

    def delete(self, key):
        return self._spider.delCache(key)

    # 别名：个别脚本写 del/remove/clear。
    remove = delete

    def clear(self):
        return self._spider._cache_clear()


class _Dialog:
    """self.dialog：宿主无交互弹窗时的降级面。

    show()/直接调用都返回 None，让爬虫走默认分支（与 JS 侧
    dialog.show 同语义），不抛 AttributeError 中断流程。
    """

    def show(self, *args, **kwargs):
        return None

    def __call__(self, *args, **kwargs):
        return None

    toast = show
    alert = show



def _lan_ip():
    try:
        import socket
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect(("8.8.8.8", 80))
            return sock.getsockname()[0]
        finally:
            sock.close()
    except Exception:
        return ""


class SpiderResponse(str):
    """fetch/get/post 的返回值：文本与响应对象两种老写法都兼容。

    本身就是响应文本（str 子类，可直接 re.search / json.loads /
    拼字符串），同时带 requests 响应对象的常用属性：
    text/content/status_code/headers/cookies/url/encoding/json()。
    """

    def __new__(cls, text, response=None):
        obj = super().__new__(cls, text or "")
        obj._response = response
        obj.status_code = getattr(response, "status_code", 200)
        # 旧脚本常写 rsp.status，别名一份。
        obj.status = obj.status_code
        headers = getattr(response, "headers", None)
        obj.headers = dict(headers) if headers else {}
        obj.cookies = getattr(response, "cookies", None)
        obj.url = getattr(response, "url", "")
        obj.encoding = getattr(response, "encoding", None) or "utf-8"
        content = getattr(response, "content", None)
        obj.content = content if isinstance(content, bytes) else str(obj).encode(
            obj.encoding, "replace"
        )
        return obj

    @property
    def text(self):
        return str(self)

    def json(self, **kwargs):
        return json.loads(str(self), **kwargs)

    def raise_for_status(self):
        if self._response is not None:
            return self._response.raise_for_status()
        if self.status_code >= 400:
            raise IOError("HTTP %s" % self.status_code)
        return None


def _normalize_cookies(cookies):
    """cookies 容忍 dict / "a=b; c=d" 字符串 / requests jar 对象。"""
    if cookies is None or isinstance(cookies, dict):
        return cookies
    if isinstance(cookies, str):
        jar = {}
        for pair in cookies.split(";"):
            if "=" in pair:
                name, value = pair.split("=", 1)
                jar[name.strip()] = value.strip()
        return jar or None
    return cookies  # RequestsCookieJar 等原样交给 requests


def _normalize_headers(headers):
    if not headers:
        return headers
    return {str(k): str(v) for k, v in dict(headers).items()}


class _NetResult(dict):
    """net.req 结果：dict 形态 {code,content,headers,error}，属性也可读。"""
    __getattr__ = dict.get


class _NetSession:
    """net.session()：隔离 Cookie 的会话，with 用法，close 后不可用。"""

    def __init__(self, spider):
        import requests
        self._spider = spider
        self._session = requests.Session()
        self._session.headers.update({"User-Agent": DEFAULT_UA})
        self._closed = False

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()

    def close(self):
        self._closed = True
        self._session.close()

    def req(self, url, options=None):
        if self._closed:
            raise IOError("net session 已关闭")
        return self._spider._net_req(url, options, session=self._session)

    def json(self, url, options=None):
        return self._spider._net_json(url, options, session=self._session)

    def getCookie(self, url):
        return "; ".join("%s=%s" % kv for kv in
                         self._session.cookies.get_dict().items())

    def setCookie(self, url, cookie):
        return _set_cookie_header(self._session, cookie)


def _set_cookie_header(session, cookie):
    """单笔 Set-Cookie 格式写入 session；Max-Age=0 即删除。"""
    try:
        pair = (cookie or "").split(";")[0]
        name, _, value = pair.partition("=")
        name = name.strip()
        if not name:
            return False
        if "max-age=0" in (cookie or "").lower().replace(" ", ""):
            session.cookies.pop(name, None)
        else:
            session.cookies.set(name, value.strip())
        return True
    except Exception:
        return False


class _Net:
    """self.net：新版 FongMi 网络面（req/json/batch/map/cached 等）。

    options 与 FongMi 同名：headers/params/method/data/postType/body/
    buffer(0文本/1字节数组/2Base64/3bytes)/redirect/timeout(毫秒)/
    cookie。cookie:true 的 WebView Cookie 宿主未接，降级为站点
    session 自带 Cookie（getCookie/setCookie 同一份）。
    """

    def __init__(self, spider):
        self._spider = spider

    def req(self, url, options=None):
        return self._spider._net_req(url, options)

    def json(self, url, options=None):
        return self._spider._net_json(url, options)

    def get(self, url, headers=None):
        result = self.req(url, {"headers": headers} if headers else None)
        if result.get("error"):
            raise IOError(result["error"])
        return result.get("content") or ""

    def post(self, url, data=None, headers=None):
        options = {"method": "POST", "headers": headers}
        if isinstance(data, (dict, list)):
            options.update(data=data, postType="json")
        else:
            options["body"] = data
        result = self.req(url, options)
        if result.get("error"):
            raise IOError(result["error"])
        return result.get("content") or ""

    def getUserAgent(self):
        return DEFAULT_UA

    def getCookie(self, url):
        return "; ".join("%s=%s" % kv for kv in
                         self._spider.session.cookies.get_dict().items())

    def setCookie(self, url, cookie):
        return _set_cookie_header(self._spider.session, cookie)

    def session(self):
        return _NetSession(self._spider)

    def sleep(self, ms):
        time.sleep(max(0, float(ms or 0)) / 1000.0)

    def batch(self, requests_list, limit=4):
        from concurrent.futures import ThreadPoolExecutor
        items = list(requests_list or [])
        workers = max(1, min(int(limit or 4), len(items) or 1))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            return list(pool.map(
                lambda item: self.req(item.get("url", ""),
                                      item.get("options")), items))

    def map(self, items, mapper, limit=4):
        from concurrent.futures import ThreadPoolExecutor
        items = list(items or [])
        workers = max(1, min(int(limit or 4), len(items) or 1))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            return list(pool.map(
                lambda pair: mapper(pair[1], pair[0]),
                enumerate(items)))

    def cached(self, key, options, loader):
        return self._spider._net_cached(key, options, loader)

    def cachedText(self, key, options, loader):
        return json.dumps(self.cached(key, options, loader),
                          ensure_ascii=False)

    def peek(self, key):
        entry = self._spider._ttl_cache().get(str(key))
        return entry[1] if entry else None

    def refresh(self, key, options, loader):
        threading.Thread(
            target=lambda: self._spider._net_cached(
                key, options, loader, force=True),
            daemon=True).start()

    def clearCache(self, key=None):
        cache = self._spider._ttl_cache()
        if key is None:
            cache.clear()
        else:
            cache.pop(str(key), None)

    def download(self, url, path, options=None):
        result = self.req(url, dict(options or {}, buffer=3))
        if result.get("error"):
            raise IOError(result["error"])
        data = result.get("content") or b""
        max_bytes = (options or {}).get("maxBytes")
        if max_bytes and len(data) > int(max_bytes):
            raise IOError("下载超过 maxBytes 上限")
        size = (options or {}).get("size")
        if size and len(data) != int(size):
            raise IOError("下载大小与预期不符")
        tmp = str(path) + ".part"
        with open(tmp, "wb") as handle:
            handle.write(data)
        os.replace(tmp, path)
        return path

    def openStream(self, url, options=None):
        return self._spider._net_stream(url, options)

    def stream(self, source, options=None):
        """proxy 正文：生成器原样返回；URL 则打开流式响应。"""
        if isinstance(source, str):
            return self._spider._net_stream(source, options)
        return source

    def ws(self, url, options=None):
        raise IOError("Python net.ws 未接宿主 WebSocket，请用 connect 降级或自带实现")

    def connect(self, url, options=None, callback=None):
        raise IOError("Python net.connect 未接宿主 WebSocket")


class _StreamReader:
    """net.openStream 返回：code/headers/contentType + read(size)。"""

    def __init__(self, response):
        self._response = response
        self.code = response.status_code
        self.headers = dict(response.headers)
        self.contentType = response.headers.get("Content-Type", "")
        self._chunks = response.iter_content(chunk_size=65536)
        self._buffer = b""

    def read(self, size=65536):
        size = max(1, min(int(size or 65536), 1048576))
        while len(self._buffer) < size:
            try:
                chunk = next(self._chunks)
            except StopIteration:
                break
            if chunk:
                self._buffer += chunk
        if not self._buffer:
            return None
        out, self._buffer = self._buffer[:size], self._buffer[size:]
        return out

    def close(self):
        self._response.close()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()


class _Js:
    """self.js：无 QuickJS 桥时 eval 降级抛错说明，不静默给错值。"""

    def eval(self, source, options=None):
        raise IOError("Python self.js.eval 未接 QuickJS 模块")


class Spider:
    """爬虫基类：默认入口返回空结果，子类按需覆写。"""

    def __init__(self):
        self.extend = ""
        self._session = None
        # 老脚本常用 self.header；headers 属性与之同步（见下）。
        self.header = {"User-Agent": DEFAULT_UA}
        self._headers = None
        # 站点 key（配置里的 key）：runner 在 init 前注入，
        # 缓存隔离与 9978 proxy 路由都靠它；无注入时为空串。
        self.siteKey = ""
        # 本地代理基址：宿主 9978 服务，getProxyUrl 在此拼参数；
        # 宿主/脚本可改写（如局域网地址），空串时回退默认基址。
        self.proxy_url = DEFAULT_PROXY_URL
        # 缓存目录：runner 注入脚本目录旁 .spider-cache/；
        # 未注入时用环境变量/临时目录兜底（见 _cache_file）。
        self._cache_dir = None
        self._local_store = None
        self._dialog = None
        self._net = None
        self._js = None
        self._ttl = {}

    # ext 是 extend 的别名，两种写法读到同一份站点配置原文。
    @property
    def ext(self):
        return getattr(self, "extend", "")

    @ext.setter
    def ext(self, value):
        self.extend = value

    @property
    def headers(self):
        if getattr(self, "_headers", None):
            return self._headers
        return getattr(self, "header", {"User-Agent": DEFAULT_UA})

    @headers.setter
    def headers(self, value):
        self._headers = value
        self.header = value

    # site_key 是 siteKey 的别名，两种写法同一份。
    @property
    def site_key(self):
        return getattr(self, "siteKey", "") or ""

    @site_key.setter
    def site_key(self, value):
        self.siteKey = value or ""

    @property
    def local(self):
        store = getattr(self, "_local_store", None)
        if store is None:
            store = _LocalStore(self)
            self._local_store = store
        return store

    @local.setter
    def local(self, value):
        self._local_store = value

    @property
    def dialog(self):
        dialog = getattr(self, "_dialog", None)
        if dialog is None:
            dialog = _Dialog()
            self._dialog = dialog
        return dialog

    @dialog.setter
    def dialog(self, value):
        self._dialog = value

    @property
    def net(self):
        net = getattr(self, "_net", None)
        if net is None:
            net = _Net(self)
            self._net = net
        return net

    @net.setter
    def net(self, value):
        self._net = value

    @property
    def js(self):
        js = getattr(self, "_js", None)
        if js is None:
            js = _Js()
            self._js = js
        return js

    @js.setter
    def js(self, value):
        self._js = value

    # ------------------------------------------------------------ 生命周期

    def init(self, extend="", *args):
        """ext 为站点配置原文（字符串，可能是 JSON）。

        runner 按子类签名传参：init(extend)/init() 都支持；
        多余参数（个别脚本 init(context, extend) 形态）忽略。
        """
        self.extend = extend if extend is not None else ""

    def getName(self):
        return type(self).__name__

    def getDependence(self):
        """依赖的其它站点 key 列表（旧版 TVBox 面），默认无依赖。"""
        return []

    def isVideoFormat(self, url):
        return False

    def manualVideoCheck(self):
        return False

    def localProxy(self, param=None):
        """旧版本地代理入口默认：404 空正文。

        覆写时返回 [状态码, Content-Type, 正文(bytes/str), headers?]
        是旧版约定；宿主 9978 服务收到 getProxyUrl 拼出的地址后，
        把 query 参数 dict 分发到 proxy/localProxy（见 runner）。
        """
        return [404, "text/plain; charset=utf-8", ""]

    # 新版 FongMi 面：proxy/action/liveContent，默认同上游基类语义。
    def proxy(self, params=None):
        return self.localProxy(params)

    def action(self, action=None):
        return {}

    def liveContent(self, url=""):
        return ""

    def danmaku(self, id, emit=None):
        """即时弹幕入口默认无来源，返回停止函数。"""
        return lambda: None

    def danmakuUrl(self, id):
        return self.getProxyUrl({"do": "danmaku", "id": str(id)})

    def getActivity(self):
        return None

    def toast(self, message):
        print(message)

    @staticmethod
    def page(items, pg=1, limit=20, total=None):
        """分页包装：total 给定时 items 为当页；否则本地切片。"""
        items = list(items or [])
        pg = max(1, int(pg or 1))
        limit = max(1, int(limit or 20))
        if total is None:
            total = len(items)
            items = items[(pg - 1) * limit: pg * limit]
        pagecount = max(1, -(-int(total) // limit))
        return {"list": items, "page": pg, "pagecount": pagecount,
                "limit": limit, "total": int(total)}

    @staticmethod
    def link(name, value):
        """超链接标记（演员/导演等可点条目）。"""
        return {"name": name, "value": value}

    def destroy(self):
        session = getattr(self, "_session", None)
        if session is not None:
            try:
                session.close()
            except Exception:
                pass
            self._session = None

    # ------------------------------------------------------------ 入口默认

    def homeContent(self, filter):
        return {"class": [], "list": []}

    def homeVideoContent(self):
        return {"list": []}

    def categoryContent(self, tid, pg, filter, extend):
        return {"list": [], "page": pg, "pagecount": 1, "limit": 0, "total": 0}

    def detailContent(self, ids):
        return {"list": []}

    def searchContent(self, key, quick, pg="1"):
        return {"list": []}

    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": id}

    # ------------------------------------------------------------ 网络

    @property
    def session(self):
        # 子类 __init__ 没调 super().__init__() 时 _session 可能不存在。
        if getattr(self, "_session", None) is None:
            import requests

            self._session = requests.Session()
            self._session.headers.update({"User-Agent": DEFAULT_UA})
        return self._session

    def _wrap(self, response):
        response.encoding = response.apparent_encoding or response.encoding
        return SpiderResponse(response.text, response)

    def fetch(self, url, params=None, headers=None, cookies=None,
              timeout=DEFAULT_TIMEOUT, **kwargs):
        """GET：返回值既是响应文本，也是带 .text/.json() 的响应对象。"""
        response = self.session.get(
            url,
            params=params,
            headers=_normalize_headers(headers),
            cookies=_normalize_cookies(cookies),
            timeout=timeout,
            **kwargs
        )
        return self._wrap(response)

    # get 是 fetch 的别名，兼容两种写法。
    def get(self, url, params=None, headers=None, cookies=None,
            timeout=DEFAULT_TIMEOUT, **kwargs):
        return self.fetch(
            url, params=params, headers=headers, cookies=cookies,
            timeout=timeout, **kwargs
        )

    def post(self, url, data=None, params=None, headers=None, cookies=None,
             timeout=DEFAULT_TIMEOUT, **kwargs):
        """POST 并返回同 fetch 的响应；data 为 dict 时表单提交，
        字符串时原样发送，json=... 经 kwargs 交给 requests。"""
        response = self.session.post(
            url,
            data=data,
            params=params,
            headers=_normalize_headers(headers),
            cookies=_normalize_cookies(cookies),
            timeout=timeout,
            **kwargs
        )
        return self._wrap(response)

    def html(self, url, headers=None, cookies=None, timeout=DEFAULT_TIMEOUT):
        """GET 并返回 BeautifulSoup 对象。"""
        from bs4 import BeautifulSoup

        return BeautifulSoup(
            self.fetch(url, headers=headers, cookies=cookies, timeout=timeout),
            "html.parser",
        )

    def getProxyUrl(self, params=None, **kwargs):
        """9978 本地代理地址：默认带 do=py 与 siteKey 路由参数。

        常见拼法都成立：``getProxyUrl() + "&url=..."``、
        ``getProxyUrl({"do": "img", "url": ...})``、
        ``getProxyUrl("img")``（字符串当 do 值）。
        宿主收到请求后按 siteKey 分发回本实例 proxy/localProxy，
        参数以 dict 传入。
        """
        base = (getattr(self, "proxy_url", "") or DEFAULT_PROXY_URL).rstrip("?&")
        query = {}
        if isinstance(params, dict):
            query.update(params)
        elif params:
            query["do"] = str(params)
        query.update(kwargs)
        query.setdefault("do", "py")
        site_key = getattr(self, "siteKey", "") or ""
        if site_key:
            query.setdefault("siteKey", site_key)
        separator = "&" if "?" in base else "?"
        return base + separator + urlencode(
            {str(k): str(v) for k, v in query.items()}
        )

    # 新版 FongMi 面：proxyUrl(params, local) 与 getProxyUrl 同义；
    # local=False 用局域网 IP（投屏/外部播放器），取不到回退本机。
    def proxyUrl(self, params=None, local=True, **kwargs):
        url = self.getProxyUrl(params, **kwargs)
        if local is False:
            ip = _lan_ip()
            if ip:
                url = url.replace("127.0.0.1", ip, 1)
        return url

    def getProxy(self, params=None, **kwargs):
        """旧版面：本地代理地址，与 getProxyUrl 同义。"""
        return self.getProxyUrl(params, **kwargs)

    # ------------------------------------------------------------ net 内部

    def _ttl_cache(self):
        ttl = getattr(self, "_ttl", None)
        if ttl is None:
            ttl = {}
            self._ttl = ttl
        return ttl

    def _net_cached(self, key, options, loader, force=False):
        options = options or {}
        ttl_ms = float(options.get("ttl") or 0)
        cache = self._ttl_cache()
        entry = cache.get(str(key))
        now = time.time()
        if entry and not force:
            if ttl_ms and now - entry[0] < ttl_ms / 1000.0:
                return entry[1]
            if options.get("stale", True):
                self.net.refresh(key, options, loader)
                return entry[1]
        value = loader()
        if ttl_ms:
            cache[str(key)] = (now, value)
            if options.get("persist"):
                self.setCache("ttl:" + str(key), value,
                              expire=ttl_ms / 1000.0)
        return value

    def _net_req(self, url, options=None, session=None):
        options = dict(options or {})
        method = str(options.get("method") or
                     ("POST" if "data" in options or "body" in options
                      else "GET")).upper()
        timeout = options.get("callTimeout") or options.get("timeout")
        kwargs = {
            "params": options.get("params"),
            "headers": _normalize_headers(options.get("headers")),
            "timeout": (float(timeout) / 1000.0) if timeout
                       else DEFAULT_TIMEOUT,
            "allow_redirects": options.get("redirect", 1) != 0,
        }
        if "data" in options:
            if options.get("postType") == "json":
                kwargs["json"] = options["data"]
            else:
                kwargs["data"] = options["data"]
        elif "body" in options:
            body = options["body"]
            kwargs["data"] = bytes(body) if isinstance(body, list) else body
        try:
            response = (session or self.session).request(
                method, url, **kwargs)
        except Exception as exc:
            return _NetResult(code=0, content="", headers={},
                              error=str(exc))
        buffer = options.get("buffer", 0)
        if buffer == 3:
            content = response.content
        elif buffer == 1:
            content = list(response.content)
        elif buffer == 2:
            content = base64.b64encode(response.content).decode("ascii")
        else:
            response.encoding = (response.apparent_encoding
                                 or response.encoding)
            content = response.text
        return _NetResult(code=response.status_code, content=content,
                          headers=dict(response.headers), error=None)

    def _net_json(self, url, options=None, session=None):
        result = self._net_req(url, options, session=session)
        if result.get("error"):
            raise IOError(result["error"])
        if not 200 <= int(result.get("code") or 0) < 300:
            raise IOError("HTTP %s" % result.get("code"))
        return json.loads(result.get("content") or "")

    def _net_stream(self, url, options=None):
        options = dict(options or {})
        timeout = options.get("timeout")
        response = self.session.get(
            url, params=options.get("params"),
            headers=_normalize_headers(options.get("headers")),
            timeout=(float(timeout) / 1000.0) if timeout
                    else DEFAULT_TIMEOUT,
            stream=True)
        return _StreamReader(response)

    # ------------------------------------------------------------ 缓存

    def _cache_file(self):
        """按站点隔离的缓存文件：runner 注入目录优先，
        其次环境变量 CANDY_SPIDER_CACHE_DIR，最后临时目录。"""
        directory = (
            getattr(self, "_cache_dir", None)
            or os.environ.get("CANDY_SPIDER_CACHE_DIR")
            or os.path.join(tempfile.gettempdir(), "candy-spider-cache")
        )
        namespace = getattr(self, "siteKey", "") or type(self).__name__
        digest = hashlib.md5(namespace.encode("utf-8")).hexdigest()[:16]
        safe = re.sub(r"[^0-9A-Za-z_-]+", "_", namespace)[:40].strip("_")
        name = ("%s-%s.json" % (safe, digest)) if safe else (digest + ".json")
        return os.path.join(directory, name)

    def _cache_read(self, path):
        try:
            with open(path, "r", encoding="utf-8") as handle:
                data = json.load(handle)
            if isinstance(data, dict):
                return data
        except Exception:
            pass
        return dict(_CACHE_MEMORY.get(path) or {})

    def _cache_write(self, path, data):
        _CACHE_MEMORY[path] = dict(data)
        try:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as handle:
                json.dump(data, handle, ensure_ascii=False)
            os.replace(tmp, path)
        except Exception:
            pass  # 落盘失败靠进程内兜底，不中断爬虫

    def getCache(self, key, default=None):
        """读缓存：未命中/已过期返回 default（默认 None）。"""
        path = self._cache_file()
        with _cache_lock(path):
            data = self._cache_read(path)
            entry = data.get(str(key))
            if not isinstance(entry, dict) or "v" not in entry:
                return default
            expire = entry.get("exp")
            if expire and time.time() >= expire:
                data.pop(str(key), None)
                self._cache_write(path, data)
                return default
            return _cache_decode(entry["v"])

    def setCache(self, key, value, expire=None):
        """写缓存（持久落盘）；expire 为秒数，省略/0 表示不过期。
        值须可 JSON 序列化，bytes 自动 base64 往返，其余降级转 str。"""
        path = self._cache_file()
        if isinstance(value, bytes):
            stored = _cache_encode(value)
        else:
            try:
                json.dumps(value)
                stored = value
            except (TypeError, ValueError):
                stored = str(value)
        entry = {"v": stored}
        try:
            seconds = float(expire) if expire else 0
        except (TypeError, ValueError):
            seconds = 0
        if seconds > 0:
            entry["exp"] = time.time() + seconds
        with _cache_lock(path):
            data = self._cache_read(path)
            data[str(key)] = entry
            self._cache_write(path, data)
        return True

    def delCache(self, key):
        """删缓存：删掉返回 True，本来就没有返回 False。"""
        path = self._cache_file()
        with _cache_lock(path):
            data = self._cache_read(path)
            existed = data.pop(str(key), None) is not None
            if existed:
                self._cache_write(path, data)
            return existed

    deleteCache = delCache

    def _cache_clear(self):
        path = self._cache_file()
        with _cache_lock(path):
            _CACHE_MEMORY.pop(path, None)
            try:
                os.remove(path)
            except OSError:
                pass
        return True

    # ------------------------------------------------------------ 小工具

    @staticmethod
    def json_loads(text, default=None):
        try:
            return json.loads(text)
        except Exception:
            return {} if default is None else default

    @staticmethod
    def json_dumps(obj, **kwargs):
        kwargs.setdefault("ensure_ascii", False)
        return json.dumps(obj, **kwargs)

    # 个别老脚本的驼峰写法。
    jsonLoads = json_loads
    jsonDumps = json_dumps

    @staticmethod
    def reg(pattern, text, group=1):
        match = re.search(pattern, text or "", re.S)
        if not match:
            return ""
        try:
            return match.group(group) or ""
        except IndexError:
            return match.group(0)

    # regStr 是旧版 TVBox 基类的名字，与 reg 同义。
    regStr = reg

    @staticmethod
    def md5(text):
        if isinstance(text, str):
            text = text.encode("utf-8")
        return hashlib.md5(text or b"").hexdigest()

    @staticmethod
    def b64encode(text):
        if isinstance(text, str):
            text = text.encode("utf-8")
        return base64.b64encode(text or b"").decode("utf-8")

    @staticmethod
    def b64decode(text):
        return base64.b64decode(text or "").decode("utf-8", "replace")

    @staticmethod
    def log(*args):
        print(*args)
