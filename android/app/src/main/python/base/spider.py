"""糖果自写的 Python 爬虫基类（兼容 TVBox/FongMi .py 爬虫的常用面）。

站点脚本通常这样写::

    from base.spider import Spider

    class Spider(Spider):
        def homeContent(self, filter):
            html = self.fetch("https://example.com/")
            return {"class": [...], "list": [...]}

入口返回值可以是 dict 或 JSON 字符串，spider_runner 会统一转 JSON。
requests 只在真正发请求时才 import，validate/加载类不依赖它。
"""

import json
import re

DEFAULT_UA = (
    "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"
)
DEFAULT_TIMEOUT = 20


class Spider:
    """爬虫基类：默认入口返回空结果，子类按需覆写。"""

    def __init__(self):
        self.extend = ""
        self._session = None

    # ------------------------------------------------------------ 生命周期

    def init(self, extend=""):
        """ext 为站点配置原文（字符串，可能是 JSON）。"""
        self.extend = extend or ""

    def getName(self):
        return type(self).__name__

    def isVideoFormat(self, url):
        return False

    def manualVideoCheck(self):
        return False

    def destroy(self):
        if self._session is not None:
            try:
                self._session.close()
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
        if self._session is None:
            import requests

            self._session = requests.Session()
            self._session.headers.update({"User-Agent": DEFAULT_UA})
        return self._session

    def fetch(self, url, headers=None, cookies=None, timeout=DEFAULT_TIMEOUT, **kwargs):
        """GET 并返回响应文本（老脚本最常用的面）。"""
        response = self.session.get(
            url, headers=headers, cookies=cookies, timeout=timeout, **kwargs
        )
        response.encoding = response.apparent_encoding or response.encoding
        return response.text

    # get 是 fetch 的别名，兼容两种写法。
    def get(self, url, headers=None, cookies=None, timeout=DEFAULT_TIMEOUT, **kwargs):
        return self.fetch(url, headers=headers, cookies=cookies, timeout=timeout, **kwargs)

    def post(self, url, data=None, headers=None, cookies=None,
             timeout=DEFAULT_TIMEOUT, **kwargs):
        """POST 并返回响应文本；data 为 dict 时表单提交，字符串时原样发送。"""
        response = self.session.post(
            url, data=data, headers=headers, cookies=cookies,
            timeout=timeout, **kwargs
        )
        response.encoding = response.apparent_encoding or response.encoding
        return response.text

    def html(self, url, headers=None, cookies=None, timeout=DEFAULT_TIMEOUT):
        """GET 并返回 BeautifulSoup 对象。"""
        from bs4 import BeautifulSoup

        return BeautifulSoup(
            self.fetch(url, headers=headers, cookies=cookies, timeout=timeout),
            "html.parser",
        )

    # ------------------------------------------------------------ 小工具

    @staticmethod
    def json_loads(text, default=None):
        try:
            return json.loads(text)
        except Exception:
            return {} if default is None else default

    @staticmethod
    def reg(pattern, text, group=1):
        match = re.search(pattern, text or "", re.S)
        if not match:
            return ""
        try:
            return match.group(group) or ""
        except IndexError:
            return match.group(0)
