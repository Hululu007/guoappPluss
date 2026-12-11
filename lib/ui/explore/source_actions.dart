import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../search/search_page.dart';
import '../mine/vod_config_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  // 统一站源列表：弹窗与影视配置同一份站点。打开前先刷模块
  // 列表，把接口站点（Python/JS/type4）发布进站源表，弹窗里
  // 不再只有红果等模块站源；刷新失败就用现有列表，不挡切换。
  var typeLabels = const <String, String>{};
  var groups = const <String, String>{};
  if (store.profile.admin && !store.locked) {
    try {
      final modules = await AppScope.of(anchor).repository.modules();
      typeLabels = {
        for (final module in modules)
          if (module.installed) module.id: sourceModuleTypeLabel(module),
      };
      // 首页选站源按文件夹标签分：模块 / Python / JS，
      // 与 Candy 目录 modules、py、js 三文件夹对应。
      groups = {
        for (final module in modules)
          if (module.installed)
            module.id: switch (module.runtime) {
              'catvod-python' => 'Python',
              'catvod-js' => 'JS',
              _ => tr('模块'),
            },
      };
    } catch (_) {}
    if (!anchor.mounted) return;
  }
  final value = await showChoicePanel<String>(
    context: anchor,
    title: tr('全部站源'),
    options: [
      for (final source in store.sources)
        ChoiceOption(
          source.id,
          source.name,
          translate: typeLabels.isEmpty
              ? null
              : typeLabels[source.id] ?? tr('模块站源'),
          group: groups[source.id] ?? tr('模块'),
        ),
    ],
    selected: store.source,
    grid: ChoiceGrid.sources,
    action: store.profile.admin
        ? (
            label: tr('管理站源'),
            icon: Icons.tune_rounded,
            onPressed: () =>
                openPage<void>(anchor, (_) => VodConfigPage(store: store)),
          )
        : null,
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
