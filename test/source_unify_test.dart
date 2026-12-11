import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('接口站点统一进站源列表', () {
    test('已装 Python/JS 接口站发布为站源', () {
      final py = catvodModuleSourceSite(
        const SourceModule(
          id: 'catvod-demo',
          name: '演示',
          runtime: 'catvod-python',
          installed: true,
          capabilities: ['search'],
        ),
      );
      expect(py, isNotNull);
      expect(py!.id, 'catvod-demo');
      expect(py.available, isTrue);
      expect(py.pagedSearch, isTrue);
      expect(py.group, 'catvod');

      final js = catvodModuleSourceSite(
        const SourceModule(
          id: 'catvod-js-demo',
          name: 'JS演示',
          runtime: 'catvod-js',
          installed: true,
        ),
      );
      expect(js, isNotNull);
      expect(js!.available, isTrue);
    });

    test('未装或非接口模块不发布', () {
      expect(
        catvodModuleSourceSite(
          const SourceModule(
            id: 'catvod-demo',
            name: '演示',
            runtime: 'catvod-python',
          ),
        ),
        isNull,
      );
      expect(
        catvodModuleSourceSite(
          const SourceModule(id: 'hongguo', name: '红果', installed: true),
        ),
        isNull,
      );
    });

    test('发布后进 SourceSite.values 且可切换判定', () {
      final site = catvodModuleSourceSite(
        const SourceModule(
          id: 'catvod-demo',
          name: '演示',
          runtime: 'catvod-js',
          installed: true,
        ),
      )!;
      SourceSite.install([const SourceSite('hongguo', '红果', ''), site]);
      expect(
        SourceSite.values.map((s) => s.id),
        containsAll(['hongguo', 'catvod-demo']),
      );
      expect(SourceSite.isAvailable('catvod-demo'), isTrue);
    });

    test('类型标注与影视配置同口径', () {
      expect(
        sourceModuleTypeLabel(
          const SourceModule(
            id: 'a',
            name: 'a',
            runtime: 'catvod-python',
            installed: true,
          ),
        ),
        'Python 爬虫',
      );
      expect(
        sourceModuleTypeLabel(
          const SourceModule(
            id: 'b',
            name: 'b',
            runtime: 'catvod-js',
            installed: true,
          ),
        ),
        'JS 爬虫 / 接口站',
      );
      expect(
        sourceModuleTypeLabel(
          const SourceModule(id: 'hongguo', name: '红果', bundled: true),
        ),
        '内置站源',
      );
    });
    test('文件夹标签固定三签与分组口径', () {
      expect(sourceFolderGroups, ['模块', 'Python', 'JS']);
      expect(
        sourceFolderGroup(
          const SourceModule(
            id: 'a',
            name: 'a',
            runtime: 'catvod-python',
            installed: true,
          ),
        ),
        'Python',
      );
      expect(
        sourceFolderGroup(
          const SourceModule(
            id: 'b',
            name: 'b',
            runtime: 'catvod-js',
            installed: true,
          ),
        ),
        'JS',
      );
      expect(
        sourceFolderGroup(
          const SourceModule(id: 'hongguo', name: '红果', installed: true),
        ),
        '模块',
      );
    });

    test('本地 py 未进站源表时从模块列表补漏，禁用不补', () {
      const modules = [
        SourceModule(id: 'hongguo', name: '红果', installed: true),
        SourceModule(
          id: 'catvod-local-py',
          name: '今日头条',
          runtime: 'catvod-python',
          installed: true,
        ),
        SourceModule(
          id: 'catvod-off',
          name: '已禁用',
          runtime: 'catvod-python',
          installed: true,
        ),
        SourceModule(
          id: 'catvod-not-installed',
          name: '未装',
          runtime: 'catvod-js',
        ),
      ];
      final missing = missingCatvodSources(
        modules,
        existingIds: {'hongguo'},
        enabled: (id) => id != 'catvod-off',
      );
      expect(missing.map((site) => site.id), ['catvod-local-py']);
      expect(missing.single.available, isTrue);
    });
  });
}
