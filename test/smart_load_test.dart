import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

    write('py/甲站.py', 'from base.spider import Spider\nclass Spider(Spider):\n'
        '    def homeContent(self, filter): return {}\n');
    write('py/乙站.py', 'class Spider:\n'
        '    def homeContent(self, filter): return {}\n');
    write('py/crypto_core.py', 'def decrypt(data): return data\n');
    write('py/__init__.py', '');
    write('js/丙站.js', 'export default class Spider {\n'
        '  async homeContent() { return {}; }\n}\n');
    write('js/lib/tool.js', 'export function homeContent() {}\n');
    write('html/页面.html', '<html></html>');
    write('ui/skin.py', 'class Spider:\n    def homeContent(self, f): pass\n');
    write('base/spider.py', 'class Spider:\n'
        '    def homeContent(self, filter): return {}\n');
    write('智能加载.py', 'class Spider:\n'
        '    def homeContent(self, filter): return {}\n');
    // CatVod index.js 形态已删除：同名文件不生成站点。
    write('js/index.js', 'export default class Spider {\n'
        '  async homeContent() { return {}; }\n}\n');
    return root;
  }

  test('scan generates py/js sites, skips deps and non-spider dirs', () async {
    final root = await packageRoot();
    final sites = scanSmartLoadDirectory(root);
    expect(sites.map((site) => site.name), ['乙站', '甲站', '丙站']);
    expect(sites.map((site) => site.key), [
      'smart-py-乙站',
      'smart-py-甲站',
      'smart-js-丙站',
    ]);
    expect(sites.where((site) => site.isPython), hasLength(2));

    final site = sites.first.toCatvodSite(root.path);
    expect(site.type, 3);
    expect(site.api, startsWith('file://'));
    expect(site.api, contains('%E4%B9%99%E7%AB%99.py'));
    expect(site.raw['configUrl'], contains(smartLoadConfigName));
    expect(site.raw['searchable'], 1);
    expect(site.raw['filterable'], 1);
  });

  test('generated config uses relative api and round-trips', () async {
    final root = await packageRoot();
    final sites = scanSmartLoadDirectory(root);
    expect(await writeSmartLoadConfig(root, sites), isTrue);
    final config = jsonDecode(
      await File('${root.path}/$smartLoadConfigName').readAsString(),
    ) as Map<String, dynamic>;
    final rows = config['sites'] as List;
    expect(rows, hasLength(3));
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

  test('local package zip extracts and scans, module zip is not smart',
      () async {
    final destination =
        await Directory.systemTemp.createTemp('smart-load-zip');
    addTearDown(() => destination.delete(recursive: true));
    final bytes = buildStoreZip({
      '本地包/py/甲站.py': Uint8List.fromList(utf8.encode(
        'class Spider:\n    def homeContent(self, filter): return {}\n',
      )),
      '本地包/py/crypto_core.py':
          Uint8List.fromList(utf8.encode('def decrypt(data): return data\n')),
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
  });

  test('missing directory scans empty', () {
    expect(
      scanSmartLoadDirectory(Directory('/nonexistent-smart-load')),
      isEmpty,
    );
  });
}
