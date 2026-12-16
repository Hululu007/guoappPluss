import 'dart:async';

import '../../android_spiders.dart';
import '../../app_language.dart';
import '../../catvod_configs.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../modules/module_install.dart';

/// 扫码推送等无界面入口共用的影视接口载入：与影视配置页
/// 手输载入同口径（装新接口站点、旧接口站点消失、地址与
/// 历史落盘），订阅条目自动装非限制级（与选择框默认勾选
/// 一致），全失败保留当前接口不清空。返回可直接显示的结果。
Future<String> loadVodConfigUrl(
  AppRepository repository,
  LocalStore store,
  String url,
) async {
  final input = url.trim();
  final sites = await repository.catvodSites(url: input, text: '');
  if (sites.isEmpty) {
    throw AppFailure(tr('这个接口没有站点，已保留当前接口'));
  }
  final seenIds = <String>{};
  final selected = [
    for (final site in sites)
      if (site.supported &&
          !(site.subscription && site.adult) &&
          seenIds.add(androidSpiderSiteId(site.key)))
        site,
  ];
  if (selected.isEmpty) {
    throw AppFailure(tr('这个接口没有本机可运行的站点，已保留当前接口'));
  }
  final installedBefore = await repository.modules();
  var succeeded = 0;
  final failures = <String>[];
  var next = 0;
  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= selected.length) return;
      final site = selected[index];
      try {
        final module = await repository
            .prepareCatvod(site)
            .timeout(const Duration(seconds: 90));
        await applyModuleInstall(repository, store, module);
        succeeded++;
      } on TimeoutException {
        failures.add('${site.name}：${tr('安装超时，已跳过')}');
      } catch (failure) {
        failures.add('${site.name}：$failure');
      }
    }
  }

  await Future.wait([
    for (var i = 0; i < 6 && i < selected.length; i++) worker(),
  ]);
  if (succeeded == 0) {
    throw AppFailure(
      tr('接口载入失败，已保留当前接口：{0}', [failures.take(3).join(tr('；'))]),
    );
  }
  var removed = 0;
  final keepIds = {for (final site in selected) androidSpiderSiteId(site.key)};
  for (final stale in replacedCatvodSites(
    installed: installedBefore,
    currentSiteIds: keepIds,
  )) {
    try {
      await repository.uninstallModule(stale.id);
      removed++;
    } catch (_) {}
  }
  await store.setVodConfigAddress(input);
  await store.setConfigLoaded(true);
  try {
    await store.setSourceOrder([
      for (final site in selected) androidSpiderSiteId(site.key),
    ]);
  } catch (_) {}
  await store.addCatvodImportHistory(input);
  return [
    tr('已载入 {0} 个站点', [succeeded]),
    if (removed > 0) tr('旧接口 {0} 个站点已消失', [removed]),
    if (failures.isNotEmpty)
      tr('{0} 个失败：{1}', [failures.length, failures.take(5).join(tr('；'))]),
  ].join(tr('，'));
}
