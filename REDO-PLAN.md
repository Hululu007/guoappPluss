# 糖果重头来（2026-12-09 Jordan 批准）
底座：Xanerix/guoapp 528ae30（上游最新，含新性能优化）。旧版备份标签 backup-2.1.34-20261209。
新版本号：2.2.0+160 起。

## 阶段1 底座+流水线 ✅
- .github/workflows（build/build-ios-mpv/sync-upstream）、scripts/（含 build_pages 下载页加速、红果同步）、docs/ 下载页：从旧仓搬入
- 包名/签名/更新服务器走仓库 vars/secrets（PACKAGE_NAME=com.jiaguoliang.candy），代码不写死
- 注意：scripts 与上游同名文件以旧仓为准（流水线适配），上游新改动需逐个核对

## 阶段2 Jordan 自有功能（待移植，源=push-repo）
- 应用内更新/续传/镜像/完整性校验：lib/app_updater.dart、app_update.dart、UpdaterBridge.kt、UpdateReceiver.kt、AndroidManifest/权限
- 整集缓存+预加载5%闸门：playback_preloader.dart、playback_session.dart、android_exo_player.dart
- 分类快照并发：source_catalog.dart、explore_feed.dart
- 模块差分安装/导出/热加载/公共Download目录：source_modules.dart、ui/modules/*、core_bridge.dart、native/core/module_*
- 红果内置模块+真1080：bundled-modules/、scripts/sync_hongguo_module.py+hongguo_local_patches.py
- 皮肤/ChipInk、app_flavor、品牌图标（android/ios/macos/windows 图标与 tv_banner）

## 阶段3 新增功能（待移植）
- 小智一期：lib/xiaozhi/、lib/ui/xiaozhi/、current_playback.dart、pubspec webview_flutter、详情 initialEpisode
- catvod 兼容：native/core/module_catvod.go、catvod_shim.js、ui/modules/catvod_import.dart
- 多线路：models/drama_details/playback_session/play_line_chips、native PlayLine
- 追更通知：follow_notifications.dart、FollowNotificationBridge.kt
- 崩溃上报：crash_reporter.dart、docs/crash.json（默认关）
- 设备迁移：lan_migrate.dart、ui/settings/lan_migrate_dialog.dart
- 真1080/下载页加速已含阶段1/2

## 阶段4 UI 大气深色（重写干净，参考 design-tv + 旧 V3 成果）
- 首页：站源胶囊左上（无logo口号）、搜索+小智、分类胶囊横滑（无蓝色全部）、Hero、为你推荐补齐、热门/漫剧/真人剧/AI剧板块、无继续观看、悬浮底栏
- 发现页头部与首页统一（共享 header 组件）；推荐 Hero 高清半屏
- TV：左侧导航、全幅Hero、横版卡、详情评分/线路、选集面板
- 详情/播放：多线路 chips、点击链路修复（连点拦截/整卡可点/加载意图）
- 无启动动画（纯色原生启动）

## 差异规模（阶段1后 vs 旧仓）
仅旧仓有：lib 18 项、native 4、android 4、test 6；同名改动：native 44、lib 41、android 26、ios 18。
移植原则：新文件整搬；同名文件逐个三方核对（上游新性能改动保留 + 功能嫁接），不整文件覆盖。
