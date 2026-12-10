import 'package:duanju_app/catvod_configs.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

SourceModule site(
  String id,
  String configUrl, {
  String runtime = 'catvod-js',
}) => SourceModule(id: id, name: id, runtime: runtime, configUrl: configUrl);

void main() {
  test('按配置地址分组，历史空组保留，粘贴组排最后', () {
    final groups = groupCatvodConfigs(
      modules: [
        site('a', 'http://one.example.com/tv'),
        site('b', 'http://one.example.com/tv', runtime: 'catvod-java'),
        site('c', ''),
        site('hongguo', '', runtime: 'js'),
      ],
      history: ['http://two.example.com/tv', 'http://one.example.com/tv'],
      names: {'http://one.example.com/tv': '摸鱼'},
    );
    expect(groups.length, 3);
    expect(groups.first.address, 'http://one.example.com/tv');
    expect(groups.first.sites.length, 2);
    expect(groups.first.displayName, '摸鱼');
    expect(groups[1].address, 'http://two.example.com/tv');
    expect(groups[1].sites, isEmpty);
    expect(groups[1].displayName, 'two.example.com');
    expect(groups.last.address, '');
  });

  test('同配置增删同步：消失的旧站移除，不同配置并存不误删', () {
    final installed = [
      site('catvod-keep', 'http://one.example.com/tv'),
      site('catvod-gone', 'http://one.example.com/tv', runtime: 'catvod-java'),
      site('catvod-other', 'http://two.example.com/tv'),
      site('catvod-paste', ''),
      site('hongguo', 'http://one.example.com/tv', runtime: 'js'),
    ];
    final stale = staleCatvodSites(
      installed: installed,
      configUrl: 'http://one.example.com/tv',
      currentSiteIds: {'catvod-keep', 'catvod-new'},
    );
    expect(stale.map((m) => m.id), ['catvod-gone']);
    // 粘贴导入无地址身份、新配置为空（坏配置）都不删。
    expect(
      staleCatvodSites(
        installed: installed,
        configUrl: '',
        currentSiteIds: {'catvod-keep'},
      ),
      isEmpty,
    );
    expect(
      staleCatvodSites(
        installed: installed,
        configUrl: 'http://one.example.com/tv',
        currentSiteIds: const {},
      ),
      isEmpty,
    );
  });
}
