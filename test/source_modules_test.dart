import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => applyLanguage('zh'));
  tearDown(() => applyLanguage('zh'));

  test('module index offers only newer versions', () {
    expect(isNewerModuleVersion('1.0.1', '1.0.0'), isTrue);
    expect(isNewerModuleVersion('1.10.0', '1.9.9'), isTrue);
    expect(isNewerModuleVersion('2.0.0', '1.99.99'), isTrue);
    expect(isNewerModuleVersion('1.0.0', '1.0.0'), isFalse);
    expect(isNewerModuleVersion('1.0.0', '1.0.1'), isFalse);
    expect(isNewerModuleVersion('1.0.0', 'dev'), isTrue);
    expect(isNewerModuleVersion('1.0.0', ''), isTrue);
    expect(isNewerModuleVersion('latest', '1.0.0'), isFalse);
  });

  test('parses legacy v1 and v2 dynamic host module payloads', () {
    final legacy = SourceModule.fromJson({
      'id': 'legacy',
      'name': '旧模块',
      'hosts': ['a.example.com'],
    });
    expect(legacy.api, 1);
    expect(legacy.dynamicHosts, isNull);

    final dynamicMod = SourceModule.fromJson({
      'id': 'rotating',
      'name': '轮换站',
      'api': 2,
      'hosts': ['nav.example.com'],
      'capabilities': ['account'],
      'dynamicHosts': {
        'mode': 'discovered',
        'sources': ['nav.example.com'],
        'max': 4,
        'httpsOnly': true,
        'includeSubdomains': true,
        'active': ['a1b2.xyz'],
      },
    });
    expect(dynamicMod.api, 2);
    expect(dynamicMod.dynamicHosts, isNotNull);
    expect(dynamicMod.dynamicHosts!.isDiscovered, isTrue);
    expect(dynamicMod.dynamicHosts!.isScript, isFalse);
    expect(dynamicMod.dynamicHosts!.sources, ['nav.example.com']);
    expect(dynamicMod.dynamicHosts!.max, 4);
    expect(dynamicMod.dynamicHosts!.httpsOnly, isTrue);
    expect(dynamicMod.dynamicHosts!.includeSubdomains, isTrue);
    expect(dynamicMod.dynamicHosts!.active, ['a1b2.xyz']);
  });

  test('formats dynamic host descriptions and warning flags', () {
    const safeDiscovered = SourceModule(
      id: 'd1',
      name: '导航站',
      api: 2,
      dynamicHosts: DynamicHostPolicy(
        mode: 'discovered',
        sources: ['nav.example.com'],
        max: 4,
      ),
    );
    expect(isDynamicHostWarning(safeDiscovered), isFalse);
    expect(
      describeDynamicHostPolicy(safeDiscovered),
      '由 nav.example.com 动态发现的 HTTPS 公网域名（最多 4 个）',
    );

    const accountDiscovered = SourceModule(
      id: 'd2',
      name: '带账号导航站',
      api: 2,
      capabilities: ['account'],
      dynamicHosts: DynamicHostPolicy(
        mode: 'discovered',
        sources: ['nav.example.com'],
        max: 2,
        includeSubdomains: true,
      ),
    );
    expect(isDynamicHostWarning(accountDiscovered), isTrue);
    expect(
      describeDynamicHostPolicy(accountDiscovered),
      contains('账号凭证可能发往动态域名'),
    );

    const scriptMod = SourceModule(
      id: 's1',
      name: '脚本注册站',
      api: 2,
      dynamicHosts: DynamicHostPolicy(mode: 'script', max: 3, httpsOnly: false),
    );
    expect(isDynamicHostWarning(scriptMod), isTrue);
    expect(
      describeDynamicHostPolicy(scriptMod),
      '模块可自行注册任意 HTTP / HTTPS 公网域名（最多 3 个），请仅安装信任来源的模块',
    );

    applyLanguage('en');
    expect(
      describeDynamicHostPolicy(safeDiscovered),
      'Public HTTPS domains discovered from nav.example.com (up to 4)',
    );
    expect(
      describeDynamicHostPolicy(scriptMod),
      'Module can register any public HTTP / HTTPS domain (up to 3). Only install from trusted sources',
    );
  });

  test('parses module/index/site payloads with loose field types', () {
    final module = SourceModule.fromJson({
      'id': 'demo',
      'title': '演示',
      'version': 1.2,
      'api': '2',
      'hosts': 'a.example.com,b.example.com',
      'capabilities': 'search',
      'adult': 1,
      'requires_login': 'yes',
      'installed': 'true',
      'dynamicHosts': {
        'mode': 'SCRIPT',
        'sources': 'nav.example.com',
        'max': '6',
        'https_only': 'false',
        'include_subdomains': 1,
      },
      'configURL': 'https://example.com/config.json',
    });
    expect(module.name, '演示');
    expect(module.version, '1.2');
    expect(module.api, 2);
    expect(module.hosts, ['a.example.com', 'b.example.com']);
    expect(module.capabilities, ['search']);
    expect(module.adult, isTrue);
    expect(module.requiresLogin, isTrue);
    expect(module.installed, isTrue);
    expect(module.dynamicHosts!.isScript, isTrue);
    expect(module.dynamicHosts!.max, 6);
    expect(module.dynamicHosts!.httpsOnly, isFalse);
    expect(module.dynamicHosts!.includeSubdomains, isTrue);
    expect(module.configUrl, 'https://example.com/config.json');

    final entry = ModuleIndexEntry.fromJson({
      'id': 'alpha',
      'version': 2,
      'adult': 'yes',
      'sha256': {'manifest': 'A' * 64, 'main': 'B' * 64},
    });
    expect(entry.version, '2');
    expect(entry.adult, isTrue);
    expect(entry.manifestHash, 'a' * 64);
    expect(entry.codeHash, 'b' * 64);

    final site = CatvodSite.fromJson({
      'key': 123,
      'name': '站',
      'api': 'https://example.com/a.js',
      'type': '3',
      'supported': 1,
    });
    expect(site.key, '123');
    expect(site.type, 3);
    expect(site.supported, isTrue);
  });

  test('compares loose module versions', () {
    expect(isNewerModuleVersion('v1.2.1', '1.2.0'), isTrue);
    expect(isNewerModuleVersion('1.3', '1.2.9'), isTrue);
    expect(isNewerModuleVersion('2', '1.9.9'), isTrue);
    expect(isNewerModuleVersion('1.2', '1.2.0'), isFalse);
    expect(isNewerModuleVersion('1.2.0-beta', '1.2.0'), isFalse);
  });

  test('在线仓库同仓刷新空索引保留旧列表，切仓不保留', () {
    const entry = ModuleIndexEntry(
      id: 'a',
      name: 'A',
      version: '1.0.0',
      description: '',
      repo: '',
    );
    const current = ModuleStore([entry]);
    const empty = ModuleStore([]);
    expect(
      keepModuleIndexOnRefresh(current, 'https://x/index.json',
              'https://x/index.json', empty)
          .entries
          .length,
      1,
    );
    expect(
      keepModuleIndexOnRefresh(current, 'https://x/index.json',
              'https://y/index.json', empty)
          .entries,
      isEmpty,
    );
    expect(
      keepModuleIndexOnRefresh(null, null, 'https://x/index.json', empty)
          .entries,
      isEmpty,
    );
  });
}
