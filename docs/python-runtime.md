# Python 爬虫全端运行时

| 平台 | 执行方式 | 状态 |
|---|---|---|
| 安卓手机/TV | Chaquopy 内置（3.11） | 已有 |
| Windows/macOS/Linux | 内置离线 Python 包 + 子进程宿主 | 本批落地，待 CI/真机 |
| iOS/iPad | 无 Python 运行时 | Python 站点明确标注跳过 |

## PC 内置离线包

- `scripts/build_python_runtime.py` 生成 `python-runtime/`：
  python-build-standalone stripped 解释器（3.12.12）+ 预装依赖
  （requests/beautifulsoup4/pycryptodome/pyquery/lxml/json5，
  与安卓 Chaquopy pip 清单对齐）+ `host/` 共享源码
  （desktop_host.py/spider_runner.py/base/spider.py/jsonpath.py，
  与安卓同一份不漂移）。瘦身后 Linux x64 约 98MB。
- 三平台构建脚本已接入：Windows 放 exe 旁、Linux 放 bundle 内、
  macOS 放 .app/Contents/Resources（universal 暂按构建机架构，
  另一架构机器上 Python 站点明确报错，不再后装补救）。
- Dart 侧 `lib/python_spider_host.dart` 定位顺序：环境变量
  `CANDY_PYTHON_RUNTIME`（开发）→ exe 旁 → macOS Resources。
  运行时随包内置、不再单独下载；缺运行时 prepare 明确报错
  引导重装应用，不静默用系统 Python
  （`CANDY_PYTHON_HOST` 仅开发兜底）。
- 子进程协议：stdin/stdout JSON-lines（ping/validate/call/dispose），
  爬虫 print 改道 stderr；单次超时 60 秒杀进程重启；
  .py 任意代码以当前用户权限运行，无沙箱，仅装信任来源。
