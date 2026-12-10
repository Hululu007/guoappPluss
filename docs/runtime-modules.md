# 运行时模块（jar / Python / JS 三引擎）

模块 = 运行时引擎，不是站点。三个模块装上即可兼容任意
FongMi/TVBox 接口：换接口只换站点脚本与 ext，引擎不变。
FongMi 仓库的模块是独立签名 APK（Python/Node/QuickJS/MPV 等），
但没有 jar 的——Java 爬虫在 FongMi 由宿主直接 DexClassLoader
加载。糖果按同一套形态自己制造三个：

| id | 引擎 | 包名 | compatibilityId | 包形态 |
|---|---|---|---|---|
| jar | Java 爬虫 csp_*（jar） | com.jiaguoliang.candy.runtime.jar | candy-jar-spider-v1 | universal |
| python | .py 爬虫（新旧版同一引擎） | com.jiaguoliang.candy.runtime.python | candy-python-spider-v1 | 按 ABI（arm64-v8a/armeabi-v7a/x86_64） |
| js | catvod .js 爬虫 | com.jiaguoliang.candy.runtime.js | candy-js-spider-v1 | universal |

## 通用接口（上游小果也能用）

接口与 catalog 都是通用格式，不绑糖果：

- `android/runtime-api/`：宿主接口库。`JarSpiderRuntime` /
  `PythonSpiderRuntime` / `JsSpiderRuntime` 三个接口同形态
  （init/validate/call/dispose，argsJson 传参、返回 JSON 字符串），
  `RuntimeModuleSpec` 常量（包名/compatibilityId/入口类/catalog 地址）。
  接口在宿主、实现 在模块；接口库同时打进两边，DexClassLoader
  父优先委托保证接口类只有宿主一份。
- catalog 清单照 FongMi schema 1（见下），任意宿主按
  id/packageName/compatibilityId/ABI/minSdk 选包、校验
  size/sha256/runtime.json 后走系统安装、DexClassLoader 加载入口类。
- 签名默认须与宿主一致。其他宿主（如上游小果）复用同一批模块包时，
  把模块发布者签名证书 SHA-256 写进自己 Manifest 的
  `com.jiaguoliang.candy.runtime.trustedSigners` meta-data
  （逗号分隔），即可加载，不必自己重签；catalog 地址也可经
  `com.jiaguoliang.candy.runtime.catalog` meta-data 改指自己的清单。

## 结构

- `android/shared/jar-engine/`、`android/shared/python-engine/` +
  `android/shared/python-spider/`（spider_runner + base.spider）、
  `android/shared/js-engine/`：引擎实现源码，宿主内置兜底与模块 APK
  共用同一份（两边 sourceSets 引入），不复制、不漂移。
- `android/runtime-jar/`、`android/runtime-python/`、
  `android/runtime-js/`：模块 APK 工程。入口类均为
  `com.jiaguoliang.candy.runtime.<id>.RuntimeEntry`，
  `assets/runtime.json` 自描述，正式签名（V1+V2+V3），无启动图标。
  Python 模块内含 Chaquopy 3.11 + requests/bs4/pycryptodome/pyquery，
  按 ABI splits 出包；JS 模块为纯 Java 解释器 + catvod 宿主面注入。
- Python 新旧兼容在共享源码内：新版 FongMi .py 五入口与旧版
  TVBox .py 老面（init/fetch/regStr/getDependence/localProxy 等）
  同一引擎运行。基类另有 siteKey（宿主注入配置 key）、
  getCache/setCache/delCache 与 local.get/set/delete（按站点隔离
  持久缓存）、getProxyUrl/proxyUrl、dialog（降级返回 None）；
  Python proxy/localProxy 经宿主 9978 本地代理分发（do=py +
  siteKey 路由，与 jar 爬虫同一服务，服务在 runtime-api
  父优先单例，catvod 侧 LocalProxy 为委托壳）。
- 宿主 `RuntimeModuleManager`：三模块统一拉清单→选包（本机 ABI
  优先序，universal 兜底）→下载校验→PackageInstaller 安装→
  子优先 DexClassLoader 加载（引擎/依赖取模块副本，接口库父优先；
  Python 的 native 库目录指向模块 lib 目录，init 传模块包 Context）。
  模块已更新但旧版已加载、或内置 Python 已先启动时标
  restartRequired，重启生效。
- 宿主 `SpiderBridge`：jar/Python 模块优先，未装/不兼容用内置
  同一份引擎兜底；JS 全平台由 Go 核心引擎运行，本桥 js 路径供
  模块引擎使用。导入含 jar/Python 站点的配置时提示补装对应模块。
- Dart `lib/runtime_modules.dart` + 运行时页签三行
  （状态/检查更新/安装/更新/卸载）。

## catalog 清单

照 FongMi schema 1：`{schema, modules:[{id, packageName,
compatibilityId, versionCode, versionName, artifacts:[{abi, minSdk,
size, sha256, url, mirrors}]}]}`，python 多 ABI 多 artifact。
`mirrors` 是可选的加速地址数组（生成脚本按 GitHub 地址自动派生）：
国内/电视盒子直连 GitHub 常超时，宿主拉 catalog 与下载模块包都
按 mirrors → 派生加速源（ghproxy.imciel.com、gh-proxy.org、
gh.nny.de5.net、gh.llkk.cc、edgeone.gh-proxy.org、ghfast.top、
gh-proxy.com）→ GitHub 直连的顺序逐条试，失败/太慢/内容校验
不过自动换源，`.part` 断点跨线路续传；旧清单没有 mirrors 时
宿主按 url 自行派生。默认地址写在
宿主 Manifest meta-data `com.jiaguoliang.candy.runtime.catalog`：
`https://github.com/jiaguoliang2022/guoapp/releases/download/runtime/catalog.json`
模板见 `docs/runtime/catalog.example.json`。

发布：手动跑 GitHub Actions `Runtime modules` 工作流——构建三个
模块 APK（正式签名）、`scripts/runtime_catalog.py` 合并生成
catalog.json、上传到 `runtime` tag 的 Release。改模块版本时同步改
`android/runtime-<id>/build.gradle.kts` 与 `assets/runtime.json`；
引擎接口不兼容变更时升 compatibilityId（旧宿主自动忽略新模块）。

## ext 传参（三引擎一致）

jar/Python/JS 的 ext 同一口径：配置里 ext 是字符串原样透传给
爬虫 init（加密串/token/JSON 文本不改写、不拼域名），是对象/数组
序列化为 JSON 文本，缺失为空串；只有明确的相对路径
（./ ../ / 开头或裸 .json/.txt/.xml/.php 路径）才按配置地址补全。
Dart `spiderExtText/isRelativeSpiderExtPath` 与 Go
`resolveCatvodExt` 同规则，模块引擎只接收已规整的字符串。

## jar 内 Go 代理的身份验证

带 Go 代理的 jar，Go 侧也验包名/签名/App 名，与 Java 白名单
兼容层同一呈现：jar staging 到含白名单包名的
`cache/jar` 目录（路径验包名 + 刷新 mtime），cache/files 目录
呈现为白名单包名子目录，`getApplicationContext` 回兼容 Context，
PackageManager 绕回真实身份的查询一并映射；签名/App 名经宿主
本地代理 `127.0.0.1:8877/proxy?do=appSignature` 等接口呈现
（引擎 `GoProxyCompatServer`，只绑回环、只答身份查询）。

## 后续（真机验证模块后再做）

1. 移除宿主内置 catvod API + Chaquopy + 引擎副本，主包瘦身；
   届时导入 jar/Python 配置必须补装模块（无兜底）。
2. runtime.json files 逐文件 sha256 校验（FongMi 有，骨架阶段
   只校验整包 sha256 + 签名 + runtime.json 关键字段）。
3. JS 模块与 Go 核心 catvod 兼容面持续对齐（async 降级局限见
   js-engine 注释）。
