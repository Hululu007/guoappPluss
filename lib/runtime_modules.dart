import 'dart:io';

import 'package:flutter/services.dart';

/// 运行时模块（引擎，不是站点）：照 FongMi catalog 形态自建，
/// 通用接口/catalog，任意宿主（含上游小果）实现同一接口即可复用。
/// 三个引擎模块：python（.py 爬虫，新旧版脚本同一引擎）、
/// js（catvod .js 爬虫）、jar（csp_ Java 爬虫）。
/// 装上即可兼容任意 FongMi/TVBox 接口，换接口只换脚本与 ext。
/// 宿主按清单下载校验后走系统安装，DexClassLoader 加载入口类；
/// 模块未装时内置引擎兜底（JS 为 Go 核心），站点照常可用。
const pythonRuntimeModuleId = 'python';
const pythonRuntimeCompatibilityId = 'candy-python-spider-v1';
const pythonRuntimePackageName = 'com.jiaguoliang.candy.runtime.python';
const jsRuntimeModuleId = 'js';
const jsRuntimeCompatibilityId = 'candy-js-spider-v1';
const jsRuntimePackageName = 'com.jiaguoliang.candy.runtime.js';
const jarRuntimeModuleId = 'jar';
const jarRuntimeCompatibilityId = 'candy-jar-spider-v1';
const jarRuntimePackageName = 'com.jiaguoliang.candy.runtime.jar';

/// 三个引擎模块 id（运行时页签/导入补装共用）。
const runtimeModuleIds = [
  pythonRuntimeModuleId,
  jsRuntimeModuleId,
  jarRuntimeModuleId,
];
const runtimeCatalogUrl =
    'https://github.com/jiaguoliang2022/guoapp/releases/download/runtime/catalog.json';

/// GitHub 加速前缀（前缀 + 完整原始地址）：国内/电视盒子直连 GitHub
/// 常超时，catalog 拉取与模块包下载都逐个试、失败自动换源、直连
/// 兜底。与宿主 RuntimeModuleManager.MIRROR_PREFIXES 及
/// scripts/runtime_catalog.py 同表，顺序即尝试顺序。
const runtimeMirrorPrefixes = [
  'https://ghproxy.imciel.com/',
  'https://gh-proxy.org/',
  'https://gh.nny.de5.net/',
  'https://gh.llkk.cc/',
  'https://edgeone.gh-proxy.org/',
  'https://ghfast.top/',
  'https://gh-proxy.com/',
];

/// 一个地址的全部下载线路：catalog 自带 mirrors 在前，再按加速
/// 前缀派生（仅 GitHub 地址），原始直连最后。原生侧同一规则。
List<String> runtimeDownloadRoutes(
  String url, [
  List<String> mirrors = const [],
]) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  final onGitHub =
      host == 'github.com' ||
      host.endsWith('.github.com') ||
      host.endsWith('githubusercontent.com');
  final routes = <String>[
    ...mirrors.where(_isHttpsUrl),
    if (onGitHub) ...runtimeMirrorPrefixes.map((prefix) => '$prefix$url'),
    url,
  ];
  return routes.toSet().toList();
}

/// catalog 清单里的一个模块包（已按本机 ABI/minSdk 选好 artifact）。
class RuntimeCatalogModule {
  const RuntimeCatalogModule({
    required this.id,
    required this.packageName,
    required this.versionCode,
    required this.versionName,
    required this.abi,
    required this.size,
    required this.sha256,
    required this.url,
    this.mirrors = const [],
  });

  final String id;
  final String packageName;
  final int versionCode;
  final String versionName;
  final String abi;
  final int size;
  final String sha256;
  final String url;

  /// catalog 自带的加速地址（旧清单没有，宿主按 url 派生）。
  final List<String> mirrors;

  /// 实际尝试顺序：mirrors + 派生加速源 + 直连兜底。
  List<String> get downloadRoutes => runtimeDownloadRoutes(url, mirrors);
}

/// 解析 catalog JSON 并选出本机可装的模块包；没有/不兼容返回 null。
/// compatibilityId 对不上当没发布（旧宿主不装用不了的新模块）。
/// 纯函数，宿主原生侧有同一套规则（RuntimeModuleManager），这里供
/// 界面预检与单测；实际下载/校验/安装在原生侧。
RuntimeCatalogModule? selectRuntimeCatalogModule(
  Map<String, dynamic> catalog, {
  required String moduleId,
  required String compatibilityId,
  required String packageName,
  required List<String> supportedAbis,
  required int sdkInt,
}) {
  final modules = catalog['modules'];
  if (modules is! List) return null;
  for (final entry in modules) {
    if (entry is! Map) continue;
    final module = entry.cast<String, dynamic>();
    if (module['id'] != moduleId) continue;
    if (module['packageName'] != packageName) continue;
    if (module['compatibilityId'] != compatibilityId) continue;
    final artifacts = module['artifacts'];
    if (artifacts is! List) continue;
    for (final raw in artifacts) {
      if (raw is! Map) continue;
      final artifact = raw.cast<String, dynamic>();
      final abi = artifact['abi'] as String? ?? '';
      final minSdk = (artifact['minSdk'] as num?)?.toInt() ?? 0;
      final url = artifact['url'] as String? ?? '';
      final sha256 = artifact['sha256'] as String? ?? '';
      final size = (artifact['size'] as num?)?.toInt() ?? 0;
      // 清单可经加速镜像到达，不可信：只认 https 地址、64 位
      // sha256 与有界大小，防镜像把下载引向明文/内网或无限大包。
      if (minSdk > sdkInt ||
          !_isHttpsUrl(url) ||
          !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256) ||
          size <= 0 ||
          size > 512 * 1024 * 1024) {
        continue;
      }
      if (abi != 'universal' && !supportedAbis.contains(abi)) continue;
      return RuntimeCatalogModule(
        id: moduleId,
        packageName: packageName,
        versionCode: (module['versionCode'] as num?)?.toInt() ?? 0,
        versionName: module['versionName'] as String? ?? '',
        abi: abi,
        size: size,
        sha256: sha256,
        url: url,
        mirrors: (artifact['mirrors'] as List? ?? const [])
            .whereType<String>()
            .where(_isHttpsUrl)
            .toList(),
      );
    }
  }
  return null;
}

bool _isHttpsUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
}

/// 已安装运行时模块状态（原生侧查询，不联网）。
class RuntimeModuleStatus {
  const RuntimeModuleStatus({
    required this.installed,
    required this.versionCode,
    required this.versionName,
    required this.compatibilityOk,
    required this.signatureOk,
    required this.restartRequired,
    required this.bundledFallback,
  });

  factory RuntimeModuleStatus.fromMap(Map<dynamic, dynamic> map) =>
      RuntimeModuleStatus(
        installed: map['installed'] == true,
        versionCode: (map['versionCode'] as num?)?.toInt() ?? 0,
        versionName: map['versionName'] as String? ?? '',
        compatibilityOk: map['compatibilityOk'] == true,
        signatureOk: map['signatureOk'] == true,
        restartRequired: map['restartRequired'] == true,
        bundledFallback: map['bundledFallback'] == true,
      );

  final bool installed;
  final int versionCode;
  final String versionName;
  final bool compatibilityOk;
  final bool signatureOk;

  /// 模块已更新但旧版已加载，重启应用才生效。
  final bool restartRequired;

  /// 宿主内置引擎兜底还在，模块没装站点也能跑。
  final bool bundledFallback;

  bool get usable => installed && compatibilityOk && signatureOk;
}

/// 运行时模块原生通道封装（仅安卓；非安卓返回 null/false）。
class RuntimeModules {
  RuntimeModules._();

  static const _channel = MethodChannel('com.guoapp/runtime');

  /// 安装最终结果回调（系统确认后），界面注册刷新状态。
  static void Function(bool success, String message)? onInstallResult;

  static bool _handlerReady = false;

  static void _ensureHandler() {
    if (_handlerReady) return;
    _handlerReady = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'installResult') {
        final args = (call.arguments as Map?) ?? const {};
        onInstallResult?.call(
          args['success'] == true,
          args['message'] as String? ?? '',
        );
      }
      return null;
    });
  }

  static Future<RuntimeModuleStatus?> status([
    String id = pythonRuntimeModuleId,
  ]) async {
    if (!Platform.isAndroid) return null;
    _ensureHandler();
    try {
      final result = await _channel.invokeMapMethod<dynamic, dynamic>(
        'status',
        {'id': id},
      );
      return result == null ? null : RuntimeModuleStatus.fromMap(result);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 检查更新（联网拉清单）：返回原生侧结果 Map，失败抛 PlatformException。
  static Future<Map<dynamic, dynamic>> checkUpdate([
    String id = pythonRuntimeModuleId,
  ]) async {
    _ensureHandler();
    return await _channel.invokeMapMethod<dynamic, dynamic>('checkUpdate', {
          'id': id,
        }) ??
        const {};
  }

  /// 下载校验并提交系统安装；最终结果经 [onInstallResult] 通知。
  static Future<Map<dynamic, dynamic>> install([
    String id = pythonRuntimeModuleId,
  ]) async {
    _ensureHandler();
    return await _channel.invokeMapMethod<dynamic, dynamic>('install', {
          'id': id,
        }) ??
        const {};
  }

  static Future<void> uninstall([String id = pythonRuntimeModuleId]) async {
    _ensureHandler();
    await _channel.invokeMethod<void>('uninstall', {'id': id});
  }
}
