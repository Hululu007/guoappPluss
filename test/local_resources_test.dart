import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_loopback.dart';
import 'package:duanju_app/local_resources.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ModuleRepository extends FakeRepository {
  _ModuleRepository(this.installedModules);

  final List<SourceModule> installedModules;
  final uninstalled = <String>[];

  @override
  Future<List<SourceModule>> modules() async => installedModules;

  @override
  Future<void> uninstallModule(String id) async => uninstalled.add(id);
}

void main() {
  // flutter_test_config 全局初始化 TestWidgetsFlutterBinding 后，
  // binding 顺带装了 mock HttpClient（所有请求回 400）；本文件测的
  // 是真实回环服务，必须恢复真实 HTTP，测完还原不影响同进程其它
  // 断言口径。
  HttpOverrides? previousOverrides;
  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  test('local resources only scan Candy/py and Candy/js', () async {
    final root = await Directory.systemTemp.createTemp('local-resources');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write('py/甲站.py', 'class Spider:\n    def homeContent(self, f): pass\n');
    write('py/helper.py', 'def decrypt(data): return data\n');
    write('js/乙站.js', 'export default class Spider { async homeContent() {} }');
    // 放错目录/根目录散放的不算本地资源。
    write('js/丙站.py', 'class Spider:\n    def homeContent(self, f): pass\n');
    write('py/丁站.js', 'export default class Spider { async homeContent() {} }');
    write('戊站.py', 'class Spider:\n    def homeContent(self, f): pass\n');
    // modules/ 是压缩模块目录，里面的脚本不算本地资源。
    write(
      'modules/己站.py',
      'class Spider:\n    def homeContent(self, f): pass\n',
    );

    final sites = scanLocalResourceSites(root);
    expect(sites.map((site) => site.name), ['甲站', '乙站']);
    final scan = LocalResourceScan(rootPath: root.path, sites: sites);
    expect(scan.pythonCount, 1);
    expect(scan.jsCount, 1);

    final config =
        jsonDecode(localResourceConfigJson(sites)) as Map<String, dynamic>;
    final entries = config['sites'] as List<dynamic>;
    expect(entries, hasLength(2));
    expect((entries[0] as Map)['api'], './py/甲站.py');
    expect((entries[1] as Map)['api'], './js/乙站.js');
    expect(localConfigUrl, 'http://127.0.0.1:9979/local/config.json');
  });

  test('writeLocalResourceFile imports into Candy/py and Candy/js', () async {
    final root = await Directory.systemTemp.createTemp('local-import');
    addTearDown(() => root.delete(recursive: true));
    final py = await writeLocalResourceFile(
      rootPath: root.path,
      isPython: true,
      fileName: '下载/甲站.py',
      bytes: 'class Spider: pass'.codeUnits,
    );
    expect(py.path, '${root.path}/py/甲站.py');
    final js = await writeLocalResourceFile(
      rootPath: root.path,
      isPython: false,
      fileName: '乙站.JS',
      bytes: 'export default {}'.codeUnits,
    );
    expect(js.path, '${root.path}/js/乙站.JS');
    expect(scanLocalResourceSites(root).map((site) => site.name), ['甲站', '乙站']);
    await expectLater(
      writeLocalResourceFile(
        rootPath: root.path,
        isPython: true,
        fileName: '丙站.js',
        bytes: const [],
      ),
      throwsFormatException,
    );
  });

  test('legacy modules/py|js migrate to Candy/py|js', () async {
    final root = await Directory.systemTemp.createTemp('local-migrate');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write('modules/py/甲站.py', 'class Spider: pass');
    write('modules/js/乙站.js', 'export default {}');
    write('py/甲站.py', 'class Spider: pass  # 已有不覆盖');
    await ensureCandyDirectories(root.path);
    migrateLegacyLocalResourceDirs(root.path);
    expect(Directory('${root.path}/modules').existsSync(), isTrue);
    expect(File('${root.path}/py/甲站.py').readAsStringSync(), contains('已有'));
    expect(File('${root.path}/js/乙站.js').existsSync(), isTrue);
    expect(Directory('${root.path}/modules/js').existsSync(), isFalse);
  });

  test('config.json sits beside py/js, legacy local folder removed', () async {
    final root = await Directory.systemTemp.createTemp('local-config');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write('py/甲站.py', 'class Spider: pass');
    write('modules/local/config.json', '{"sites":[]}');
    write('modules/config.json', '{"sites":[]}');
    final sites = scanLocalResourceSites(root);
    await writeLocalResourceConfigFile(root.path, sites);
    expect(File('${root.path}/config.json').existsSync(), isTrue);
    final config =
        jsonDecode(File('${root.path}/config.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(config['sites'], hasLength(1));
    expect(Directory('${root.path}/modules/local').existsSync(), isFalse);
    expect(File('${root.path}/modules/config.json').existsSync(), isFalse);
  });

  test('isLocalConfigUrl recognizes fallback ports only', () {
    expect(isLocalConfigUrl(localConfigUrl), isTrue);
    expect(isLocalConfigUrl('http://127.0.0.1:9983/local/config.json'), isTrue);
    expect(isLocalConfigUrl('http://127.0.0.1:9979/other.json'), isFalse);
    expect(isLocalConfigUrl('https://example.com/local/config.json'), isFalse);
    expect(isLocalConfigUrl(''), isFalse);
    expect(isLocalConfigUrl(null), isFalse);
  });

  test(
    'loopback config relative api carries token, file config clean',
    () async {
      final root = await Directory.systemTemp.createTemp('local-token');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/py/甲站.py');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('class Spider: pass');
      final sites = scanLocalResourceSites(root);
      final served =
          jsonDecode(localResourceConfigJson(sites, token: 'abc123'))
              as Map<String, dynamic>;
      expect(
        ((served['sites'] as List).first as Map)['api'],
        './py/甲站.py?token=abc123',
      );
      final onDisk =
          jsonDecode(localResourceConfigJson(sites)) as Map<String, dynamic>;
      expect(((onDisk['sites'] as List).first as Map)['api'], './py/甲站.py');
    },
  );

  test('scanCandyConfigFiles finds configs and subscriptions', () async {
    final root = await Directory.systemTemp.createTemp('local-configs');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write('config.json', '{"sites":[{"key":"a","api":"./py/甲.py"}]}');
    write('py/config.json', '{"sites":[{"key":"b","api":"../js/乙.js"}]}');
    write(
      'all-subscription.json',
      '{"name":"全部源","plugins":[{"id":"com.idj.a","name":"甲","manifest":"https://example.invalid/a.idjplugin","type":"video","adult":false},{"id":"com.idj.b","name":"乙","manifest":"https://example.invalid/b.idjplugin","type":"video","adult":true}],"cms":[]}',
    );
    write(
      'demo.idjplugin',
      '{"manifest":{"id":"com.idj.demo","name":"演示","type":"video","adult":false},"files":{"main.js":"export default {}"}}',
    );
    write('modules/manifest.json', '{"id":"x"}');
    write('js/坏.json', 'not json');
    write('js/空.json', '{"sites":[]}');
    final configs = scanCandyConfigFiles(root);
    expect(configs.map((config) => config.relativePath), [
      'all-subscription.json',
      'config.json',
      'demo.idjplugin',
      'py/config.json',
    ]);
    expect(configs.map((config) => config.siteCount), [2, 1, 1, 1]);
    final subscription = configs.first;
    expect(subscription.kind, 'subscription');
    expect(subscription.name, '全部源');
    expect(subscription.adultCount, 1);
    expect(configs[2].kind, 'plugin');
  });

  test(
    'server start is serialized and falls back when 9979 is taken',
    () async {
      final root = await Directory.systemTemp.createTemp('local-server');
      addTearDown(() => root.delete(recursive: true));
      HttpServer? blocker;
      try {
        blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 9979);
      } on SocketException {
        // 本机 9979 已被占，同样验证顺延。
      }
      addTearDown(() => blocker?.close(force: true));
      final ports = await Future.wait([
        LocalResourceServer.ensureStarted(root.path),
        LocalResourceServer.ensureStarted(root.path),
      ]);
      expect(ports[0], ports[1]);
      expect(ports[0], isNot(9979));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(
        Uri.parse(localConfigUrlForPort(ports[0])),
      );
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      final body = await response.transform(utf8.decoder).join();
      expect((jsonDecode(body) as Map)['sites'], isList);
    },
  );

  test(
    'served config relative api resolves and downloads with token',
    () async {
      final root = await Directory.systemTemp.createTemp('local-served');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/py/甲站.py');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('class Spider: pass # 甲站');
      final port = await LocalResourceServer.ensureStarted(root.path);
      final configUrl = Uri.parse(localConfigUrlForPort(port));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<(int, String)> get(Uri url) async {
        final response = await (await client.getUrl(url)).close();
        return (
          response.statusCode,
          await response.transform(utf8.decoder).join(),
        );
      }

      final (configStatus, configBody) = await get(configUrl);
      expect(configStatus, HttpStatus.ok);
      final sites = (jsonDecode(configBody) as Map)['sites'] as List;
      final api = (sites.first as Map)['api'] as String;
      // 相对 api 以 config 地址为基准解析，带令牌可直接下载脚本；
      // 这是回环 config 与落盘 config.json 相对口径一致的关键。
      expect(api, startsWith('./py/甲站.py?token='));
      final (scriptStatus, scriptBody) = await get(configUrl.resolve(api));
      expect(scriptStatus, HttpStatus.ok);
      expect(scriptBody, contains('甲站'));
      // 无令牌仍拒绝，路径穿越仍拒绝。
      final (noTokenStatus, _) = await get(
        Uri.parse('http://127.0.0.1:$port/local/py/甲站.py'),
      );
      expect(noTokenStatus, HttpStatus.forbidden);
      final token = configUrl.queryParameters['token'];
      final (escapeStatus, _) = await get(
        Uri.parse(
          'http://127.0.0.1:$port/local/py/%2e%2e%2fconfig.json?token=$token',
        ),
      );
      expect(escapeStatus, isNot(HttpStatus.ok));
    },
  );

  test('stale loopback urls heal to current port and token', () {
    for (final stale in [
      'http://127.0.0.1:9979/local/config.json?token=oldtoken',
      'http://127.0.0.1:9985/local/config.json',
      'http://127.0.0.1:9985/local/py/demo.py?token=oldtoken',
    ]) {
      final healed = Uri.parse(freshLocalResourceUrl(stale));
      expect(healed.port, localLoopbackPort);
      expect(healed.queryParameters['token'], localLoopbackToken);
      expect(isLocalResourceUrl(stale), isTrue);
    }
    // 远程与 9978/file 不改写、不去令牌。
    for (final remote in [
      'https://example.com/local/config.json?token=x',
      'http://127.0.0.1:9978/file/py/demo.py',
    ]) {
      expect(freshLocalResourceUrl(remote), remote);
      expect(stripLocalResourceToken(remote), remote);
      expect(isLocalResourceUrl(remote), isFalse);
    }
    expect(
      stripLocalResourceToken(currentLocalConfigUrl),
      'http://127.0.0.1:9979/local/config.json',
    );
  });

  test('served config encodes # in py filename so token survives', () async {
    final root = await Directory.systemTemp.createTemp('local-hash-name');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/py/甲#站.py');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('class Spider: pass # 甲#站');
    final port = await LocalResourceServer.ensureStarted(root.path);
    final configUrl = Uri.parse(localConfigUrlForPort(port));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    Future<(int, String)> get(Uri url) async {
      final response = await (await client.getUrl(url)).close();
      return (
        response.statusCode,
        await response.transform(utf8.decoder).join(),
      );
    }

    final (configStatus, configBody) = await get(configUrl);
    expect(configStatus, HttpStatus.ok);
    final sites = (jsonDecode(configBody) as Map)['sites'] as List;
    final api = (sites.first as Map)['api'] as String;
    // # 不编码会被当锚点吃掉后面的 ?token=，脚本请求恒 403。
    expect(api, startsWith('./py/甲%23站.py?token='));
    final (scriptStatus, scriptBody) = await get(configUrl.resolve(api));
    expect(scriptStatus, HttpStatus.ok);
    expect(scriptBody, contains('甲#站'));
    // 落盘口径同样编码，本地文件导入逐段解码找真实文件。
    final onDisk =
        jsonDecode(localResourceConfigJson(scanLocalResourceSites(root)))
            as Map<String, dynamic>;
    expect(((onDisk['sites'] as List).first as Map)['api'], './py/甲%23站.py');
  });

  test('uppercase Py/JS directories are scanned and served', () async {
    final root = await Directory.systemTemp.createTemp('local-upper');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write('Py/甲站.py', 'class Spider: pass # 甲站');
    write('JS/乙站.js', 'export default class Spider { homeContent() {} }');
    final sites = scanLocalResourceSites(root);
    expect(sites.map((site) => site.relativePath), ['Py/甲站.py', 'JS/乙站.js']);
    final config =
        jsonDecode(localResourceConfigJson(sites)) as Map<String, dynamic>;
    expect((config['sites'] as List).map((site) => (site as Map)['api']), [
      './Py/甲站.py',
      './JS/乙站.js',
    ]);
    // 回环地址认大写目录：令牌改写/去令牌不漏。
    const stale = 'http://127.0.0.1:9985/local/Py/demo.py?token=oldtoken';
    expect(isLocalResourceUrl(stale), isTrue);
    expect(
      stripLocalResourceToken(stale),
      'http://127.0.0.1:9979/local/Py/demo.py',
    );
    expect(Uri.parse(freshLocalResourceUrl(stale)).path, '/local/Py/demo.py');
    // 服务端按原大小写供文件。
    final port = await LocalResourceServer.ensureStarted(root.path);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final url = Uri.parse(
      'http://127.0.0.1:$port/local/Py/甲站.py?token=$localLoopbackToken',
    );
    final response = await (await client.getUrl(url)).close();
    expect(response.statusCode, HttpStatus.ok);
    expect(await response.transform(utf8.decoder).join(), contains('甲站'));
  });

  test(
    'confirmed empty marks local sites invalid, unreadable/scanError keeps them',
    () async {
      final root = await Directory.systemTemp.createTemp('local-empty');
      addTearDown(() => root.delete(recursive: true));
      Directory('${root.path}/py').createSync(recursive: true);
      Directory('${root.path}/js').createSync(recursive: true);
      expect(localResourceDirectoriesReadable(root), isTrue);
      // py 被同名文件占住/目录不存在：不可读，不清站。
      final blocked = await Directory.systemTemp.createTemp('local-blocked');
      addTearDown(() => blocked.delete(recursive: true));
      File('${blocked.path}/py').writeAsStringSync('not a dir');
      expect(localResourceDirectoriesReadable(blocked), isFalse);
      expect(
        localResourceDirectoriesReadable(Directory('${root.path}/不存在')),
        isFalse,
      );

      SourceModule module(String id, String runtime, String configUrl) =>
          SourceModule(
            id: id,
            name: id,
            runtime: runtime,
            installed: true,
            configUrl: configUrl,
          );
      final repository = _ModuleRepository([
        module('catvod-local-py', 'catvod-python', localConfigUrl),
        module(
          'catvod-local-js',
          'catvod-js',
          Uri.file('${root.path}/config.json').toString(),
        ),
        module('catvod-remote', 'catvod-js', 'https://example.com/config.json'),
        module('hongguo', '', ''),
      ]);
      final store = await openStore();
      // 不可读：一个都不动。
      expect(
        await markConfirmedEmptyLocalSitesInvalid(
          repository,
          LocalResourceScan(
            rootPath: root.path,
            sites: const [],
            readable: false,
          ),
          store,
        ),
        0,
      );
      // scanError（部分目录不可读/扫描不完整）：禁止删空标记，
      // 扫空可能只是没扫到，不能误卸/误标全部本地站。
      expect(
        await markConfirmedEmptyLocalSitesInvalid(
          repository,
          LocalResourceScan(
            rootPath: root.path,
            sites: const [],
            scanError: true,
          ),
          store,
        ),
        0,
      );
      expect(store.sourceEnabled('catvod-local-py'), isTrue);
      expect(store.sourceEnabled('catvod-local-js'), isTrue);
      // 可读且扫描完整删空：只标记本地站失效（关开关），
      // 不卸载删数据，远程站与普通模块保留。
      expect(
        await markConfirmedEmptyLocalSitesInvalid(
          repository,
          LocalResourceScan(rootPath: root.path, sites: const []),
          store,
        ),
        2,
      );
      expect(repository.uninstalled, isEmpty);
      expect(store.sourceEnabled('catvod-local-py'), isFalse);
      expect(store.sourceEnabled('catvod-local-js'), isFalse);
      expect(store.sourceEnabled('catvod-remote'), isTrue);
      expect(store.sourceEnabled('hongguo'), isTrue);
    },
  );

  test('one unreadable subdir skips only itself and marks scanError', () async {
    final root = await Directory.systemTemp.createTemp('local-scan-error');
    addTearDown(() => root.delete(recursive: true));
    final py = File('${root.path}/py/甲站.py');
    py.parent.createSync(recursive: true);
    py.writeAsStringSync('class Spider: pass');
    // modules 子目录不可读（旧实现整根递归一处抛错全表归零，
    // 又被 readable 判定放行当删空误卸全部本地站）。
    final blocked = Directory('${root.path}/modules/坏目录');
    blocked.createSync(recursive: true);
    File('${blocked.path}/x.py').writeAsStringSync('class Spider: pass');
    if (!Platform.isWindows) {
      await Process.run('chmod', ['000', blocked.path]);
      addTearDown(() => Process.run('chmod', ['755', blocked.path]));
    }
    final scan = scanLocalResourceSitesDetailed(root);
    var actuallyBlocked = false;
    try {
      blocked.listSync();
    } catch (_) {
      actuallyBlocked = true;
    }
    if (!actuallyBlocked) {
      // Windows chmod 不生效/root 无视权限时无法模拟不可读目录。
      expect(scan.sites.map((site) => site.name), ['甲站']);
      return;
    }
    // 其余目录照常扫到，失败目录只标记 scanError。
    expect(scan.sites.map((site) => site.name), ['甲站']);
    expect(scan.scanError, isTrue);
    expect(
      LocalResourceScan(
        rootPath: root.path,
        sites: const [],
        scanError: scan.scanError,
      ).confirmedEmpty,
      isFalse,
    );
  });

  test('hidden and shadow configs are not listed', () async {
    final root = await Directory.systemTemp.createTemp('local-hidden-config');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"sites":[{"key":"a"}]}');
    }

    write('config.json');
    write('.hidden.json');
    write('__MACOSX/config.json');
    write('py/._config.json');
    expect(scanCandyConfigFiles(root).map((config) => config.relativePath), [
      'config.json',
    ]);
  });

  test('loopback server heals after listener dies', () async {
    final root = await Directory.systemTemp.createTemp('local-heal');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/py/demo.py');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('class Spider: pass');
    final firstPort = await LocalResourceServer.ensureStarted(root.path);

    // 模拟监听被系统回收：底层服务已关、引用还在。此前
    // ensureStarted 永久返回死端口，热加载恒连不上。
    await LocalResourceServer.debugDefunctServer();
    final healedPort = await LocalResourceServer.ensureStarted(root.path);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(
      Uri.parse(localConfigUrlForPort(healedPort)),
    )).close();
    expect(response.statusCode, HttpStatus.ok);
    final body = await response.transform(utf8.decoder).join();
    expect((jsonDecode(body) as Map)['sites'], isList);
    // 旧地址（旧端口/旧令牌形态）改写后指向活端口。
    final stale =
        'http://127.0.0.1:$firstPort/local/py/demo.py?token=<redacted>';
    expect(Uri.parse(freshLocalResourceUrl(stale)).port, healedPort);
  });
}
