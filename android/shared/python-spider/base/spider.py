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

入口返回值可以是 dict/list 或 JSON 字符串，spider_runner 会统一转
JSON。requests 只在真正发请求时才 import，validate/加载类不依赖它。
"""

import base64
import hashlib
import json
import re

DEFAULT_UA = (
    "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"
)
DEFAULT_TIMEOUT = 20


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


class Spider:
    """爬虫基类：默认入口返回空结果，子类按需覆写。"""

    def __init__(self):
        self.extend = ""
        self._session = None
        # 老脚本常用 self.header；headers 属性与之同步（见下）。
        self.header = {"User-Agent": DEFAULT_UA}
        self._headers = None
        # 本地代理基址：宿主暂未提供 localProxy 服务，getProxy 返回空串，
        # 老脚本拼 URL 不会崩（相对地址），有代理时宿主可注入此值。
        self.proxy_url = ""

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
        是旧版约定；宿主目前不调用本方法，仅保证老脚本类完整。
        """
        return [404, "text/plain; charset=utf-8", ""]

    # 新版 FongMi 面：proxy/action/liveContent，默认同上游基类语义。
    def proxy(self, params=None):
        return self.localProxy(params)

    def action(self, action=None):
        return {}

    def liveContent(self, url=""):
        return ""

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

    def getProxy(self, *args, **kwargs):
        """本地代理基址（旧版面）：宿主未提供时返回空串。"""
        return getattr(self, "proxy_url", "") or ""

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
