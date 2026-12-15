import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../follow_state.dart';
import '../../local_store.dart';
import '../v3/v3_tokens.dart';

/// 详情页「更新·标为已读」入口的真实状态：当前剧与其系列季里
/// 所有已追且有未读更新的 id（与追剧页批量标读同一口径），
/// 以及聚合后的更新文案。无更新时 [ids] 为空，入口不显示。
class UpdateReadInfo {
  const UpdateReadInfo(this.ids, this.badge);

  final List<String> ids;
  final String? badge;

  bool get hasUpdates => ids.isNotEmpty;

  String get label => badge == null
      ? tr('更新 · 标为已读')
      : tr('{0} · 标为已读', [badge]);
}

UpdateReadInfo updateReadInfo(
  LocalStore store, {
  required String dramaId,
  Iterable<String> seasonIds = const [],
}) {
  final ids = <String>[];
  var newEpisodes = 0;
  final unreadSeasons = <SeriesSeasonNotice>[];
  final seenSeasons = <String>{};
  for (final id in {dramaId, ...seasonIds}) {
    final state = store.following(id);
    if (state == null || !state.hasUpdates) continue;
    ids.add(id);
    newEpisodes += state.newEpisodes;
    for (final notice in state.unreadSeasons) {
      if (seenSeasons.add(notice.id)) unreadSeasons.add(notice);
    }
  }
  unreadSeasons.sort((a, b) => a.season.compareTo(b.season));
  return UpdateReadInfo(
    ids,
    formatUpdateBadge(
      newEpisodes: newEpisodes,
      unreadSeasons: unreadSeasons,
    ),
  );
}

/// 手机/宽屏详情页的已读 chip：有更新未读才露出，点击批量标为
/// 已读；store 通知后父级重建，chip 随状态消失。无更新不占位。
class UpdateReadChip extends StatefulWidget {
  const UpdateReadChip({
    super.key,
    required this.store,
    required this.dramaId,
    this.seasonIds = const [],
    this.dark = false,
  });

  final LocalStore store;
  final String dramaId;
  final List<String> seasonIds;

  /// V3 深色详情表面传 true；经典浅色跟随主题。
  final bool dark;

  @override
  State<UpdateReadChip> createState() => _UpdateReadChipState();
}

class _UpdateReadChipState extends State<UpdateReadChip> {
  bool _busy = false;

  Future<void> _markRead(UpdateReadInfo info) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.store.markUpdatesReadBatch(info.ids);
    } catch (_) {
      // 标读失败保持 chip 露出，用户可再点；不假装已读。
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = updateReadInfo(
      widget.store,
      dramaId: widget.dramaId,
      seasonIds: widget.seasonIds,
    );
    if (!info.hasUpdates) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final dark = widget.dark || theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      label: info.label,
      excludeSemantics: true,
      child: Material(
          key: const ValueKey('update-read-chip'),
          color: dark ? V3.glassCard : colors.secondaryContainer,
          shape: StadiumBorder(
            side: BorderSide(
              color: dark ? V3.glassCardBorder : Colors.transparent,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _busy ? null : () => unawaited(_markRead(info)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: V3.metricExpect,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Text(
                    info.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: dark
                          ? V3.textPrimary
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Icon(
                    Icons.done_all_rounded,
                    size: 15,
                    color: dark ? V3.textSecondary : colors.onSecondaryContainer,
                  ),
                ],
              ),
            ),
          ),
      ),
    );
  }
}
