"""糖果 PC Python 爬虫子进程宿主（Windows/macOS/Linux）。

与安卓 Chaquopy 同一份 spider_runner / base.spider，协议只是换成
stdin/stdout 的 JSON-lines：每行一个请求、每行一个响应，爬虫的
print 输出改道 stderr，不污染协议通道。

请求：{"id": 1, "op": "ping"|"validate"|"call"|"dispose",
       "scriptPath": "...", "ext": "...", "method": "homeContent",
       "args": [...], "siteKey": "..."}
响应：{"id": 1, "ok": true, "result": "<JSON 字符串或 true>"}
     {"id": 1, "ok": false, "error": "可读中文原因"}

打包形态（scripts/build_python_runtime.py 生成）：
  python-runtime/
    python(.exe) / bin/python3   内置离线解释器 + 依赖 site-packages
    host/desktop_host.py         本文件
    host/spider_runner.py        与安卓共享同一份
    host/base/spider.py          与安卓共享同一份
    host/jsonpath.py
宿主启动时把自身目录放进 sys.path 头部，base/spider_runner 直接可导入。

安全提示：.py 是任意代码，以当前用户权限在子进程运行，无沙箱；
子进程隔离只防崩溃拖死 App，不防恶意脚本。仅装信任来源。
"""

import json
import os
import sys
import threading
import traceback

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

# 协议走原始 stdout；爬虫 print 一律改道 stderr。
_PROTOCOL_OUT = sys.stdout
sys.stdout = sys.stderr

import spider_runner  # noqa: E402

_write_lock = threading.Lock()


def _send(payload):
    line = json.dumps(payload, ensure_ascii=False)
    with _write_lock:
        _PROTOCOL_OUT.write(line + "\n")
        _PROTOCOL_OUT.flush()


def _handle(request):
    op = request.get("op") or ""
    if op == "ping":
        return {
            "python": sys.version.split()[0],
            "executable": sys.executable,
            "host": _HERE,
        }
    if op == "validate":
        spider_runner.validate(request.get("scriptPath") or "")
        return True
    if op == "call":
        args = request.get("args") or []
        return spider_runner.call(
            request.get("scriptPath") or "",
            request.get("ext") or "",
            request.get("method") or "",
            json.dumps(args, ensure_ascii=False),
            request.get("siteKey") or "",
        )
    if op == "dispose":
        return spider_runner.dispose()
    raise spider_runner.SpiderError("不支持的宿主操作：%s" % op)


def main():
    _send({"id": 0, "ok": True, "result": {"ready": True,
                                           "python": sys.version.split()[0]}})
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        request_id = None
        try:
            request = json.loads(line)
            request_id = request.get("id")
            result = _handle(request)
            _send({"id": request_id, "ok": True, "result": result})
        except spider_runner.SpiderError as exc:
            _send({"id": request_id, "ok": False, "error": str(exc)})
        except Exception as exc:  # 宿主自身异常也不能让协议断流
            traceback.print_exc()
            _send({
                "id": request_id,
                "ok": False,
                "error": "Python 宿主执行失败（%s）：%s"
                         % (type(exc).__name__, str(exc)[:200]),
            })


if __name__ == "__main__":
    main()
