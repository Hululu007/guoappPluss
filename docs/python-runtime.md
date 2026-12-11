# Python 爬虫全端运行时

| 平台 | 执行方式 | 状态 |
|---|---|---|
| 安卓手机/TV | Chaquopy 内置（3.11） | 已有 |
| Windows/macOS/Linux | 内置离线 Python 包 + 子进程宿主 | 本批落地，待 CI/真机 |
| iOS/iPad | 同网借力安卓/PC 引擎服务 | 协议+客户端骨架，待配对 UI 与真机 |

## PC 内置离线包

- `scripts/build_python_runtime.py` 生成 `python-runtime/`：
  python-build-standalone stripped 解释器（3.12.12）+ 预装依赖
  （requests/beautifulsoup4/pycryptodome/pyquery/lxml/json5，
  与安卓 Chaquopy pip 清单对齐）+ `host/` 共享源码
  （desktop_host.py/spider_runner.py/base/spider.py/jsonpath.py，
  与安卓同一份不漂移）。瘦身后 Linux x64 约 98MB。
- 三平台构建脚本已接入：Windows 放 exe 旁、Linux 放 bundle 内、
  macOS 放 .app/Contents/Resources（universal 暂按构建机架构，
  另一架构需模块中心补装到应用支持目录）。
- Dart 侧 `lib/python_spider_host.dart` 定位顺序：环境变量
  `CANDY_PYTHON_RUNTIME` → exe 旁 → macOS Resources →
  应用支持目录 `python-runtime/`（模块中心后装落点）。
  缺运行时 prepare 明确报错引导模块中心安装，不静默用系统 Python
  （`CANDY_PYTHON_HOST` 仅开发兜底）。
- 子进程协议：stdin/stdout JSON-lines（ping/validate/call/dispose），
  爬虫 print 改道 stderr；单次超时 60 秒杀进程重启；
  .py 任意代码以当前用户权限运行，无沙箱，仅装信任来源。

## iOS/iPad 借力

- 发现：UDP 广播/组播信标（端口 48767，组播 239.255.42.100），
  与同步信标错开。
- 调用：HTTP `POST /v1/python/call`，头 `x-candy-token` 配对码
  校验（6 位数字，无码不起服务，防局域网任意下发代码）；
  脚本内容随请求下发，服务端落临时文件经本机引擎执行，
  ext/method/args 与本地通道同契约；`GET /v1/python/ping` 探活。
- 无引擎/未配对时站点 prepare/call 明确标注
  「未发现同网 Python 引擎…或本机跳过该站点」，不静默失败。
- 待补：设置页配对 UI（服务端开关+配对码展示、iOS 输入）、
  安卓/PC 服务端 executor 接线（安卓 MethodChannel 落临时文件、
  PC 子进程宿主）、借力脚本依赖文件（loadModule 同目录依赖
  暂未随请求下发）。
