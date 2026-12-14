import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path_lib;
import 'package:path_provider/path_provider.dart';

import 'android_spiders.dart';
import 'catvod_configs.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'smart_load.dart';
import 'ui/modules/module_install.dart';

/// 本地资源：影视配置的默认本地接口。
///
/// Candy 目录下分三个文件夹：`modules/` 放压缩模块包、
/// `py/` 放 Python 爬虫、`js/` 放 JS 爬虫（安卓
/// `/storage/emulated/0/Download/Candy/{modules,py,js}`），
/// 这里扫描两目录生成 FongMi 配置，经本机回环服务
/// `http://127.0.0.1:9979/local/config.json` 提供，影视配置页
/// 点「本地资源」即重新扫描生成并载入这个地址（启动时同样），
/// 新放进去的爬虫热加载进来、删掉的随之消失。脚本 api 写
/// 相对路径（`./py/甲.py`，以 config.json 所在目录即 Candy
/// 根目录为基准，口径见 local_config_paths.dart）：落盘的
/// Candy/config.json 与回环服务下发的 config 同一份相对
/// 口径，前者可直接当本地文件导入、整夹搬走仍可用，后者
/// 相对 api 另带回环令牌（解析后不继承 config 的查询串）。
/// 安装走与接口导入相同的 prepareCatvod 链，同目录依赖
/// 文件也在原地可达。
/// 无令牌的基地址（仅作识别/展示口径，实际请求必须带令牌）。
const localConfigUrl = 'http://127.0.0.1:9979/local/config.json';
const _localPort = 9979;

/// 回环服务随机令牌：同机其它应用/网页也能打 127.0.0.1，
/// 无令牌就能读走 py/js 脚本与配置。每次进程启动生成新令牌，
/// 只经 config URL（?token=）下发给自家导入链，服务端逐请求
/// 校验；旧进程的地址令牌失效，启动刷新会生成新地址同步。
final _localToken = () {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}();

/// 9979 被别的软件占时服务顺延到后续端口，实际地址随之变；
/// 判断「当前接口是本地资源」认回环任意端口的这个路径
/// （带不带令牌都认，旧版存下的无令牌地址也要识别出来刷新）。
bool isLocalConfigUrl(String? address) =>
    address != null &&
    RegExp(
      r'^http://127\.0\.0\.1:\d+/local/config\.json(\?token=[0-9a-f]+)?$',
    ).hasMatch(address.trim());

String localConfigUrlForPort(int port) =>
    'http://127.0.0.1:$port/local/config.json?token=$_localToken';
const _androidCandyPath = '/storage/emulated/0/Download/Candy';

class LocalResourceScan {
  const LocalResourceScan({
    required this.rootPath,
    required this.sites,
    this.configs = const [],
    this._configUrl,
  });

  final String rootPath;
  final List<SmartLoadSite> sites;

  /// 热加载扫描到的用户 config（带 sites 的 JSON），
  /// 相对引用以各自所在目录为基准。
  final List<CandyConfigFile> configs;
  final String? _configUrl;

  /// 回环服务实际地址（带令牌）：默认 9979，被占顺延后是实际端口。
  String get configUrl =>
      _configUrl ?? localConfigUrlForPort(LocalResourceServer.port);

  int get pythonCount => sites.where((site) => site.isPython).length;
  int get jsCount => sites.length - pythonCount;
}

/// Candy 根目录：安卓固定公共目录 Download/Candy，其它平台
/// 应用文档目录 Candy。下分 modules（压缩模块）/py/js 三文件夹。
Future<String> localResourceRootPath() async {
  if (Platform.isAndroid) return _androidCandyPath;
  final documents = await getApplicationDocumentsDirectory();
  return '${documents.path}/Candy';
}

/// 创建 Candy 三文件夹（modules/py/js），启动/刷新时调用，
/// 安装后首次启动即建好，方便用户直接放文件。
Future<void> ensureCandyDirectories(String rootPath) async {
  bool missing() => [
    'modules',
    'py',
    'js',
  ].any((name) => !Directory('$rootPath/$name').existsSync());
  for (final name in ['modules', 'py', 'js']) {
    try {
      await Directory('$rootPath/$name').create(recursive: true);
    } catch (_) {}
  }
  if (!missing()) return;
  // 安卓没给「全部文件访问」时直接建公共 Download/Candy 子目录
  // 会被系统拒（此前静默吞掉，py/js 文件夹一直没建出来）：
  // 走原生 MediaStore 在 Download/Candy/{modules,py,js} 落占位
  // 文件把目录建出来，不需要全部文件权限。
  if (Platform.isAndroid) {
    try {
      await const MethodChannel(
        'duanju/updater',
      ).invokeMethod<void>('ensureCandyDirectories');
    } catch (_) {}
  }
  if (missing()) {
    DiaryService.add(
      '[Local] Candy 三文件夹创建失败（$rootPath）：'
      '请在系统设置里给糖果开「全部文件访问」',
    );
  }
}

/// 旧版 py/js 在 modules/ 下，迁到 Candy/py、 Candy/js：
/// 逐文件移动、同名不覆盖，迁完删空旧目录。
void migrateLegacyLocalResourceDirs(String rootPath) {
  for (final name in ['py', 'js']) {
    final legacy = Directory('$rootPath/modules/$name');
    if (!legacy.existsSync()) continue;
    try {
      for (final entity in legacy.listSync(recursive: true)) {
        if (entity is! File) continue;
        final relative = entity.path.substring(legacy.path.length + 1);
        final target = File('$rootPath/$name/$relative');
        if (target.existsSync()) continue;
        target.parent.createSync(recursive: true);
        entity.renameSync(target.path);
      }
      if (legacy.listSync(recursive: true).whereType<File>().isEmpty) {
        legacy.deleteSync(recursive: true);
      }
    } catch (_) {}
  }
}

/// 只认 py/ 下的 .py 与 js/ 下的 .js（子目录递归），其余位置的
/// 脚本不算本地资源，避免模块包解压残留被误扫成站点。
List<SmartLoadSite> scanLocalResourceSites(Directory root) => [
  for (final site in scanSmartLoadDirectory(root))
    if ((site.isPython && site.relativePath.startsWith('py/')) ||
        (!site.isPython && site.relativePath.startsWith('js/')))
      site,
];

/// 生成 config 内容：api 相对路径（`./py/甲.py`/`./js/乙.js`，
/// 以 config.json 所在目录为基准）。落盘文件不带令牌；
/// 回环服务下发时传 [token] 给相对 api 带上令牌查询串，
/// 否则相对解析出的脚本地址无令牌、被服务 403 拒绝。
String localResourceConfigJson(
  List<SmartLoadSite> sites, {
  String token = '',
}) => const JsonEncoder.withIndent('  ').convert({
  'sites': [for (final site in sites) site.toConfigSite(token: token)],
});

/// 热加载扫描到的用户 config：Candy 目录里带 sites 的 JSON
/// 配置（如根目录 config.json、子目录 py/config.json、
/// 智能接口.json），相对引用以各自所在目录为基准解析，
/// 点选即按本地文件导入。生成的那份根 config.json 也在内
/// （与「本地资源」同一份相对口径）。
class CandyConfigFile {
  const CandyConfigFile({
    required this.path,
    required this.relativePath,
    required this.siteCount,
  });

  final String path;

  /// 相对 Candy 根目录的路径（正斜杠）。
  final String relativePath;
  final int siteCount;
}

/// 递归扫描 Candy 目录里的 config JSON（限深 5 层、最多 50
/// 份、单份 4MB，隐藏目录与依赖目录跳过）；只认能解析出
/// 非空 sites 的 JSON，模块 manifest 等无关 JSON 不列。
/// 目录不可读返回空，不抛错。
List<CandyConfigFile> scanCandyConfigFiles(Directory root) {
  if (!root.existsSync()) return const [];
  const skipDirectories = {'node_modules', '__pycache__', '.git'};
  final found = <CandyConfigFile>[];
  final stack = <(Directory, String, int)>[(root, '', 0)];
  while (stack.isNotEmpty && found.length < 50) {
    final (current, prefix, depth) = stack.removeLast();
    final List<FileSystemEntity> entities;
    try {
      entities = current.listSync(followLinks: false);
    } catch (_) {
      continue;
    }
    entities.sort((a, b) => a.path.compareTo(b.path));
    for (final entity in entities) {
      final name = entity.path
          .split(Platform.pathSeparator)
          .where((part) => part.isNotEmpty)
          .last;
      final relative = prefix.isEmpty ? name : '$prefix/$name';
      if (entity is Directory) {
        if (name.startsWith('.') || skipDirectories.contains(name)) continue;
        if (depth < 5) stack.add((entity, relative, depth + 1));
        continue;
      }
      if (entity is! File || !name.toLowerCase().endsWith('.json')) continue;
      try {
        final length = entity.lengthSync();
        if (length == 0 || length > 4 << 20) continue;
        final decoded = jsonDecode(entity.readAsStringSync());
        if (decoded is! Map) continue;
        final sites = decoded['sites'];
        if (sites is! List || sites.isEmpty) continue;
        found.add(
          CandyConfigFile(
            path: entity.absolute.path,
            relativePath: relative,
            siteCount: sites.length,
          ),
        );
        if (found.length >= 50) break;
      } catch (_) {
        continue;
      }
    }
  }
  found.sort((a, b) => a.relativePath.compareTo(b.relativePath));
  return found;
}

/// APP 内添加爬虫：把选中的文件写进 Candy/py 或 Candy/js，
/// 文件名只取 basename、扩展名必须与目录对应（.py/.js，大小写
/// 不敏感），同名覆盖由调用方先确认。返回落盘文件。
Future<File> writeLocalResourceFile({
  required String rootPath,
  required bool isPython,
  required String fileName,
  required List<int> bytes,
}) async {
  final name = fileName.split(RegExp(r'[/\\]')).last.trim();
  final extension = isPython ? '.py' : '.js';
  if (name.length <= extension.length ||
      !name.toLowerCase().endsWith(extension) ||
      name.startsWith('.')) {
    throw FormatException('不是 ${isPython ? 'Python' : 'JS'} 爬虫文件：$fileName');
  }
  final directory = Directory('$rootPath/${isPython ? 'py' : 'js'}');
  await directory.create(recursive: true);
  final file = File('${directory.path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// 只扫描不生成：影视配置页本地资源列表展示用。
Future<LocalResourceScan> scanLocalResources() async {
  final rootPath = await localResourceRootPath();
  // 进影视配置页就把三文件夹建好，不等点「本地资源」。
  await ensureCandyDirectories(rootPath);
  return LocalResourceScan(
    configUrl: localConfigUrlForPort(LocalResourceServer.port),
    rootPath: rootPath,
    sites: scanLocalResourceSites(Directory(rootPath)),
    configs: scanCandyConfigFiles(Directory(rootPath)),
  );
}

/// 配置文件落 Candy 根目录 `config.json`，与 modules/py/js
/// 同级，不再建 local 文件夹；旧版 `modules/local/` 与
/// `modules/config.json`（自家生成的那份）顺手删掉。
/// 写不了不拦——回环服务动态生成同一份配置。
Future<void> writeLocalResourceConfigFile(
  String rootPath,
  List<SmartLoadSite> sites,
) async {
  try {
    await Directory(rootPath).create(recursive: true);
    await File(
      '$rootPath/config.json',
    ).writeAsString(localResourceConfigJson(sites), flush: true);
  } catch (_) {}
  try {
    final legacyLocal = Directory('$rootPath/modules/local');
    if (await legacyLocal.exists()) {
      await legacyLocal.delete(recursive: true);
    }
  } catch (_) {}
  try {
    final legacyConfig = File('$rootPath/modules/config.json');
    if (await legacyConfig.exists()) {
      final decoded = jsonDecode(await legacyConfig.readAsString());
      if (decoded is Map && decoded['sites'] is List) {
        await legacyConfig.delete();
      }
    }
  } catch (_) {}
}

/// 扫描 py/js 两目录并生成配置：建好 Candy 三文件夹、迁移旧版
/// modules/py|js，配置落 `Candy/config.json`（与 py/js 同级，
/// 不再建 local 文件夹；写不了不拦，服务动态生成同一份），
/// 并确保回环服务在跑。返回扫描结果报数。
Future<LocalResourceScan> refreshLocalResources() async {
  final rootPath = await localResourceRootPath();
  await ensureCandyDirectories(rootPath);
  migrateLegacyLocalResourceDirs(rootPath);
  final sites = scanLocalResourceSites(Directory(rootPath));
  await writeLocalResourceConfigFile(rootPath, sites);
  final port = await LocalResourceServer.ensureStarted(rootPath);
  return LocalResourceScan(
    rootPath: rootPath,
    sites: sites,
    configs: scanCandyConfigFiles(Directory(rootPath)),
    configUrl: localConfigUrlForPort(port),
  );
}

/// 回环配置服务：只绑 127.0.0.1:9979，只读，逐请求校验
/// 随机令牌（config URL 的 ?token=）。
/// `/local/config.json` 每次请求现扫现生成（放新文件不用重启
/// 也能被重新载入读到）；`/local/py/…`、`/local/js/…` 供脚本
/// 与同目录依赖文件，路径穿越一律拒绝。
class LocalResourceServer {
  static HttpServer? _server;
  static Future<int>? _starting;
  static String _rootPath = '';

  /// 实际监听端口（9979 被占顺延后为顺延端口）。
  static int port = _localPort;

  /// 串行启动：启动热加载与点「本地资源」并发时只绑一次，
  /// 此前两边同时 bind 9979，后到的一边直接报端口占用。
  static Future<int> ensureStarted(String rootPath) {
    _rootPath = rootPath;
    if (_server != null) return Future.value(port);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  static Future<int> _start() async {
    // 优先 9979；被占时先探是不是自家服务（上个进程/并发残留），
    // 是就复用；是别的软件占的就顺延端口，不再整页报错。
    for (var candidate = _localPort; candidate < _localPort + 10; candidate++) {
      try {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          candidate,
        );
        _server = server;
        port = candidate;
        server.listen(_handle, onError: (_) {});
        if (candidate != _localPort) {
          DiaryService.add('[Local] 9979 被占用，本地资源服务改用 $candidate');
        }
        return port;
      } on SocketException {
        if (candidate == _localPort && await _probeOwnServer(candidate)) {
          port = candidate;
          return port;
        }
      }
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    port = server.port;
    server.listen(_handle, onError: (_) {});
    DiaryService.add('[Local] 本地资源服务改用随机端口 $port');
    return port;
  }

  /// 探 9979 上是不是自家本地资源服务（带本进程令牌回配置
  /// JSON）。上个进程残留的服务令牌不同、探不通，按被占顺延
  /// 端口另起，不复用无令牌校验口径的旧服务。
  static Future<bool> _probeOwnServer(int candidate) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.getUrl(
        Uri.parse(localConfigUrlForPort(candidate)),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      if (response.statusCode != HttpStatus.ok) return false;
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 2));
      final decoded = jsonDecode(body);
      return decoded is Map && decoded['sites'] is List;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      // 令牌校验：同机其它应用/网页打回环端口一律拒绝，
      // 配置与脚本文件都不外泄。
      if (request.uri.queryParameters['token'] != _localToken) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length == 2 &&
          segments[0] == 'local' &&
          segments[1] == 'config.json') {
        final sites = scanLocalResourceSites(Directory(_rootPath));
        // 相对 api 带令牌：按 config 地址解析出的
        // /local/py/甲.py 不继承 config 的 ?token=，
        // 不带令牌脚本下载会被下面的令牌校验 403。
        final body = utf8.encode(
          localResourceConfigJson(sites, token: _localToken),
        );
        response.headers.contentType = ContentType.json;
        response.headers.contentLength = body.length;
        if (request.method == 'GET') response.add(body);
        await response.close();
        return;
      }
      if (segments.length >= 3 &&
          segments[0] == 'local' &&
          (segments[1] == 'py' || segments[1] == 'js') &&
          // 单段里混入分隔符（%2F/%5C 解码）或 .. 一律拒绝，
          // 不让它拼出目录外路径。
          segments.every(
            (segment) =>
                segment.isNotEmpty &&
                segment != '..' &&
                !segment.contains('/') &&
                !segment.contains('\\'),
          )) {
        final file = File(
          path_lib.joinAll([_rootPath, ...segments.sublist(1)]),
        );
        // 符号链接先 resolve 再判定：py/ 里放指向目录外的链接
        // 不能把任意文件读出来。判定用 path 包 isWithin 按
        // 平台分隔符/大小写口径比，旧 startsWith 拼 '/' 在
        // Windows 上恒不匹配、文件请求恒 404。
        final String resolvedDir;
        final String resolvedFile;
        try {
          resolvedDir = await Directory(
            path_lib.join(_rootPath, segments[1]),
          ).resolveSymbolicLinks();
          resolvedFile = await file.resolveSymbolicLinks();
        } catch (_) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        if (!path_lib.isWithin(resolvedDir, resolvedFile) ||
            !await File(resolvedFile).exists()) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        final resolved = File(resolvedFile);
        final length = await resolved.length();
        response.headers.contentType = ContentType(
          'text',
          'plain',
          charset: 'utf-8',
        );
        response.headers.contentLength = length;
        if (request.method == 'GET') {
          await response.addStream(resolved.openRead());
        }
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.notFound;
      await response.close();
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {}
    }
  }
}

var _syncing = false;

/// 启动热加载：重新扫描生成配置；当前接口正是本地资源时，
/// 把站点同步到最新（新装、更新、删掉消失），与影视配置页
/// 点按刷新载入同口径。当前接口是别的接口时只生成配置不动站点。
Future<void> refreshLocalResourcesOnStartup(
  AppRepository repository,
  LocalStore store,
) async {
  if (_syncing) return;
  _syncing = true;
  try {
    final scan = await refreshLocalResources();
    DiaryService.add(
      '[Local] 本地资源扫描：Python ${scan.pythonCount} 个，'
      'JS ${scan.jsCount} 个',
    );
    if (!isLocalConfigUrl(store.vodConfigAddress) ||
        !store.profile.admin ||
        store.locked ||
        scan.sites.isEmpty) {
      return;
    }
    final sites = await repository.catvodSites(url: scan.configUrl);
    final seenIds = <String>{};
    final supported = [
      for (final site in sites)
        if (site.supported && seenIds.add(androidSpiderSiteId(site.key))) site,
    ];
    if (supported.isEmpty) return;
    final installedBefore = await repository.modules();
    var succeeded = 0;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= supported.length) return;
        try {
          final module = await repository
              .prepareCatvod(supported[index])
              .timeout(const Duration(seconds: 90));
          await applyModuleInstall(repository, store, module);
          succeeded++;
        } catch (failure) {
          DiaryService.add(
            '[Local] 本地资源站点 ${supported[index].name} 载入失败：$failure',
          );
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < 6 && i < supported.length; i++) worker(),
    ]);
    if (succeeded == 0) return;
    final keepIds = {
      for (final site in supported) androidSpiderSiteId(site.key),
    };
    for (final stale in replacedCatvodSites(
      installed: installedBefore,
      currentSiteIds: keepIds,
    )) {
      try {
        await repository.uninstallModule(stale.id);
      } catch (_) {}
    }
    try {
      await store.setSourceOrder([
        for (final site in supported) androidSpiderSiteId(site.key),
      ]);
    } catch (_) {}
    DiaryService.add('[Local] 本地资源热加载完成：$succeeded 个站点');
  } catch (failure) {
    DiaryService.add('[Local] 本地资源刷新失败：$failure');
  } finally {
    _syncing = false;
  }
}
