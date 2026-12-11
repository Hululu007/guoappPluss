import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
/// 点「本地资源」即载入这个地址；长按或启动时重新扫描生成，
/// 新放进去的爬虫热加载进来、删掉的随之消失。脚本 api 写
/// 本机 file:// 绝对路径，安装走与接口导入相同的 prepareCatvod
/// 链，同目录依赖文件也在原地可达。
const localConfigUrl = 'http://127.0.0.1:9979/local/config.json';
const _localPort = 9979;
const _androidCandyPath = '/storage/emulated/0/Download/Candy';

class LocalResourceScan {
  const LocalResourceScan({required this.rootPath, required this.sites});

  final String rootPath;
  final List<SmartLoadSite> sites;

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
  for (final name in ['modules', 'py', 'js']) {
    try {
      await Directory('$rootPath/$name').create(recursive: true);
    } catch (_) {}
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

String localResourceConfigJson(List<SmartLoadSite> sites) =>
    const JsonEncoder.withIndent('  ').convert({
      'sites': [for (final site in sites) site.toConfigSite()],
    });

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
  return LocalResourceScan(
    rootPath: rootPath,
    sites: scanLocalResourceSites(Directory(rootPath)),
  );
}

/// 扫描 py/js 两目录并生成配置：建好 Candy 三文件夹、迁移旧版
/// modules/py|js，配置落 `modules/local/config.json`（写不了不拦，
/// 服务动态生成同一份），并确保回环服务在跑。返回扫描结果报数。
Future<LocalResourceScan> refreshLocalResources() async {
  final rootPath = await localResourceRootPath();
  await ensureCandyDirectories(rootPath);
  migrateLegacyLocalResourceDirs(rootPath);
  final sites = scanLocalResourceSites(Directory(rootPath));
  try {
    final local = Directory('$rootPath/modules/local');
    await local.create(recursive: true);
    await File(
      '${local.path}/config.json',
    ).writeAsString(localResourceConfigJson(sites), flush: true);
  } catch (_) {}
  await LocalResourceServer.ensureStarted(rootPath);
  return LocalResourceScan(rootPath: rootPath, sites: sites);
}

/// 回环配置服务：只绑 127.0.0.1:9979，只读。
/// `/local/config.json` 每次请求现扫现生成（放新文件不用重启
/// 也能被重新载入读到）；`/local/py/…`、`/local/js/…` 供脚本
/// 与同目录依赖文件，路径穿越一律拒绝。
class LocalResourceServer {
  static HttpServer? _server;
  static String _rootPath = '';

  static Future<void> ensureStarted(String rootPath) async {
    _rootPath = rootPath;
    if (_server != null) return;
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      _localPort,
    );
    _server = server;
    server.listen(_handle, onError: (_) {});
  }

  static Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length == 2 &&
          segments[0] == 'local' &&
          segments[1] == 'config.json') {
        final sites = scanLocalResourceSites(Directory(_rootPath));
        final body = utf8.encode(localResourceConfigJson(sites));
        response.headers.contentType = ContentType.json;
        response.headers.contentLength = body.length;
        if (request.method == 'GET') response.add(body);
        await response.close();
        return;
      }
      if (segments.length >= 3 &&
          segments[0] == 'local' &&
          (segments[1] == 'py' || segments[1] == 'js') &&
          !segments.contains('..')) {
        final relative = segments.sublist(1).join('/');
        final file = File('$_rootPath/$relative');
        final normalized = file.absolute.path;
        if (!normalized.startsWith('$_rootPath/${segments[1]}/') ||
            !await file.exists()) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        final length = await file.length();
        response.headers.contentType = ContentType(
          'text',
          'plain',
          charset: 'utf-8',
        );
        response.headers.contentLength = length;
        if (request.method == 'GET') {
          await response.addStream(file.openRead());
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
/// 长按刷新同口径。当前接口是别的接口时只生成配置不动站点。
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
    if (store.vodConfigAddress != localConfigUrl ||
        !store.profile.admin ||
        store.locked ||
        scan.sites.isEmpty) {
      return;
    }
    final sites = await repository.catvodSites(url: localConfigUrl);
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
