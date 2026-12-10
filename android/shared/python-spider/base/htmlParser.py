"""旧版 TVBox/drpy 的 ``from base.htmlParser import jsoup`` 兼容面。

规则形态（与 drpy 一致）：``CSS选择器&&属性`` 取属性、
``CSS选择器&&Text`` 取文本、``CSS选择器&&Html`` 取内部 HTML；
不带 ``&&`` 时 pdfa 返回元素列表、pdfh 返回首个元素文本。
选择器以 ``//`` 开头时按 XPath 解析（lxml，pyquery 的传递依赖）。
只依赖 pyquery/lxml（宿主已内置），import 时不发请求。
"""

import re


class _CallableStr(str):
    """既是字符串又可调用：el.text 与 el.text() 两种写法都成立。"""

    def __call__(self):
        return str(self)


class _Element:
    """pdfa 返回的元素包装：.text/.html/属性访问都可用。"""

    def __init__(self, node):
        self._node = node  # pyquery 元素、lxml 元素或 XPath 字符串结果

    def attr(self, name):
        if isinstance(self._node, str):
            return ""
        getter = getattr(self._node, "attr", None)
        if callable(getter):
            return getter(name) or ""
        return self._node.get(name, "") or ""

    def __getitem__(self, name):
        return self.attr(name)

    @property
    def text(self):
        if isinstance(self._node, str):
            return _CallableStr(self._node)
        getter = getattr(self._node, "text", None)
        if callable(getter):
            return _CallableStr(getter() or "")
        return _CallableStr("".join(self._node.itertext()).strip())

    @property
    def html(self):
        if isinstance(self._node, str):
            return _CallableStr(self._node)
        getter = getattr(self._node, "html", None)
        if callable(getter):
            return _CallableStr(getter() or "")
        from lxml import etree

        return _CallableStr(etree.tostring(self._node, encoding="unicode"))

    def __str__(self):
        return str(self.html)

    __repr__ = __str__


class jsoup:
    """jsoup(html).pdfa(rule)/pdfh(rule)/pd(rule, base_url)。"""

    def __init__(self, html=""):
        if isinstance(html, bytes):
            html = html.decode("utf-8", "replace")
        self._html = str(html or "")
        self._doc = None
        self._tree = None

    def _pq(self):
        if self._doc is None:
            from pyquery import PyQuery

            self._doc = PyQuery(self._html)
        return self._doc

    def _xpath_tree(self):
        if self._tree is None:
            from lxml import etree

            self._tree = etree.HTML(self._html)
        return self._tree

    @staticmethod
    def _split(rule):
        rule = (rule or "").strip()
        if "&&" in rule:
            selector, _, attr = rule.rpartition("&&")
            return selector.strip(), attr.strip()
        return rule, ""

    def _select(self, selector):
        if not selector:
            return []
        if selector.startswith("//") or selector.startswith("(//"):
            tree = self._xpath_tree()
            if tree is None:
                return []
            # //a/@href、//a/text() 返回字符串，同样包装成元素，
            # pdfh/pdfa 取值时按文本返回，不丢弃。
            return [_Element(node) for node in tree.xpath(selector)
                    if hasattr(node, "get") or isinstance(node, str)]
        return [_Element(node) for node in self._pq()(selector).items()]

    @staticmethod
    def _value(element, attr):
        if not attr or attr.lower() == "text":
            return element.text.strip()
        if attr.lower() == "html":
            return element.html
        return element.attr(attr)

    def pdfa(self, rule):
        """取全部：带 &&属性 返回字符串列表，否则元素列表。"""
        selector, attr = self._split(rule)
        elements = self._select(selector)
        # XPath //a/@href 这类字符串结果直接给字符串列表。
        if attr or (elements and all(
                isinstance(element._node, str) for element in elements)):
            return [self._value(element, attr) for element in elements]
        return elements

    def pdfh(self, rule):
        """取首个的字符串值，无命中返回空串。"""
        selector, attr = self._split(rule)
        elements = self._select(selector)
        if not elements:
            return ""
        return self._value(elements[0], attr)

    def pd(self, rule, base_url=""):
        """取首个并按 base_url 补全相对链接（href/src 常用）。"""
        value = self.pdfh(rule)
        if value and base_url and not re.match(r"^[a-zA-Z][\w+.-]*:", value):
            from urllib.parse import urljoin

            return urljoin(base_url, value)
        return value
