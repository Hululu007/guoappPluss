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
- 三平台构建脚本已接入：Windows 放 exe 旁、Linux 放 bundle 内
  （均为 `python-runtime/`）；macOS universal 包双架构各带一份
  放 .app/Contents/Resources（`python-runtime-arm64/` 与
  `python-runtime-x64/`），Apple 芯片与 Intel Mac 都能跑
  Python 站点。非构建机架构那份的依赖由构建机 pip 跨架构
  只下 wheel 装入，不依赖 Rosetta。
- Dart 侧 `lib/python_spider_host.dart` 定位顺序：环境变量
  `CANDY_PYTHON_RUNTIME`（开发）→ 本架构目录（macOS 按进程
  实际运行切片选 arm64/x64，exe 旁与 Resources 各一）→
  无后缀 `python-runtime`（Windows/Linux 与旧 macOS 包兜底）。
  运行时随包内置、不再单独下载；缺运行时 prepare 明确报错
  引导重装应用，不静默用系统 Python
  （`CANDY_PYTHON_HOST` 仅开发兜底）。
- 子进程协议：stdin/stdout JSON-lines（ping/validate/call/dispose），
  爬虫 print 改道 stderr；单次超时 60 秒杀进程重启；
  .py 任意代码以当前用户权限运行，无沙箱，仅装信任来源。
