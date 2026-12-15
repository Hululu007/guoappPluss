"""糖果 Python 爬虫基类：新版 FongMi 与旧版 TVBox .py 脚本同一套面。

源码在 android/shared/python-spider，安卓内置 Chaquopy 与 PC 内置离线包都指到这里，保证同一份不漂移。

站点脚本通常这样写::

    from base.spider import Spider

    class Spider(Spider):
        def homeContent(self, filter):
            html = self.fetch("https://example.com/")
            return {"class": [...], "list": [...]}

新旧兼容要点：

- 入口：homeContent/homeVideoContent/categoryContent/detailContent/
  searchContent/playerContent，另有新版 FongMi 的 action/liveContent
  默认实现；子类只覆写需要的，参数个数差异由 spider_runner 截断容忍。
  本地代理：getProxyUrl/proxyUrl 起 127.0.0.1 随机端口服务，
  请求分发回 proxy/localProxy（旧壳 9978 同语义）。
- 生命周期：init(extend) 与 init() 都可（runner 按签名传参），
  getName/getDependence/loadModule/setExtendInfo/isVideoFormat/
  manualVideoCheck/destroy 都有默认实现，老脚本不覆写也不会缺方法。
  getDependence 返回依赖模块名列表（不带 .py），runner 在 init 前
  按脚本同目录预加载；loadModule(name) 同目录加载依赖模块
  （按文件路径+mtime 缓存，多站点同名模块互不串扰）。
- 网络：fetch/get/post 返回 SpiderResponse——它是 str 子类，
  直接当文本用（旧宿主行为）和当 requests 响应对象用
  （``rsp.text`` / ``rsp.content`` / ``rsp.json()`` /
  ``rsp.status_code``，旧版 TVBox 基类行为）都成立。
  headers/cookies/params 都支持，cookies 可传 dict 或
  ``"a=b; c=d"`` 字符串。
- 工具：regStr/reg、json_loads/json_dumps、getProxy、md5 等别名。
- 宿主面（新版 FongMi）：siteKey（runner 注入站点 key）、
  getCache/setCache/delCache 与 local.get/set/delete（按站点隔离的
  持久缓存，落脚本目录旁 .spider-cache/）、dialog（无交互界面时
  降级返回 None，让爬虫走默认分支，不中断流程）。
  getProxyUrl/proxyUrl/getProxy/danmakuUrl/getPort 齐全。

入口返回值可以是 dict/list 或 JSON 字符串，spider_runner 会统一转
JSON。requests 只在真正发请求时才 import，validate/加载类不依赖它。
"""

import base64
import hashlib
import importlib
import importlib.util
import inspect
import json
import os
import re
import sys
import tempfile
import threading
import time

DEFAULT_UA = (
    "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"
)
DEFAULT_TIMEOUT = 20

# 缓存文件锁（按文件路径）与文件不可写时的进程内兜底。
_CACHE_LOCKS = {}
_CACHE_LOCKS_GUARD = threading.Lock()
_CACHE_MEMORY = {}

# loadModule 已加载依赖：(绝对路径, mtime, 大小) -> module。
# 按路径隔离，多站点同名 crypto_core.py 不会串成同一份；
# 文件更新（mtime/大小变化）后重新执行新版。
_DEP_MODULES = {}
_DEP_LOCK = threading.Lock()


def _dep_candidates(name):
    """依赖名 -> 相对路径候选：crypto_core / crypto_core.py /
    pkg.sub / sub/mod 都成立。"""
    raw = str(name or "").strip().replace("\\", "/")
    if raw.endswith(".py"):
        raw = raw[:-3]
    parts = [part for part in re.split(r"[/.]", raw) if part]
    if not parts:
        return []
    joined = os.path.join(*parts)
    return [joined + ".py", os.path.join(joined, "__init__.py")]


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
        # FongMi 语义：set/delete 返回 None，异常向外传。
        self._spider.setCache(key, value)
        return None

    def delete(self, key):
        self._spider.delCache(key)
        return None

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

    @property
    def ok(self):
        return self.status_code < 400

    def json(self, **kwargs):
        return json.loads(str(self), **kwargs)

    def iter_content(self, chunk_size=8192):
        if self._response is not None:
            yield from self._response.iter_content(chunk_size)
        else:
            yield self.content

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
    """协议头归一化（新旧版同口径）：键大小写不敏感去重、
    后写覆盖先写；值为 None 表示删除该头（requests 约定，
    老脚本用 {"Referer": None} 摘掉默认头），不发 "None"
    字符串。非 dict 形态（列表对/多行文本）同样容忍。"""
    if not headers:
        return headers
    if isinstance(headers, str):
        pairs = []
        for line in headers.splitlines():
            if ":" in line:
                key, _, value = line.partition(":")
                pairs.append((key.strip(), value.strip()))
        headers = pairs
    items = headers.items() if isinstance(headers, dict) else headers
    normalized = {}
    for key, value in items:
        name = str(key).strip()
        if not name:
            continue
        for existing in list(normalized):
            if existing.lower() == name.lower():
                del normalized[existing]
        if value is not None:
            normalized[name] = str(value)
    return normalized


class _NetResult(dict):
    """net.req 结果：dict 形态 {code,content,headers,error}，属性也可读。"""
    __getattr__ = dict.get



# ---- WebSocket（net.ws 单次 / net.connect 持续，与 JS 两侧同口径）----
# 标准库实现（socket+ssl 握手与帧编解码），Chaquopy 无新依赖。
# options 容错同 JS：headers/header、params、timeout/callTimeout(毫秒)、
# data/body/message/send 初始消息、heartbeat/pingInterval、pingMessage、
# reconnect(bool 或 dict)、protocols/protocol。事件 dict
# {type,content,code,reason,error,attempt}，content 文本 str/二进制 bytes。


def _ws_options(url, options, cookie=""):
    from urllib.parse import urlencode, urlparse, urlunparse
    opts = options if isinstance(options, dict) else {}
    target = str(url or "")
    params = opts.get("params") or opts.get("query")
    if isinstance(params, dict) and params:
        parts = urlparse(target)
        query = (parts.query + "&" if parts.query else "") + \
            urlencode(params, doseq=True)
        target = urlunparse(parts._replace(query=query))
    headers = _normalize_headers(
        opts.get("headers") or opts.get("header")) or {}
    lowered = {k.lower() for k in headers}
    if "user-agent" not in lowered:
        headers["User-Agent"] = DEFAULT_UA
    if cookie and "cookie" not in lowered:
        headers["Cookie"] = cookie
    heartbeat = opts.get("heartbeat", opts.get("pingInterval"))
    heartbeat_ms, heartbeat_message = 0, str(opts.get("pingMessage") or "")
    if isinstance(heartbeat, (int, float)):
        heartbeat_ms = heartbeat
    elif isinstance(heartbeat, dict):
        heartbeat_ms = heartbeat.get("interval") or heartbeat.get("ms") or 0
        heartbeat_message = str(heartbeat.get("message") or
                                heartbeat.get("data") or heartbeat_message)
    elif heartbeat is False:
        heartbeat_ms = -1
    reconnect = opts.get("reconnect")
    rec = {"enabled": reconnect is True,
           "delay": opts.get("reconnectDelayMs") or
           opts.get("reconnectDelay") or 1000,
           "max_delay": opts.get("reconnectMaxDelayMs") or 30000,
           "max_attempts": opts.get("reconnectMaxAttempts") or 0}
    if isinstance(reconnect, dict):
        rec["enabled"] = reconnect.get("enabled", True) is not False
        rec["delay"] = reconnect.get("delay") or \
            reconnect.get("delayMs") or reconnect.get("interval") or 1000
        rec["max_delay"] = reconnect.get("maxDelay") or \
            reconnect.get("maxDelayMs") or 30000
        rec["max_attempts"] = reconnect.get("maxAttempts") or \
            reconnect.get("attempts") or 0
    protocols = opts.get("protocols") or opts.get("protocol") or \
        opts.get("subprotocol") or []
    if isinstance(protocols, str):
        protocols = [protocols]
    initial_raw = None
    for key in ("data", "body", "message", "send"):
        if opts.get(key) is not None:
            initial_raw = opts[key]
            break
    initial = []
    if initial_raw is not None:
        for item in (initial_raw if isinstance(initial_raw, list)
                     else [initial_raw]):
            if isinstance(item, (bytes, bytearray)):
                initial.append((2, bytes(item)))
            elif isinstance(item, str):
                initial.append((1, item.encode("utf-8")))
            else:
                initial.append((1, json.dumps(
                    item, ensure_ascii=False).encode("utf-8")))
    timeout_ms = opts.get("callTimeout") or opts.get("timeout") or 15000
    return target, {
        "headers": headers, "timeout": max(1.0, float(timeout_ms) / 1000.0),
        "heartbeat_ms": heartbeat_ms,
        "heartbeat_message": heartbeat_message,
        "reconnect": rec, "protocols": [str(x) for x in protocols],
        "initial": initial,
    }


class _WsSocket:
    """net.connect 返回的持续连接；listener(socket, event) 在读线程回调。"""

    def __init__(self, url, options, listener=None, cookie=""):
        self._url, self._options = _ws_options(url, options, cookie)
        self._listener = listener
        self._conn = None
        self._closed = False
        self._send_lock = threading.Lock()
        self.readyState = 0
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    @property
    def isOpen(self):
        return self.readyState == 1

    def _emit(self, event):
        if self._listener:
            try:
                self._listener(self, event)
            except Exception:
                pass

    def send(self, data):
        if isinstance(data, (bytes, bytearray)):
            return self._send_frame(2, bytes(data))
        if not isinstance(data, str):
            data = json.dumps(data, ensure_ascii=False)
        return self._send_frame(1, data.encode("utf-8"))

    def _send_frame(self, opcode, payload):
        conn = self._conn
        if conn is None or self._closed:
            return False
        import os as _os
        mask = _os.urandom(4)
        length = len(payload)
        if length < 126:
            head = bytes([0x80 | opcode, 0x80 | length])
        elif length < 65536:
            head = bytes([0x80 | opcode, 0x80 | 126]) + \
                length.to_bytes(2, "big")
        else:
            head = bytes([0x80 | opcode, 0x80 | 127]) + \
                length.to_bytes(8, "big")
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        try:
            with self._send_lock:
                conn.sendall(head + mask + masked)
            return True
        except Exception:
            return False

    def close(self):
        if self._closed:
            return
        self._closed = True
        self.readyState = 3
        conn, self._conn = self._conn, None
        if conn is not None:
            try:
                self._conn = conn
                self._send_frame(8, (1000).to_bytes(2, "big"))
            except Exception:
                pass
            self._conn = None
            try:
                conn.close()
            except Exception:
                pass

    cancel = close

    def _run(self):
        rec = self._options["reconnect"]
        delay = max(0.05, float(rec["delay"]) / 1000.0)
        max_delay = max(delay, float(rec["max_delay"]) / 1000.0)
        attempt = 0
        while True:
            attempt += 1
            code, reason, error = self._session()
            if self._closed:
                self._emit({"type": "close", "code": code,
                            "reason": reason})
                break
            if error:
                self._emit({"type": "error", "error": error, "code": code})
            if not rec["enabled"] or (rec["max_attempts"] and
                                      attempt > rec["max_attempts"]):
                self._emit({"type": "close", "code": code,
                            "reason": reason})
                break
            # retry：心跳已随 session 停止，旧连接残包随连接丢弃。
            self._emit({"type": "retry", "attempt": attempt,
                        "delayMs": int(delay * 1000)})
            time.sleep(delay)
            if self._closed:
                self._emit({"type": "close", "code": code})
                break
            delay = min(max_delay, delay * 2)
        self.readyState = 3

    def _session(self):
        import socket as _socket
        import ssl as _ssl
        from urllib.parse import urlparse
        opts = self._options
        parts = urlparse(self._url)
        secure = parts.scheme in ("wss", "https")
        host = parts.hostname or ""
        port = parts.port or (443 if secure else 80)
        path = parts.path or "/"
        if parts.query:
            path += "?" + parts.query
        try:
            raw = _socket.create_connection((host, port),
                                            timeout=opts["timeout"])
            conn = _ssl.create_default_context().wrap_socket(
                raw, server_hostname=host) if secure else raw
        except Exception as exc:
            return 0, "", str(exc)
        self._conn = conn
        try:
            import os as _os
            key = base64.b64encode(_os.urandom(16)).decode()
            lines = [
                "GET %s HTTP/1.1" % path,
                "Host: %s" % (parts.netloc or host),
                "Upgrade: websocket", "Connection: Upgrade",
                "Sec-WebSocket-Key: %s" % key,
                "Sec-WebSocket-Version: 13",
            ]
            if opts["protocols"]:
                lines.append("Sec-WebSocket-Protocol: " +
                             ", ".join(opts["protocols"]))
            for name, value in opts["headers"].items():
                if name.lower() not in ("host", "upgrade", "connection",
                                        "sec-websocket-key",
                                        "sec-websocket-version",
                                        "sec-websocket-protocol"):
                    lines.append("%s: %s" % (name, value))
            conn.sendall(("\r\n".join(lines) + "\r\n\r\n")
                         .encode("utf-8"))
            buffer = b""
            while b"\r\n\r\n" not in buffer:
                chunk = conn.recv(4096)
                if not chunk:
                    return 0, "", "WebSocket 握手被关闭"
                buffer += chunk
                if len(buffer) > 65536:
                    return 0, "", "WebSocket 握手响应过大"
            head, _, rest = buffer.partition(b"\r\n\r\n")
            status = int(head.split(b" ", 2)[1])
            if status != 101:
                return status, "", "WebSocket 握手失败 HTTP %d" % status
            self.readyState = 1
            self._emit({"type": "open", "code": 101})
            for opcode, payload in opts["initial"]:
                if not self._send_frame(opcode, payload):
                    return 0, "", "WebSocket 初始消息发送失败"
            stop_heartbeat = self._heartbeat()
            try:
                return self._read_loop(conn, rest)
            finally:
                stop_heartbeat.set()
        except Exception as exc:
            if self._closed:
                return 1000, "", None
            return 0, "", str(exc)
        finally:
            if self._conn is conn:
                self._conn = None
            try:
                conn.close()
            except Exception:
                pass

    def _heartbeat(self):
        stop = threading.Event()
        interval_ms = self._options["heartbeat_ms"]
        if interval_ms < 0:
            return stop
        interval = (interval_ms or 30000) / 1000.0
        message = self._options["heartbeat_message"]

        def beat():
            while not stop.wait(interval):
                if message:
                    ok = self._send_frame(1, message.encode("utf-8"))
                else:
                    ok = self._send_frame(9, b"")
                if not ok:
                    conn = self._conn
                    if conn is not None:
                        try:
                            conn.close()
                        except Exception:
                            pass
                    return
        threading.Thread(target=beat, daemon=True).start()
        return stop

    def _read_loop(self, conn, buffer):
        fragments = []
        fragment_opcode = None
        while True:
            while len(buffer) < 2:
                chunk = conn.recv(65536)
                if not chunk:
                    return (1000, "", None) if self._closed else \
                        (0, "", "WebSocket 连接被关闭")
                buffer += chunk
            first, second = buffer[0], buffer[1]
            fin, opcode = bool(first & 0x80), first & 0x0F
            masked, length = bool(second & 0x80), second & 0x7F
            offset = 2
            if length == 126:
                while len(buffer) < offset + 2:
                    buffer += conn.recv(65536)
                length = int.from_bytes(buffer[offset:offset + 2], "big")
                offset += 2
            elif length == 127:
                while len(buffer) < offset + 8:
                    buffer += conn.recv(65536)
                length = int.from_bytes(buffer[offset:offset + 8], "big")
                offset += 8
            if length > 64 * 1024 * 1024:
                return 1009, "", "WebSocket 消息过大"
            mask = b""
            if masked:
                while len(buffer) < offset + 4:
                    buffer += conn.recv(65536)
                mask = buffer[offset:offset + 4]
                offset += 4
            while len(buffer) < offset + length:
                chunk = conn.recv(65536)
                if not chunk:
                    return 0, "", "WebSocket 连接被关闭"
                buffer += chunk
            payload = buffer[offset:offset + length]
            buffer = buffer[offset + length:]
            if masked:
                payload = bytes(b ^ mask[i % 4]
                                for i, b in enumerate(payload))
            if opcode == 8:
                code = int.from_bytes(payload[:2], "big") \
                    if len(payload) >= 2 else 1005
                reason = payload[2:].decode("utf-8", "replace") \
                    if len(payload) > 2 else ""
                return code, reason, None
            if opcode == 9:
                self._send_frame(10, payload)
                continue
            if opcode == 10:
                continue
            if opcode in (1, 2):
                fragment_opcode = opcode
                fragments = [payload]
            elif opcode == 0:
                fragments.append(payload)
            else:
                continue
            if not fin:
                continue
            data = b"".join(fragments)
            is_text = fragment_opcode == 1 or opcode == 1
            fragments, fragment_opcode = [], None
            content = data.decode("utf-8", "replace") if is_text else data
            self._emit({"type": "message", "content": content,
                        "data": content})


def _ws_once(url, options, cookie=""):
    """net.ws 单次交换：code=101、首个完整消息后关闭。"""
    done = threading.Event()
    outcome = {}

    def listener(socket, event):
        if event["type"] == "message" and not done.is_set():
            outcome.update(code=101, content=event["content"])
            done.set()
        elif event["type"] in ("error", "close") and not done.is_set():
            outcome.update(code=event.get("code") or 0, content="",
                           error=event.get("error") or
                           "WebSocket 已关闭" +
                           (("：" + event["reason"])
                            if event.get("reason") else ""))
            done.set()

    opts = dict(options or {})
    opts["reconnect"] = False
    timeout = float(opts.get("callTimeout") or opts.get("timeout")
                    or 15000) / 1000.0
    socket = _WsSocket(url, opts, listener, cookie)
    if not done.wait(timeout):
        socket.close()
        return _NetResult(code=0, content="", headers={}, url=str(url),
                          error="WebSocket 超时")
    socket.close()
    content = outcome.get("content", "")
    mode = int(opts.get("buffer") or 0)
    if mode == 3 and isinstance(content, str):
        content = content.encode("utf-8")
    elif mode == 1:
        raw = content if isinstance(content, bytes) else \
            str(content).encode("utf-8")
        content = [b - 256 if b > 127 else b for b in raw]
    elif mode == 2:
        raw = content if isinstance(content, bytes) else \
            str(content).encode("utf-8")
        content = base64.b64encode(raw).decode()
    result = _NetResult(code=outcome.get("code", 0), content=content,
                        headers={}, url=str(url))
    if outcome.get("error"):
        result["error"] = outcome["error"]
    return result


class _NetSession:
    """net.session()：隔离 Cookie 的会话，with 用法，close 后不可用。"""

    def __init__(self, spider):
        import requests
        self._spider = spider
        self._session = requests.Session()
        # 站源证书过期/自签很常见，FongMi OkHttp 侧同样宽容；
        # 不关校验整站 SSL 报错。脚本显式传 verify 时以脚本为准。
        self._session.verify = False
        try:
            import urllib3
            urllib3.disable_warnings()
        except Exception:
            pass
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

    def ws(self, url, options=None):
        return _ws_once(url, options, self.getCookie(url))

    def connect(self, url, options=None, callback=None):
        socket = _WsSocket(url, options, callback, self.getCookie(url))
        self._spider._ws_sockets().add(socket)
        return socket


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
        return _ws_once(url, options, self.getCookie(url))

    def connect(self, url, options=None, callback=None):
        socket = _WsSocket(url, options, callback, self.getCookie(url))
        self._spider._ws_sockets().add(socket)
        return socket

    def close(self):
        for socket in list(self._spider._ws_sockets()):
            socket.close()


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

    # 本地代理并发上限：ThreadingHTTPServer 每请求一线程且
    # 无上限，播放器分片请求+Go 预取+封面并发打进来时，
    # 慢上游会让代理线程（每条带 Chaquopy 线程状态与栈）
    # 无界累积，叠播放内存被系统杀进程。超限排队等待，
    # 等满回 503 让播放器重试，不再无限开线程。
    _PROXY_MAX_CONCURRENT = 16
    _PROXY_WAIT_SECONDS = 10.0

    def _proxy_semaphore(self):
        sem = self.__dict__.get("_proxy_sem")
        if sem is None:
            limit = max(1, int(getattr(
                self, "_PROXY_MAX_CONCURRENT", 16) or 16))
            sem = self.__dict__.setdefault(
                "_proxy_sem", threading.BoundedSemaphore(limit))
        return sem

    def __init__(self):
        self.extend = ""
        self._session = None
        # 老脚本常用 self.header；headers 属性与之同步（见下）。
        # 子类 def header() 方法形态不写实例属性遮挡它
        # （实测 py.json 香肠派对等站 self.header() 撞 dict）。
        if not callable(getattr(type(self), "header", None)):
            self.header = {"User-Agent": DEFAULT_UA}
        self._headers = None
        # 站点 key（配置里的 key）：runner 在 init 前注入，
        # 缓存隔离靠它；无注入时为空串。
        self.siteKey = ""
        # 缓存目录：runner 注入脚本目录旁 .spider-cache/；
        # 未注入时用环境变量/临时目录兜底（见 _cache_file）。
        self._cache_dir = None
        self._local_store = None
        self._dialog = None
        self._net = None
        self._js = None
        self._ttl = {}
        # 脚本路径/目录：runner 在 init 前注入，loadModule 靠它
        # 找同目录依赖；未注入时按子类文件位置兜底。
        self._script_path = None
        self._script_dir = None
        self._loaded_modules = {}
        # 实例级小缓存（个别脚本当 self.cache 用，带不带 TTL 自理）。
        self.cache = {}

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
        header = getattr(self, "header", {"User-Agent": DEFAULT_UA})
        # 子类把 header 写成方法（def header(self): return {...}）
        # 时调用取 dict，不把 bound method 当头合并。
        if callable(header):
            try:
                header = header()
            except Exception:
                header = {"User-Agent": DEFAULT_UA}
        return header if isinstance(header, dict) else {
            "User-Agent": DEFAULT_UA}

    @headers.setter
    def headers(self, value):
        self._headers = value
        # 子类 def header() 方法形态不写实例属性遮挡它。
        if not callable(getattr(type(self), "header", None)):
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

    def setExtendInfo(self, extend=""):
        """旧版 FongMi/Chaquopy 壳初始化面：存 extend 原文。

        runner 在子类覆写了本方法时于 init 前调用一次；
        子类 init 里再调一次（常见模板写法）也只是重复赋值。
        extend 可能是字符串（JSON 原文）或 dict，原样保存。
        """
        self.extend = extend if extend is not None else ""
        return None

    def getName(self):
        return type(self).__name__

    def getDependence(self):
        """依赖模块名列表（不带 .py，文件与脚本同目录）。

        runner 在 init 前逐个 loadModule 预加载；缺文件只告警
        不中断 init，真正用到时 loadModule 再抛明确错误。
        """
        return []

    def _dep_search_dirs(self):
        dirs = []
        for candidate in (getattr(self, "_script_dir", None),
                          os.path.dirname(
                              getattr(self, "_script_path", "") or "")):
            if candidate and candidate not in dirs:
                dirs.append(candidate)
        try:
            own = os.path.dirname(os.path.abspath(
                inspect.getfile(type(self))))
            if own and own not in dirs:
                dirs.append(own)
        except (TypeError, OSError):
            pass
        cwd = os.getcwd()
        if cwd not in dirs:
            dirs.append(cwd)
        return dirs

    def loadModule(self, name):
        """加载依赖模块：脚本同目录优先，按路径+mtime 缓存。

        ``crypto = self.loadModule("crypto_core")`` 后用
        ``crypto.xxx``；名字带不带 .py、点分包名、子目录路径都可。
        同目录没有时回退普通 import（标准库/已装包）。
        依赖模块里再 ``import`` 同目录兄弟模块也成立
        （加载期间脚本目录在 sys.path 头部）。
        """
        raw = str(name or "").strip()
        loaded = getattr(self, "_loaded_modules", None)
        if loaded is None:
            loaded = {}
            self._loaded_modules = loaded
        dirs = self._dep_search_dirs()
        path = None
        for directory in dirs:
            for relative in _dep_candidates(raw):
                candidate = os.path.join(directory, relative)
                if os.path.isfile(candidate):
                    path = os.path.abspath(candidate)
                    break
            if path:
                break
        if path is None:
            try:
                return importlib.import_module(raw[:-3]
                                               if raw.endswith(".py")
                                               else raw)
            except ImportError:
                raise ImportError(
                    "依赖模块 %s 不存在（已找目录：%s；"
                    "getDependence 的模块文件须与脚本同目录）"
                    % (raw, "、".join(dirs)))
        try:
            stat = os.stat(path)
            stamp = (path, int(stat.st_mtime), stat.st_size)
        except OSError:
            stamp = (path, 0, 0)
        if loaded.get(raw, (None,))[0] == stamp:
            return loaded[raw][1]
        with _DEP_LOCK:
            module = _DEP_MODULES.get(stamp)
            if module is None:
                digest = hashlib.md5(path.encode("utf-8")).hexdigest()[:12]
                plain = re.split(r"[/.]", raw.replace(".py", ""))[-1]
                module_name = "candy_dep_%s_%s" % (digest, plain)
                spec = importlib.util.spec_from_file_location(
                    module_name, path)
                module = importlib.util.module_from_spec(spec)
                sys.modules[module_name] = module
                script_dir = os.path.dirname(path)
                inserted = script_dir not in sys.path
                if inserted:
                    sys.path.insert(0, script_dir)
                try:
                    spec.loader.exec_module(module)
                except Exception:
                    sys.modules.pop(module_name, None)
                    raise
                finally:
                    if inserted and script_dir in sys.path:
                        sys.path.remove(script_dir)
                _DEP_MODULES[stamp] = module
                # 平名注册：脚本随后 `import crypto_core` 也能拿到
                # 同一份；已有同名模块（别的站点/已装包）不覆盖。
                if plain and plain not in sys.modules:
                    sys.modules[plain] = module
        loaded[raw] = (stamp, module)
        return module

    # 蛇形别名，个别脚本写法。
    load_module = loadModule

    def loadSpider(self, name):
        """新版：加载子爬虫类并实例化，共享本站 net/local/siteKey，
        不自动 init（父爬虫在 init 里自行 child.init(extend)）。"""
        module = self.loadModule(name)
        clazz = None
        for value in vars(module).values():
            if (inspect.isclass(value) and value is not Spider
                    and issubclass(value, Spider)):
                if value.__name__ == "Spider":
                    clazz = value
                    break
                clazz = clazz or value
        if clazz is None:
            raise ImportError("子爬虫 %s 中未找到 Spider 子类" % name)
        child = clazz()
        for attr in ("siteKey", "_cache_dir", "_script_path", "_script_dir",
                     "_local_store", "_net", "_dialog", "_js"):
            try:
                setattr(child, attr, getattr(self, attr, None))
            except Exception:
                pass
        return child

    # 旧版工具别名（新版已移除，兼容旧爬虫保留）。
    def str2json(self, text):
        return json.loads(text)

    def json2str(self, obj):
        return json.dumps(obj, ensure_ascii=False)

    def removeHtmlTags(self, src):
        return re.sub(r"<[^>]*>", "", str(src or ""))

    def cleanText(self, src):
        return re.sub(
            "[\U0001F600-\U0001F64F\U0001F300-\U0001F5FF"
            "\U0001F680-\U0001F6FF\U0001F1E0-\U0001F1FF]",
            "", str(src or ""))

    def getDanmakuUrl(self, id):
        return self.danmakuUrl(id)

    def isVideoFormat(self, url):
        """直链判定默认：常见流媒体/视频扩展名（去 query 后）。

        子类覆写时以子类为准；不覆写时 .m3u8/.mp4 等直链
        不必再走嗅探。"""
        text = str(url or "").split("?", 1)[0].split("#", 1)[0].lower()
        return text.endswith((
            ".m3u8", ".mp4", ".flv", ".mkv", ".avi", ".mov",
            ".ts", ".mpd", ".webm", ".wmv", ".m4v", ".3gp",
        ))

    def manualVideoCheck(self):
        return False

    def localProxy(self, param=None):
        """旧版本地代理入口默认：转 proxy（子类只写新名时）。"""
        if getattr(type(self), "proxy", None) is not getattr(
                Spider, "proxy", None):
            return self.proxy(param)
        raise IOError("spider has no proxy/localProxy")

    # 新版 FongMi 面：proxy/action/liveContent，默认同上游基类语义。
    def proxy(self, params=None):
        return self.localProxy(params)

    def action(self, action=None):
        return {"msg": ""}

    def liveContent(self, url=""):
        return ""

    def danmaku(self, id, emit=None):
        """即时弹幕入口默认无来源，返回停止函数。"""
        return lambda: None

    def danmakuUrl(self, id):
        return self.getProxyUrl({"type": "danmu", "id": str(id)})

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

    def _ws_sockets(self):
        sockets = getattr(self, "_ws_socket_set", None)
        if sockets is None:
            sockets = set()
            self._ws_socket_set = sockets
        return sockets

    def destroy(self):
        # 本地/局域网代理服务一并关停：dispose 后旧实例不应
        # 继续占用端口并分发请求（端口随机无冲突，但旧脚本
        # 代码继续可达是残留面）。
        for attr in ("_proxy_server", "_proxy_lan_server"):
            server = getattr(self, attr, None)
            if server is not None:
                try:
                    server.shutdown()
                    server.server_close()
                except Exception:
                    pass
                try:
                    setattr(self, attr, None)
                except Exception:
                    pass
        self._proxy_port = None
        self._proxy_lan = None
        for socket in list(getattr(self, "_ws_socket_set", ()) or ()):
            try:
                socket.close()
            except Exception:
                pass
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
            self._session.verify = False
            try:
                import urllib3
                urllib3.disable_warnings()
            except Exception:
                pass
            self._session.headers.update({"User-Agent": DEFAULT_UA})
        return self._session

    @session.setter
    def session(self, value):
        # 老脚本 __init__ 里 self.session = requests.Session()：
        # FongMi 基类无此只读属性冲突，糖果必须容忍赋值。
        self._session = value

    def _wrap(self, response):
        # 响应体封顶 20MB 与 Go 侧对齐，防大响应 OOM 闪退。
        content = response.content or b""
        if len(content) > 20 * 1024 * 1024:
            raise ValueError("响应过大，已拒绝")
        response.encoding = response.apparent_encoding or response.encoding
        return SpiderResponse(response.text, response)

    @staticmethod
    def _timeout(value):
        # 脚本传 None/超限不能关掉超时挂死宿主，钳到 1~30 秒。
        try:
            seconds = float(value) if value is not None else DEFAULT_TIMEOUT
        except (TypeError, ValueError):
            return DEFAULT_TIMEOUT
        return min(max(seconds, 1), 30)

    def _merged_headers(self, headers):
        """站点默认头（self.header/headers，init 里常设 UA/Referer/
        Cookie）打底，单次请求头覆盖（大小写不敏感）。
        旧版 TVBox 基类 fetch 默认带 self.header，不合并会丢
        init 里设的 Referer/Cookie 导致整站 403。"""
        merged = {}
        try:
            base = self.headers
        except Exception:
            base = None
        if isinstance(base, dict):
            merged.update(_normalize_headers(base) or {})
        if headers:
            # 显式头覆盖默认头（大小写不敏感）；值为 None 的
            # 显式头表示删除默认头，不只是不覆盖。
            raw = headers if isinstance(headers, dict) else {}
            deleted = {str(k).lower() for k, v in raw.items()
                       if v is None}
            explicit = _normalize_headers(headers) or {}
            overridden = {k.lower() for k in explicit} | deleted
            for key in list(merged):
                if key.lower() in overridden:
                    del merged[key]
            merged.update(explicit)
        return merged or None

    def _request_retry(self, send):
        """连接被对端提前关闭/响应截断时重试一次（FongMi OkHttp
        自带连接失败重试；requests 不重试，接口站脚本请求常
        IncompleteRead 整站空/报错，实测免登悦视界分类即此形态）。"""
        try:
            return send()
        except Exception as exc:
            name = type(exc).__name__
            if name not in ("IncompleteRead", "ChunkedEncodingError",
                            "ConnectionError", "ProtocolError"):
                raise
            return send()

    def fetch(self, url, params=None, headers=None,
              timeout=DEFAULT_TIMEOUT, cookies=None, **kwargs):
        """GET：返回值既是响应文本，也是带 .text/.json() 的响应对象。

        签名按旧版 TVBox 基类 fetch(url, params, headers, timeout)
        排列，位置传参不串位；cookies 关键字另传。timeout 位置
        误传 dict/str（cookies 形态）时自动纠正。
        """
        if cookies is None and (isinstance(timeout, dict) or
                (isinstance(timeout, str) and "=" in timeout)):
            cookies, timeout = timeout, DEFAULT_TIMEOUT
        if isinstance(headers, (int, float)) and not isinstance(
                headers, bool):
            timeout, headers = headers, None
        kwargs.setdefault("verify", False)
        merged = self._merged_headers(headers)
        normalized_cookies = _normalize_cookies(cookies)
        timeout_value = self._timeout(timeout)
        response = self._request_retry(lambda: self.session.get(
            url,
            params=params,
            headers=merged,
            cookies=normalized_cookies,
            timeout=timeout_value,
            **kwargs
        ))
        return self._wrap(response)

    # get 是 fetch 的别名，兼容两种写法。
    def get(self, url, params=None, headers=None,
            timeout=DEFAULT_TIMEOUT, cookies=None, **kwargs):
        return self.fetch(
            url, params=params, headers=headers, cookies=cookies,
            timeout=timeout, **kwargs
        )

    def post(self, url, data=None, json=None, headers=None,
             timeout=DEFAULT_TIMEOUT, params=None, cookies=None, **kwargs):
        """POST 并返回同 fetch 的响应。

        签名按旧版 TVBox 基类 post(url, data, json, headers, timeout)
        排列：第三个位置参数是 json 体（dict/list），不是 params；
        params/cookies 关键字另传。data 为 dict 时表单提交，
        字符串/bytes 原样发送。
        """
        if cookies is None and (isinstance(timeout, dict) or
                (isinstance(timeout, str) and "=" in timeout)):
            cookies, timeout = timeout, DEFAULT_TIMEOUT
        if isinstance(headers, (int, float)) and not isinstance(
                headers, bool):
            timeout, headers = headers, None
        if json is None and "json" in kwargs:
            json = kwargs.pop("json")
        kwargs.setdefault("verify", False)
        merged = self._merged_headers(headers)
        normalized_cookies = _normalize_cookies(cookies)
        timeout_value = self._timeout(timeout)
        response = self._request_retry(lambda: self.session.post(
            url,
            data=data,
            json=json,
            params=params,
            headers=merged,
            cookies=normalized_cookies,
            timeout=timeout_value,
            **kwargs
        ))
        return self._wrap(response)

    def request(self, url, method="GET", **kwargs):
        """通用请求别名：method 决定走 fetch 还是 post。"""
        if str(method or "GET").upper() == "POST":
            return self.post(url, **kwargs)
        kwargs.pop("data", None)
        kwargs.pop("json", None)
        return self.fetch(url, **kwargs)

    def html(self, content, headers=None, cookies=None,
             timeout=DEFAULT_TIMEOUT):
        """返回 BeautifulSoup 对象，两种旧写法都成立：

        html(url) 先 GET 再解析；html(已取到的 HTML 文本/bytes/
        fetch 返回值) 直接解析（新版 FongMi 参考面是后者）。
        以 http:// 或 https:// 开头的字符串按 URL 处理，其余按文本。
        """
        from bs4 import BeautifulSoup

        if isinstance(content, bytes):
            content = content.decode("utf-8", "replace")
        text = str(content or "")
        if text.strip().lower().startswith(("http://", "https://")):
            text = str(self.fetch(text.strip(), headers=headers,
                                  cookies=cookies, timeout=timeout))
        soup = BeautifulSoup(text, "html.parser")
        # 旧脚本拿 html() 结果直接 .xpath（lxml 面）：给 soup
        # 挂 xpath，内部用 lxml 解析同一份文本分发，bs4 面不变。
        def _xpath(expr, **kwargs):
            from lxml import etree
            root = getattr(soup, "_candy_lxml_root", None)
            if root is None:
                root = etree.HTML(text)
                soup._candy_lxml_root = root
            if root is None:
                return []
            return root.xpath(expr, **kwargs)
        try:
            soup.xpath = _xpath
        except Exception:
            pass
        return soup

    def _proxy_handler(self):
        """代理请求处理器（回环/局域网共用同一分发逻辑）。"""
        import threading
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from urllib.parse import parse_qsl, urlparse

        spider = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def _handle(self):
                semaphore = spider._proxy_semaphore()
                wait = float(getattr(
                    spider, "_PROXY_WAIT_SECONDS", 10.0) or 10.0)
                if not semaphore.acquire(timeout=wait):
                    try:
                        self.send_response(503)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                    except Exception:
                        pass
                    return
                try:
                    self._handle_inner()
                finally:
                    semaphore.release()

            def _handle_inner(self):
                parsed = urlparse(self.path)
                params = dict(parse_qsl(parsed.query, keep_blank_values=True))
                remote = self.client_address[0] if self.client_address else ""
                if remote not in ("127.0.0.1", "::1"):
                    # 局域网投屏：只接受私网来源+令牌+本站 siteKey。
                    import ipaddress
                    import hmac
                    token = getattr(spider, "_proxy_token", "")
                    site_key = getattr(spider, "siteKey", "") or ""
                    try:
                        octets = [int(x) for x in remote.split(".")]
                        private = octets[0] == 10 or \
                            (octets[0] == 172 and 16 <= octets[1] <= 31) or \
                            (octets[0] == 192 and octets[1] == 168)
                    except Exception:
                        private = False
                    if not private or not token or not hmac.compare_digest(
                            params.get("__cvToken", ""), token) or \
                            (site_key and params.get("siteKey") != site_key):
                        self.send_response(403)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                params.pop("__cvToken", None)
                # 请求头只作补充，不覆盖 query 里的同名参数
                # （url/do/siteKey 等以地址为准）。
                for k, v in self.headers.items():
                    params.setdefault(k, v)
                if self.command == "POST":
                    # 表单 POST 的字段同样进 param（query 优先）。
                    try:
                        length = int(self.headers.get(
                            "Content-Length") or 0)
                    except (TypeError, ValueError):
                        length = 0
                    if 0 < length <= 1048576 and "form-urlencoded" in (
                            self.headers.get("Content-Type") or ""):
                        body = self.rfile.read(length).decode(
                            "utf-8", "replace")
                        for k, v in parse_qsl(body,
                                              keep_blank_values=True):
                            params.setdefault(k, v)
                try:
                    fn = None
                    for name in ("proxy", "localProxy"):
                        cand = getattr(spider, name, None)
                        # 子类覆写才算数，基类默认抛错不走
                        if cand is not None and getattr(
                                type(spider), name, None) is not getattr(
                                Spider, name, None):
                            fn = cand
                            break
                    if fn is None:
                        raise IOError("spider has no proxy/localProxy")
                    result = fn(params)
                    status, mime, body, headers = 200, "application/octet-stream", b"", {}
                    if isinstance(result, (list, tuple)):
                        if len(result) > 0:
                            status = int(result[0])
                        if len(result) > 1 and result[1]:
                            mime = str(result[1])
                        if len(result) > 2:
                            body = result[2]
                        if len(result) > 3 and isinstance(result[3], dict):
                            headers = result[3]
                    elif result is not None:
                        body = result
                    if isinstance(body, str):
                        body = body.encode("utf-8", "replace")
                    elif isinstance(body, (bytearray, memoryview)):
                        body = bytes(body)
                    self.send_response(status)
                    self.send_header("Content-Type", mime)
                    for k, v in (headers or {}).items():
                        if str(k).lower() not in (
                                "content-length", "transfer-encoding",
                                "content-type"):
                            self.send_header(str(k), str(v))
                    if hasattr(body, "read"):
                        self.end_headers()
                        if self.command == "HEAD":
                            return
                        while True:
                            chunk = body.read(65536)
                            if not chunk:
                                break
                            if isinstance(chunk, str):
                                chunk = chunk.encode("utf-8", "replace")
                            self.wfile.write(chunk)
                    elif isinstance(body, (bytes, bytearray)):
                        self.send_header("Content-Length", str(len(body)))
                        self.end_headers()
                        if self.command != "HEAD":
                            self.wfile.write(bytes(body))
                    else:
                        self.end_headers()
                        for chunk in body or []:
                            if isinstance(chunk, str):
                                chunk = chunk.encode("utf-8", "replace")
                            self.wfile.write(chunk)
                except Exception as exc:
                    try:
                        msg = str(exc).encode("utf-8", "replace")
                        # 代理异常统一 502（与旧壳口径一致），
                        # 播放器据此走重试/换线而非当源站错误。
                        self.send_response(502)
                        self.send_header("Content-Type", "text/plain")
                        self.send_header("Content-Length", str(len(msg)))
                        self.end_headers()
                        self.wfile.write(msg)
                    except Exception:
                        pass

            do_GET = _handle
            do_HEAD = _handle
            do_POST = _handle

        return Handler

    def _proxy_server_port(self):
        """本地代理服务：127.0.0.1 随机端口，请求分发回本爬虫
        proxy/localProxy。市面九成 Python 爬虫靠它生成播放/
        图片/弹幕内容（旧壳 9978），没有它大面积播放失败。"""
        port = getattr(self, "_proxy_port", None)
        if port:
            return port
        from http.server import ThreadingHTTPServer
        server = ThreadingHTTPServer(
            ("127.0.0.1", 0), self._proxy_handler())
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self._proxy_server = server
        self._proxy_port = server.server_address[1]
        return self._proxy_port

    def _proxy_lan_base(self):
        """局域网代理（proxyUrl local=false）：只绑私网 IPv4，
        投屏电视可达；非回环请求校验令牌+siteKey（见 Handler）。"""
        base = getattr(self, "_proxy_lan", None)
        if base:
            return base
        import ipaddress
        import secrets
        import socket as _socket
        from http.server import ThreadingHTTPServer
        lan_ip = None
        def _rfc1918(ip):
            # ipaddress.is_private 含 198.18/15 等非局域网段，只认 RFC1918。
            parts = [int(x) for x in ip.split(".")]
            return parts[0] == 10 or (parts[0] == 172 and
                                      16 <= parts[1] <= 31) or \
                (parts[0] == 192 and parts[1] == 168)
        for info in _socket.getaddrinfo(_socket.gethostname(), None,
                                        _socket.AF_INET):
            ip = info[4][0]
            if _rfc1918(ip):
                lan_ip = ip
                break
        if not lan_ip:
            # 主机名解析不到私网地址时用默认路由出口地址兜底。
            probe = _socket.socket(_socket.AF_INET, _socket.SOCK_DGRAM)
            try:
                probe.connect(("8.8.8.8", 80))
                candidate = probe.getsockname()[0]
                if _rfc1918(candidate):
                    lan_ip = candidate
            finally:
                probe.close()
        if not lan_ip:
            raise IOError("无可用局域网地址")
        self._proxy_token = secrets.token_hex(16)
        server = ThreadingHTTPServer((lan_ip, 0), self._proxy_handler())
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self._proxy_lan_server = server
        self._proxy_lan = "http://%s:%d/proxy" % (
            lan_ip, server.server_address[1])
        return self._proxy_lan

    def getPort(self):
        return self._proxy_server_port()

    def getProxyUrl(self, params=None, local=True, **kwargs):
        """代理地址：local=true 回环随机端口，false 局域网私网
        地址+令牌（投屏可达）；分发回 proxy/localProxy，
        与 FongMi 旧壳 9978 同语义。"""
        if "local" in kwargs:
            local = kwargs.pop("local")
        from urllib.parse import urlencode

        merged = {}
        if isinstance(params, dict):
            merged.update(params)
        elif params is not None:
            merged["url"] = params
        merged.update(kwargs)
        merged.setdefault("do", "py")
        if getattr(self, "siteKey", ""):
            merged.setdefault("siteKey", self.siteKey)
        if local is False:
            base = self._proxy_lan_base()
            merged["__cvToken"] = self._proxy_token
            return "%s?%s" % (base, urlencode(merged, doseq=True))
        port = self._proxy_server_port()
        return "http://127.0.0.1:%d/proxy?%s" % (port, urlencode(merged, doseq=True))

    def proxyUrl(self, params=None, local=True, **kwargs):
        return self.getProxyUrl(params, local=local, **kwargs)

    def getProxy(self, params=None, local=True, **kwargs):
        """旧版面：getProxy(local) 布尔形态与 getProxy(params) 都容忍。"""
        if isinstance(params, bool):
            local, params = params, None
        return self.getProxyUrl(params, local=local, **kwargs)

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
        # FongMi 语义对齐（师兄/F佬红果真机差异根源）：
        # - postType 缺省为 json（不是表单）：data dict 默认按
        #   JSON 正文发送，旧实现走 requests data= 表单编码，
        #   带签名的 JSON 接口（红果详情）正文全错、回空。
        # - JSON 序列化紧凑 + UTF-8 原文（ensure_ascii=False、
        #   separators 无空格），与 FongMi 宿主一致；requests
        #   json= 的空格分隔+\\uXXXX 转义会让脚本按自身序列化
        #   算的签名（Gorgon 等）对不上正文。
        # - data 已是 str/bytes（脚本预序列化并签名）原样发送，
        #   不再 json.dumps 二次编码成带引号字符串。
        # - cookie 缺省不带：不把站点 session 里历次响应攒的
        #   Cookie 自动塞进签名请求（FongMi 需 cookie:True 才
        #   带入并更新）；net.session() 隔离会话仍自动带。
        options = dict(options or {})
        method = str(options.get("method") or
                     ("POST" if "data" in options or "body" in options
                      else "GET")).upper()
        timeout = options.get("callTimeout") or options.get("timeout")
        headers = self._merged_headers(
            options.get("headers") or options.get("header")) or {}
        kwargs = {
            "params": {k: v for k, v in (options.get("params") or {}).items() if v is not None} or None,
            "timeout": (float(timeout) / 1000.0) if timeout
                       else DEFAULT_TIMEOUT,
            "allow_redirects": options.get("redirect", 1) not in (0, False, "0"),
            "verify": options.get("verify", False),
        }

        def set_content_type(value):
            if not any(k.lower() == "content-type" for k in headers):
                headers["Content-Type"] = value

        if "data" in options and method not in ("GET", "HEAD"):
            data = options["data"]
            post_type = str(options.get("postType") or "json").lower()
            if post_type == "json":
                if isinstance(data, (str, bytes, bytearray)):
                    kwargs["data"] = bytes(data) if isinstance(
                        data, bytearray) else data
                elif data is not None:
                    kwargs["data"] = json.dumps(
                        data, ensure_ascii=False,
                        separators=(",", ":")).encode("utf-8")
                set_content_type("application/json; charset=utf-8")
            elif post_type in ("form", "urlencoded"):
                kwargs["data"] = data
                set_content_type("application/x-www-form-urlencoded")
            elif post_type in ("form-data", "multipart"):
                fields = data if isinstance(data, dict) else {}
                kwargs["files"] = {
                    str(k): (None, "" if v is None else str(v).strip())
                    for k, v in fields.items()}
            else:
                kwargs["data"] = data
        elif "body" in options and method not in ("GET", "HEAD"):
            body = options["body"]
            if isinstance(body, list):
                # 原始 bytes 以 0~255 或有号 -128~127 整数数组传。
                kwargs["data"] = bytes(int(b) & 0xFF for b in body)
            else:
                kwargs["data"] = body
        kwargs["headers"] = headers or None
        cookie = options.get("cookie")
        use_session_cookies = session is not None or cookie is True
        if isinstance(cookie, dict):
            kwargs["cookies"] = cookie
        elif isinstance(cookie, str) and "=" in cookie:
            kwargs["cookies"] = _normalize_cookies(cookie)
        try:
            sess = session or self.session
            if use_session_cookies or "cookies" in kwargs:
                response = sess.request(method, url, **kwargs)
            else:
                # 绕开 Session 的 Cookie 合并：PreparedRequest
                # 直接 prepare 只带显式 headers，不攒不带 Cookie，
                # 但仍走 session 的连接池与 verify 设置。
                import requests as _requests
                prepared = _requests.PreparedRequest()
                prepared.prepare(
                    method=method, url=url,
                    headers=kwargs.get("headers"),
                    params=kwargs.get("params"),
                    data=kwargs.get("data"),
                    files=kwargs.get("files"))
                response = sess.send(
                    prepared,
                    timeout=kwargs["timeout"],
                    allow_redirects=kwargs["allow_redirects"],
                    verify=kwargs["verify"])
        except Exception as exc:
            return _NetResult(code=0, content="", headers={},
                              error=str(exc))
        buffer = options.get("buffer", 0)
        if buffer == 3:
            content = response.content
        elif buffer == 1:
            content = [b - 256 if b > 127 else b for b in response.content]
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
            headers=self._merged_headers(
                options.get("headers") or options.get("header")),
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
            tmp = "%s.%d.%d.tmp" % (path, os.getpid(),
                                    threading.get_ident())
            with open(tmp, "w", encoding="utf-8") as handle:
                json.dump(data, handle, ensure_ascii=False)
                handle.flush()
                # 设备身份等落盘后进程被杀也不能丢：fsync 再替换。
                os.fsync(handle.fileno())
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

    # 旧脚本常见别名（webhtv/TVBox 模板）。
    get_md5 = md5
    getMd5 = md5

    @staticmethod
    def sha1(text):
        if isinstance(text, str):
            text = text.encode("utf-8")
        return hashlib.sha1(text or b"").hexdigest()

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
