import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

const appBuildChannel = String.fromEnvironment('BUILD_CHANNEL');

/// 构建期显式注入的 pubspec 构建号（scripts/app_build.py 的
/// flutter_arguments 统一加 --dart-define，各端构建都走它）。
/// 有它就直接用，不再从平台 buildNumber 反推编码：平台编码各不相同
/// 且都有上限（见 [baseBuildNumber]），构建号涨过 1000 后反推必回绕。
const injectedBaseBuild = int.fromEnvironment('GUOAPP_BASE_BUILD');

class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.url,
    this.downloadUrl = '',
    this.size = 0,
    this.sha256 = '',
  });
  final String version;
  final String url;
  final String downloadUrl;

  /// 安装包完整性校验信息，旧清单没有时为 0/空，下载端跳过校验。
  final int size;
  final String sha256;
}

/// 把平台 buildNumber 还原成 pubspec 构建号（更新比较与展示共用）。
///
/// 正式包走 [injectedBaseBuild] 显式注入，原样返回、不截断，构建号
/// 过 1000 也不回绕。下面只是无注入构建（本地 flutter build/run、
/// 旧包）的兜底解码，按平台区分旧编码：
/// - Android 旧 split-per-abi 包：versionCode = ABI 前缀×1000 + 构建号
///   （armeabi-v7a=1、arm64-v8a=2、x86=3、x86_64=4），剥前缀；
///   现行逐 ABI 构建 versionCode 就是构建号本身，<1000 时原样返回。
/// - iOS 预发布包：buildNumber = 构建号×1000 + 年内日序，取商；
///   正式包 buildNumber 就是构建号，<1000 时原样返回。
/// - 其余平台 buildNumber 即构建号，原样返回。
/// 兜底解码在构建号 ≥1000 时与旧编码本身歧义（如 Android 2188 分不清
/// 是 arm64+188 还是构建号 2188），所以正式包必须靠注入自证。
int baseBuildNumber(
  String buildNumber, {
  TargetPlatform? platform,
  int injected = injectedBaseBuild,
}) {
  if (injected > 0) return injected;
  final value = int.tryParse(buildNumber.trim()) ?? 0;
  if (value < 1000) return value < 0 ? 0 : value;
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.android when value < 5000 => value % 1000,
    TargetPlatform.iOS => value ~/ 1000,
    _ => value,
  };
}

String formatDisplayVersion(
  String version, {
  String channel = appBuildChannel,
}) {
  final trimmedVersion = version.trim();
  if (trimmedVersion.isEmpty) return '';
  final trimmedChannel = channel.trim();
  if (trimmedChannel.isEmpty) return trimmedVersion;
  return '$trimmedVersion ($trimmedChannel)';
}

Future<String> currentAppVersion() async {
  final info = await PackageInfo.fromPlatform();
  return '${info.version}+${baseBuildNumber(info.buildNumber)}';
}
