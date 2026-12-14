import 'dart:math';

/// 本地资源回环服务的令牌与地址口径（与 local_resources.dart
/// 的服务实现分开，避免 android_spiders/core_bridge 为改写
/// 旧地址反向依赖服务层形成循环导入）。
///
/// 令牌每次进程启动随机生成、端口 9979 被占时顺延，所以
/// 落盘记录里存下的回环地址（已装站点的 api/configUrl、
/// 当前接口地址）重启后必然过期：旧令牌打新服务一律 403，
/// 旧端口可能根本没服务。这些地址不能原样复用，凡是请求
/// 回环本地资源前都先经 [freshLocalResourceUrl] 改写成本
/// 进程的端口+令牌自愈，而不是把 403 抛给用户报未载入。
/// 落盘时则用 [stripLocalResourceToken] 去掉令牌再存，
/// 记录里不留会过期的凭据（导出/备份也不外泄令牌）。

/// 无令牌的基地址（仅作识别/落盘口径，实际请求必须带令牌）。
const localConfigUrl = 'http://127.0.0.1:9979/local/config.json';
const localLoopbackDefaultPort = 9979;

/// 回环服务随机令牌：同机其它应用/网页也能打 127.0.0.1，
/// 无令牌就能读走 py/js 脚本与配置。每次进程启动生成新令牌，
/// 只经 config URL（?token=）下发给自家导入链，服务端逐请求
/// 校验；旧进程的地址令牌失效，靠改写自愈（见文件头）。
final localLoopbackToken = () {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}();

/// 回环服务实际监听端口（9979 被占顺延后由服务层回写）。
var localLoopbackPort = localLoopbackDefaultPort;

/// 确保回环服务已启动的钩子，由 local_resources.dart 注册
/// （服务实现与 Candy 目录口径在那边）。改写地址前先 await
/// 它，保证端口是实际监听端口而不是默认值；未注册时
/// （单测等没走服务层的场景）只改写不启动。
Future<void> Function()? localLoopbackEnsureStarted;

/// 9979 被别的软件占时服务顺延到后续端口，实际地址随之变；
/// 判断「当前接口是本地资源」认回环任意端口的这个路径
/// （带不带令牌都认，旧版存下的无令牌/旧令牌地址也要识别
/// 出来改写刷新，不能原样拿去请求吃 403）。
bool isLocalConfigUrl(String? address) =>
    address != null &&
    RegExp(
      r'^http://127\.0\.0\.1:\d+/local/config\.json(\?token=[0-9a-f]+)?$',
    ).hasMatch(address.trim());

String localConfigUrlForPort(int port) =>
    'http://127.0.0.1:$port/local/config.json?token=$localLoopbackToken';

/// 本进程当前可用的本地资源 config 地址（实际端口+令牌）。
String get currentLocalConfigUrl => localConfigUrlForPort(localLoopbackPort);

// py/js 目录大小写不敏感：用户建的是 Py/JS 目录时相对 api
// 解析出 /local/Py/…，同样是回环本地资源，令牌改写/去令牌
// 都要认，否则落盘带旧令牌重启 403 且不自愈。
final _localResourcePattern = RegExp(
  r'^http://127\.0\.0\.1:\d+/local/(?:config\.json|[Pp][Yy]/.+|[Jj][Ss]/.+)$',
);

/// 是否回环本地资源地址（config 或 py/js 脚本，任意端口、
/// 带不带令牌都算）。9978/file 等其它回环地址不算，不改写。
bool isLocalResourceUrl(String? address) {
  if (address == null) return false;
  final text = address.trim();
  final path = text.split('?').first.split('#').first;
  return _localResourcePattern.hasMatch(path);
}

/// 把回环本地资源地址改写成本进程的端口+令牌（路径原样
/// 保留，含已 percent-encode 的中文文件名）；非本地资源
/// 地址原样返回。旧记录里的旧令牌/旧端口/无令牌地址经此
/// 自愈，不再请求出 403。
String freshLocalResourceUrl(String address) {
  final text = address.trim();
  if (!isLocalResourceUrl(text)) return address;
  final uri = Uri.parse(text);
  final query = Map<String, String>.from(uri.queryParameters)
    ..['token'] = localLoopbackToken;
  return Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: localLoopbackPort,
    path: uri.path,
    queryParameters: query,
  ).toString();
}

/// 先确保回环服务在跑（端口定下来）再改写地址；非本地
/// 资源地址直接原样返回、不触发启动。
Future<String> freshLocalResourceUrlEnsured(String address) async {
  if (!isLocalResourceUrl(address)) return address;
  try {
    await localLoopbackEnsureStarted?.call();
  } catch (_) {
    // 服务启动失败时仍按当前端口改写，请求失败的报错口径
    // 与原来一致，不在这里吞掉成别的错误。
  }
  return freshLocalResourceUrl(address);
}

/// 落盘口径：回环本地资源地址去掉令牌（端口也归一回
/// 9979 基地址形态），存下的记录不带会过期的凭据，
/// 下次使用时再经 [freshLocalResourceUrl] 补当前令牌。
/// 非本地资源地址原样返回。
String stripLocalResourceToken(String address) {
  final text = address.trim();
  if (!isLocalResourceUrl(text)) return address;
  final uri = Uri.parse(text);
  final query = Map<String, String>.from(uri.queryParameters)..remove('token');
  return Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: localLoopbackDefaultPort,
    path: uri.path,
    queryParameters: query.isEmpty ? null : query,
  ).toString();
}
