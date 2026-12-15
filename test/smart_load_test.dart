import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/android_spiders.dart';
import 'package:duanju_app/smart_load.dart';
import 'package:duanju_app/ui/modules/module_bundle.dart';
import 'package:duanju_app/ui/modules/module_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<Directory> packageRoot() async {
    final root = await Directory.systemTemp.createTemp('smart-load-test');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative, String content) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    write(
      'py/甲站.py',
      'from base.spider import Spider\nclass Spider(Spider):\n'
          '    def homeContent(self, filter): return {}\n',
    );
    write(
      'py/乙站.py',
      'class Spider:\n'
          '    def homeContent(self, filter): return {}\n',
    );
    write('py/crypto_core.py', 'def decrypt(data): return data\n');
    write('py/__init__.py', '');
    write(
      'js/丙站.js',
      'export default class Spider {\n'
          '  async homeContent() { return {}; }\n}\n',
    );
    write('js/lib/tool.js', 'export function homeContent() {}\n');
    write('html/页面.html', '<html></html>');
    write('ui/skin.py', 'class Spider:\n    def homeContent(self, f): pass\n');
    write(
      'base/spider.py',
      'class Spider:\n'
          '    def homeContent(self, filter): return {}\n',
    );
    write(
      '智能加载.py',
      'class Spider:\n'
          '    def homeContent(self, filter): return {}\n',
    );
    // CatVod 服务端 index.js（起 HTTP 服务）已删除：内容嗅探排除。
    write(
      'js/index.js',
      'import { catServerFactory } from "./server.js";\n'
          'const server = catServerFactory();\nserver.listen(9978);\n',
    );
    // 正经 JS 爬虫也可以叫 index.js：有爬虫入口就生成站点，
    // 站名取父目录。
    write(
      'js/丁站/index.js',
      'export default class Spider {\n'
          '  async homeContent() { return {}; }\n}\n',
    );
    return root;
  }

  test('scan generates py/js sites, skips deps and non-spider dirs', () async {
    final root = await packageRoot();
    final sites = scanSmartLoadDirectory(root);
    expect(sites.map((site) => site.name), ['乙站', '甲站', '丁站', '丙站']);
    expect(sites.map((site) => site.key), [
      'smart-py-乙站',
      'smart-py-甲站',
      'smart-js-丁站-index',
      'smart-js-丙站',
    ]);
    expect(sites.where((site) => site.isPython), hasLength(2));

    final site = sites.first.toCatvodSite(root.path);
    expect(site.type, 3);
    expect(site.api, startsWith('file://'));
    expect(site.api, contains('%E4%B9%99%E7%AB%99.py'));
    // file:// URI 里中文名是百分号编码的，按路径段解码后比对。
    expect(
      Uri.parse(site.raw['configUrl'] as String).pathSegments.last,
      smartLoadConfigName,
    );
    expect(site.raw['searchable'], 1);
    expect(site.raw['filterable'], 1);
  });

  test('generated config uses relative api and round-trips', () async {
    final root = await packageRoot();
    final sites = scanSmartLoadDirectory(root);
    expect(await writeSmartLoadConfig(root, sites), isTrue);
    final config =
        jsonDecode(
              await File('${root.path}/$smartLoadConfigName').readAsString(),
            )
            as Map<String, dynamic>;
    final rows = config['sites'] as List;
    expect(rows, hasLength(4));
    expect((rows.first as Map)['api'], './py/乙站.py');
    expect((rows.last as Map)['api'], './js/丙站.js');
  });

  test('same stem in different dirs gets distinct key and name', () async {
    final root = await Directory.systemTemp.createTemp('smart-load-dup');
    addTearDown(() => root.delete(recursive: true));
    for (final dir in ['py', 'other']) {
      final file = File('${root.path}/$dir/同名.py');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        'class Spider:\n    def homeContent(self, filter): return {}\n',
      );
    }
    final sites = scanSmartLoadDirectory(root);
    expect(sites.map((site) => site.key).toSet(), hasLength(2));
    expect(sites.map((site) => site.name).toSet(), hasLength(2));
  });

  test(
    'local package zip extracts and scans, module zip is not smart',
    () async {
      final destination = await Directory.systemTemp.createTemp(
        'smart-load-zip',
      );
      addTearDown(() => destination.delete(recursive: true));
      final bytes = buildStoreZip({
        '本地包/py/甲站.py': Uint8List.fromList(
          utf8.encode(
            'class Spider:\n    def homeContent(self, filter): return {}\n',
          ),
        ),
        '本地包/py/crypto_core.py': Uint8List.fromList(
          utf8.encode('def decrypt(data): return data\n'),
        ),
        '本地包/js/丙站.js': Uint8List.fromList(
          utf8.encode('export default class Spider { homeContent() {} }'),
        ),
      });
      final sites = await extractSmartLoadZip(
        readZipFiles(bytes)!,
        destination,
      );
      expect(sites.map((site) => site.name), ['甲站', '丙站']);
      // 依赖文件一并解出，loadModule 同目录可达。
      expect(
        File('${destination.path}/本地包/py/crypto_core.py').existsSync(),
        isTrue,
      );

      final moduleBytes = buildStoreZip({
        'manifest.json': Uint8List.fromList(utf8.encode('{"id":"x"}')),
        'main.js': Uint8List.fromList(
          utf8.encode('export default class Spider { homeContent() {} }'),
        ),
      });
      expect(
        await extractSmartLoadZip(readZipFiles(moduleBytes)!, destination),
        isEmpty,
      );
    },
  );

  test(
    'zip re-extract atomically replaces, failure keeps old package',
    () async {
      final parent = await Directory.systemTemp.createTemp('smart-load-atomic');
      addTearDown(() => parent.delete(recursive: true));
      final destination = Directory('${parent.path}/pkg');
      Map<String, Uint8List> pkg(Map<String, String> entries) => {
        for (final entry in entries.entries)
          entry.key: Uint8List.fromList(utf8.encode(entry.value)),
      };
      const spider =
          'class Spider:\n    def homeContent(self, filter): return {}\n';
      var sites = await extractSmartLoadZip(
        pkg({'py/旧站.py': spider, 'py/保留.py': spider}),
        destination,
      );
      expect(sites.map((site) => site.name), ['保留', '旧站']);

      // 新版删掉旧站：原子替换后不再残留。
      sites = await extractSmartLoadZip(
        pkg({'py/保留.py': spider, 'py/新站.py': spider}),
        destination,
      );
      expect(sites.map((site) => site.name), ['保留', '新站']);
      expect(File('${destination.path}/py/旧站.py').existsSync(), isFalse);

      // 解包中途失败（条目与目录冲突）：旧包原样保留，不留半包。
      await expectLater(
        extractSmartLoadZip(
          pkg({'py/甲.py': spider, 'py/甲.py/冲突.txt': 'x'}),
          destination,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(scanSmartLoadDirectory(destination).map((site) => site.name), [
        '保留',
        '新站',
      ]);
      expect(Directory('${destination.path}.smart-tmp').existsSync(), isFalse);
      expect(Directory('${destination.path}.smart-old').existsSync(), isFalse);
    },
  );

  test(
    'zip backslash entries extract to py/js dirs, traversal dropped',
    () async {
      final destination = await Directory.systemTemp.createTemp(
        'smart-load-backslash',
      );
      addTearDown(() => destination.delete(recursive: true));
      const spider =
          'class Spider:\n    def homeContent(self, filter): return {}\n';
      final sites = await extractSmartLoadZip({
        r'py\甲站.py': Uint8List.fromList(utf8.encode(spider)),
        r'js\乙站.js': Uint8List.fromList(
          utf8.encode('export default class Spider { homeContent() {} }'),
        ),
        '../外面smartload.py': Uint8List.fromList(utf8.encode(spider)),
        r'C:\外面smartload.py': Uint8List.fromList(utf8.encode(spider)),
      }, destination);
      expect(sites.map((site) => site.relativePath), ['py/甲站.py', 'js/乙站.js']);
      expect(File('${destination.path}/py/甲站.py').existsSync(), isTrue);
      expect(
        File('${destination.parent.path}/外面smartload.py').existsSync(),
        isFalse,
      );
    },
  );

  test('missing directory scans empty', () {
    expect(
      scanSmartLoadDirectory(Directory('/nonexistent-smart-load')),
      isEmpty,
    );
    expect(
      scanSmartLoadDirectoryDetailed(
        Directory('/nonexistent-smart-load'),
      ).scanError,
      isTrue,
    );
  });

  test('scan depth is capped and truncation marks scanError', () async {
    final root = await Directory.systemTemp.createTemp('smart-load-depth');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        'class Spider:\n    def homeContent(self, filter): return {}\n',
      );
    }

    write('py/浅站.py');
    write('py/${List.filled(smartLoadMaxDepth + 2, '深').join('/')}/深站.py');
    final scan = scanSmartLoadDirectoryDetailed(root);
    expect(scan.sites.map((site) => site.name), ['浅站']);
    expect(scan.scanError, isTrue);
  });

  test('key/id collisions are renamed, never silently dropped', () async {
    final root = await Directory.systemTemp.createTemp('smart-load-collide');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        'class Spider:\\n    def homeContent(self, filter): return {}\\n',
      );
    }

    // py/a-b.py 与 py/a/b.py 派生 key 同为 smart-py-a-b；
    // py/A.py 与 py/a.py key 不同但 id 大小写归一后相同；
    // py/a.b.py 与 py/a-b.py id 标点归一后相同。
    write('py/a-b.py');
    write('py/a/b.py');
    write('py/A.py');
    write('py/a.py');
    write('py/a.b.py');
    if (!File('${root.path}/py/A.py').existsSync() ||
        File('${root.path}/py/A.py').path ==
            File('${root.path}/py/a.py').path) {
      markTestSkipped('case-insensitive filesystem');
      return;
    }
    final sites = scanSmartLoadDirectory(root);
    expect(sites, hasLength(5));
    expect(sites.map((site) => site.key).toSet(), hasLength(5));
    expect(
      sites.map((site) => androidSpiderSiteId(site.key)).toSet(),
      hasLength(5),
    );
    // 首个（相对路径定序）保留原 key，已装站 id 不变。
    final byPath = {for (final site in sites) site.relativePath: site};
    expect(byPath['py/a-b.py']!.key, 'smart-py-a-b');
    expect(byPath['py/a/b.py']!.key, startsWith('smart-py-a-b-'));
    // 重扫结果稳定，key 不漂移。
    expect(
      scanSmartLoadDirectory(root).map((site) => site.key),
      sites.map((site) => site.key),
    );
  });

  test('hidden and shadow files/dirs are not scanned', () async {
    final root = await Directory.systemTemp.createTemp('smart-load-hidden');
    addTearDown(() => root.delete(recursive: true));
    void write(String relative) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        'class Spider:\\n    def homeContent(self, filter): return {}\\n',
      );
    }

    write('py/正站.py');
    write('py/.隐藏.py');
    write('py/._正站.py');
    write('py/.hidden/藏站.py');
    write('__MACOSX/py/影子.py');
    write('__MACOSX/._正站.py');
    write(r'$RECYCLE.BIN/删站.py');
    final sites = scanSmartLoadDirectory(root);
    expect(sites.map((site) => site.relativePath), ['py/正站.py']);
  });
}
