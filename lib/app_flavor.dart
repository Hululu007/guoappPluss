/// 构建渠道标记。
///
/// 发布流水线会分别以 `--flavor mobile` 与 `--flavor tv` 打包，并在编译期
/// 通过 `--dart-define=GUOAPP_FLAVOR=...` 写入这里。电视包固定走电视界面，
/// 不再依赖用户手动切换；手机包保留「界面模式」选项。
const String appFlavor = String.fromEnvironment(
  'GUOAPP_FLAVOR',
  defaultValue: 'mobile',
);

/// 是否是电视专用安装包（leanback 风格）。
const bool isTelevisionFlavor = appFlavor == 'tv';
