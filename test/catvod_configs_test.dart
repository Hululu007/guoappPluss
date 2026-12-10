import 'package:duanju_app/catvod_configs.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

SourceModule site(
  String id, {
  String runtime = 'catvod-js',
  String configUrl = '',
}) => SourceModule(id: id, name: id, runtime: runtime, configUrl: configUrl);

void main() {
  test('换接口旧站消失：不在新接口的爬虫站点全移除，非爬虫保留', () {
    final installed = [
      site('catvod-keep', configUrl: 'http://one.example.com/tv'),
      site(
        'catvod-gone',
        runtime: 'catvod-python',
        configUrl: 'http://one.example.com/tv',
      ),
      // 旧接口（不同地址）与粘贴 JSON 的站同样消失，不保留。
      site('catvod-other', configUrl: 'http://two.example.com/tv'),
      site('catvod-paste'),
      site('hongguo', runtime: 'js'),
      site('local-x', runtime: ''),
    ];
    final replaced = replacedCatvodSites(
      installed: installed,
      currentSiteIds: {'catvod-keep', 'catvod-new'},
    );
    expect(replaced.map((m) => m.id), [
      'catvod-gone',
      'catvod-other',
      'catvod-paste',
    ]);
  });

  test('新接口为空（坏配置）不删任何站', () {
    expect(
      replacedCatvodSites(
        installed: [site('catvod-a')],
        currentSiteIds: const {},
      ),
      isEmpty,
    );
  });
}
