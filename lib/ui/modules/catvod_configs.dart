import 'package:flutter/material.dart';

import '../../android_spiders.dart';
import '../../app_language.dart';
import '../../catvod_configs.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

/// 已导入配置管理（参考 FongMi）：按配置地址分组已装爬虫站点，
/// 可查看站点、刷新该配置、重命名、删除该配置的全部站点。
/// 返回操作结果文案；选「重新导入」时返回 `reimport:<地址>`。
Future<String?> showCatvodConfigsDialog(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
) {
  return showDialog<String>(
    context: context,
    builder: (_) => _CatvodConfigsDialog(repository: repository, store: store),
  );
}

class _CatvodConfigsDialog extends StatefulWidget {
  const _CatvodConfigsDialog({required this.repository, required this.store});

  final AppRepository repository;
  final LocalStore store;

  @override
  State<_CatvodConfigsDialog> createState() => _CatvodConfigsDialogState();
}

class _CatvodConfigsDialogState extends State<_CatvodConfigsDialog> {
  List<CatvodConfigGroup>? _groups;
  final _expanded = <String>{};
  var _busyAddress = '';
  var _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final modules = await widget.repository.modules();
      if (!mounted) return;
      setState(() {
        _groups = groupCatvodConfigs(
          modules: modules,
          history: widget.store.catvodImportHistory,
          names: widget.store.catvodConfigNames,
        );
        _error = '';
      });
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _rename(CatvodConfigGroup group) async {
    final controller = TextEditingController(text: group.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('重命名配置')),
        content: FormTextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: group.displayName),
          onSubmitted: (value) => Navigator.pop(dialog, value),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, controller.text),
              child: Text(tr('保存')),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null) return;
    await widget.store.setCatvodConfigName(group.address, name);
    await _load();
  }

  /// 刷新该配置的站点：JS/type4 逐站刷；安卓 Java/Python 站
  /// catvodRefresh 指定一站会全量刷安卓站，只调一次再按组过滤。
  Future<void> _refresh(CatvodConfigGroup group) async {
    if (_busyAddress.isNotEmpty || group.sites.isEmpty) return;
    setState(() => _busyAddress = group.address);
    var updated = 0;
    var failed = 0;
    try {
      final ids = {for (final site in group.sites) site.id};
      final android = [
        for (final site in group.sites)
          if (site.isAndroidSpider) site,
      ];
      final others = [
        for (final site in group.sites)
          if (!site.isAndroidSpider) site,
      ];
      final items = <Map<String, dynamic>>[];
      for (final site in others) {
        items.addAll(
          await widget.repository.catvodRefresh(id: site.id, force: true),
        );
      }
      if (android.isNotEmpty) {
        items.addAll(
          await widget.repository.catvodRefresh(
            id: android.first.id,
            force: true,
          ),
        );
      }
      for (final item in items) {
        if (!ids.contains('${item['id'] ?? ''}')) continue;
        if (item['updated'] == true) updated++;
        if ('${item['error'] ?? ''}'.isNotEmpty) failed++;
      }
      // 增删同步：拉一次新配置，新配置已没有的旧站移除；
      // 配置拉不到/为空不删，防坏配置清空；只动本配置的站。
      var removedStale = 0;
      if (group.address.isNotEmpty) {
        try {
          final current = await widget.repository.catvodSites(
            url: group.address,
          );
          final stale = staleCatvodSites(
            installed: group.sites,
            configUrl: group.address,
            currentSiteIds: {
              for (final site in current) androidSpiderSiteId(site.key),
            },
          );
          for (final site in stale) {
            try {
              await widget.repository.uninstallModule(site.id);
              removedStale++;
            } catch (_) {
              failed++;
            }
          }
        } catch (_) {
          // 配置拉取失败保留现有站点，下次刷新再同步。
        }
      }
      _show(
        [
          updated > 0
              ? tr('已更新 {0} 个爬虫站源', [updated])
              : failed > 0
              ? tr('{0} 个爬虫检查失败，保留现有版本', [failed])
              : tr('爬虫站源已是最新'),
          if (removedStale > 0) tr('已移除该配置消失的 {0} 个旧站', [removedStale]),
        ].join(tr('，')),
      );
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) setState(() => _busyAddress = '');
      await _load();
    }
  }

  Future<void> _delete(CatvodConfigGroup group) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('删除这个配置？')),
        content: Text(
          group.sites.isEmpty
              ? tr('只删除这条配置记录，不影响已装站点。')
              : tr('会卸载该配置的 {0} 个站点，追剧、观看记录和已下载视频保留。', [group.sites.length]),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || _busyAddress.isNotEmpty) return;
    setState(() => _busyAddress = group.address);
    var removed = 0;
    final failures = <String>[];
    for (final site in group.sites) {
      try {
        await widget.repository.uninstallModule(site.id);
        removed++;
      } catch (failure) {
        failures.add('${site.name}：$failure');
      }
    }
    if (group.address.isNotEmpty) {
      await widget.store.removeCatvodImportHistory(group.address);
      await widget.store.setCatvodConfigName(group.address, '');
    }
    if (mounted) setState(() => _busyAddress = '');
    _show(
      [
        if (removed > 0) tr('已卸载 {0} 个站点', [removed]),
        if (failures.isNotEmpty)
          tr('{0} 个失败：{1}', [failures.length, failures.take(3).join(tr('；'))]),
        if (removed == 0 && failures.isEmpty) tr('配置记录已删除'),
      ].join(tr('，')),
    );
    await _load();
  }

  Widget _groupCard(CatvodConfigGroup group) {
    final theme = Theme.of(context);
    final busy = _busyAddress == group.address;
    final expanded = _expanded.contains(group.address);
    final title = group.address.isEmpty ? tr('粘贴导入（无地址）') : group.displayName;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (group.address.isNotEmpty)
              SelectableText(
                group.address,
                style: theme.textTheme.bodySmall,
                maxLines: 2,
              ),
            Text(
              tr('已装 {0} 个站点', [group.sites.length]),
              style: theme.textTheme.bodySmall,
            ),
            if (expanded && group.sites.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final site in group.sites)
                      Chip(
                        label: Text(site.name),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),
            Wrap(
              spacing: 4,
              children: [
                if (group.sites.isNotEmpty)
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      onPressed: () => setState(() {
                        expanded
                            ? _expanded.remove(group.address)
                            : _expanded.add(group.address);
                      }),
                      child: Text(expanded ? tr('收起站点') : tr('查看站点')),
                    ),
                  ),
                if (group.sites.isNotEmpty)
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      onPressed: busy ? null : () => _refresh(group),
                      child: Text(tr('刷新')),
                    ),
                  ),
                if (group.address.isNotEmpty) ...[
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      onPressed: busy ? null : () => _rename(group),
                      child: Text(tr('重命名')),
                    ),
                  ),
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      onPressed: busy
                          ? null
                          : () => Navigator.pop(
                              context,
                              'reimport:${group.address}',
                            ),
                      child: Text(tr('重新导入')),
                    ),
                  ),
                ],
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: busy ? null : () => _delete(group),
                    child: Text(tr('删除')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups;
    return AlertDialog(
      title: Text(tr('已导入配置')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_error.isNotEmpty)
                Text(
                  _error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              else if (groups == null)
                const Center(child: CircularProgressIndicator())
              else if (groups.isEmpty)
                Text(tr('还没有导入过爬虫配置。导入后这里可按配置查看、刷新、重命名或删除其站点。'))
              else
                for (final group in groups) _groupCard(group),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
      ],
    );
  }
}
