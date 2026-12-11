import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../mine/vod_config_page.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  // 统一站源列表：弹窗与影视配置同一份站点。打开前先刷模块
  // 列表，把接口站点（本地 py/js、远程 Python/JS/type4）发布
  // 进站源表，弹窗里不再只有红果等模块站源；刷新失败记日记
  // 并用现有列表，不挡切换（此前静默吞错，失败时文件夹标签
  // 与本地站源一起消失，无从排查）。
  var modules = const <SourceModule>[];
  if (store.profile.admin && !store.locked) {
    try {
      modules = await AppScope.of(anchor).repository.modules();
    } catch (failure) {
      DiaryService.add('[Source] 全部站源刷新模块列表失败：$failure');
    }
    if (!anchor.mounted) return;
  }
  final byId = {for (final module in modules) module.id: module};
  // 站源表补漏：已装接口站若还没进表（表过期/发布漏掉），
  // 从模块列表补进同一份列表并发布回站源表，保证能切换；
  // 已禁用的不进弹窗，与影视配置开关同口径。
  final missing = missingCatvodSources(
    modules,
    existingIds: {for (final site in SourceSite.allValues) site.id},
    enabled: (id) => store.profile.allows(id) && store.sourceEnabled(id),
  );
  if (missing.isNotEmpty) {
    SourceSite.install([...SourceSite.allValues, ...missing]);
    store.sourcesChanged();
  }
  final sources = store.sources;
  final value = await showChoicePanel<String>(
    context: anchor,
    title: tr('全部站源'),
    options: [
      for (final source in sources)
        ChoiceOption(
          source.id,
          source.name,
          translate: byId[source.id] == null
              ? (modules.isEmpty ? null : tr('模块站源'))
              : sourceModuleTypeLabel(byId[source.id]!),
          group: byId[source.id] == null
              ? tr('模块')
              : sourceFolderGroup(byId[source.id]!),
        ),
    ],
    selected: store.source,
    grid: ChoiceGrid.sources,
    // 文件夹标签常显：全部 / 模块 / Python / JS，与 Candy
    // 三文件夹对应，某一夹为空也显示，不整排消失。
    fixedGroups: store.profile.admin ? sourceFolderGroups : const [],
    // 恢复模块管理入口：左上角站源弹窗原来进模块管理；
    // 影视配置（接口/本地 py/js 管理）并列保留，两处不重复。
    actions: store.profile.admin
        ? [
            (
              label: tr('模块管理'),
              icon: Icons.extension_rounded,
              onPressed: () =>
                  openPage<void>(anchor, (_) => ModulesPage(store: store)),
            ),
            (
              label: tr('影视配置'),
              icon: Icons.tune_rounded,
              onPressed: () =>
                  openPage<void>(anchor, (_) => VodConfigPage(store: store)),
            ),
          ]
        : const [],
  );
  if (value == null || value == store.source) return;
  try {
    await store.setSource(value);
  } catch (_) {
    if (!anchor.mounted) return;
    ScaffoldMessenger.maybeOf(
      anchor,
    )?.showSnackBar(SnackBar(content: Text(tr('未能切换站源，请重试'))));
  }
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query),
);
