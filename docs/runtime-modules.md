# 内置爬虫引擎（Python / JS 双引擎）

引擎不是站点，也不再是可下载模块：Python 与 JS 两个引擎
写死内置进壳子，随应用版本一起更新，模块中心「运行时」页签
只读展示。换 FongMi/TVBox 接口只换站点脚本与 ext，引擎不变。
Java（csp_）爬虫与 CatVod `index.js` 形态接口已不支持，
导入时明确标注跳过/报错；第三方在线仓库已删除，在线仓库
只保留官方（guoapp-modules）与个人（xg-modules）两个预置
仓库，可在模块中心切换，不提供添加仓库入口。

| 引擎 | 站点 | 内置方式 |
|---|---|---|
| Python | .py 爬虫（新旧版同一引擎） | 安卓 Chaquopy 3.11 随 APK（按 ABI 分包）；PC 内置离线包随平台包（见 `docs/python-runtime.md`）；iOS 不支持，明确标注跳过 |
| JS | catvod .js 爬虫 + type4 接口站 | 全平台 Go 核心内置引擎（catvod shim）；安卓另有 Rhino 引擎随 APK 内置（`android/shared/js-engine`） |

## 结构

- `android/shared/python-engine/` + `android/shared/python-spider/`
  （spider_runner + base.spider）、`android/shared/js-engine/`
  （含 `assets/js/catvod_shim.js`）：引擎源码由 `android/app`
  的 sourceSets 直接编进 APK；`android/runtime-api/` 只保留
  壳内引擎接口（`PythonSpiderRuntime` / `JsSpiderRuntime`）。
  原 `android/runtime-python|js|jar` 模块 APK 工程、
  `android/shared/jar-engine`、运行时 catalog
  （`scripts/runtime_catalog.py`、`Runtime modules` 工作流、
  宿主下载/安装/卸载链）已全部删除，不再单独下载引擎。
- 宿主 `SpiderBridge`：Python/JS 都走内置引擎；`kind=java`
  明确报错「Java 爬虫（csp_）已不支持」。
- Dart 侧 Python 站点走 `AndroidSpiderService`（安卓通道 /
  PC 子进程宿主，iOS 明确报错）；JS/type4 走 Go 核心。
  旧版已装的 Java 站点记录在 load 时滤掉并回收 jar 文件。
- Python 新旧兼容在共享源码内：新版 FongMi .py 五入口与旧版
  TVBox .py 老面（init/fetch/regStr/getDependence 等）
  同一引擎运行。基类另有 siteKey（宿主注入配置 key）、
  getCache/setCache/delCache 与 local.get/set/delete（按站点隔离
  持久缓存）、dialog（降级返回 None）。

## ext 传参（双引擎一致）

Python/JS 的 ext 同一口径：配置里 ext 是字符串原样透传给
爬虫 init（加密串/token/JSON 文本不改写、不拼域名），是对象/数组
序列化为 JSON 文本，缺失为空串；只有明确的相对路径
（./ ../ / 开头或裸 .json/.txt/.xml/.php 路径）才按配置地址补全。
Dart `spiderExtText/isRelativeSpiderExtPath` 与 Go
`resolveCatvodExt` 同规则，引擎只接收已规整的字符串。

## 包体积 / ABI

- 安卓 Python（Chaquopy）本就随 APK 内置、按 ABI 分包
  （arm64-v8a / armeabi-v7a / x86_64，mobile 含 x86_64，
  TV 不发 x86_64），本次无新增体积。
- 安卓 JS（Rhino）为纯 Java/dex、无 native 库，universal
  不分 ABI，新增 dex 体积未实测（需 CI 构建后核对 APK 增量）。
- PC Python 离线包体积见 `docs/python-runtime.md`（约 98MB 级，
  随平台包分发）；macOS universal 包内双架构各带一份
  （`python-runtime-arm64/`、`python-runtime-x64/`，约双倍
  体积），运行时按进程架构选目录，双架构 Python 站点均可用。
