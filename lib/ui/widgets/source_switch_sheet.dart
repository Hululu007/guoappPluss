import 'dart:async';

import 'package:flutter/material.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import 'cover_image.dart';
import 'focus_ring.dart';

/// 聚搜结果行：封面 + 标题 + 站源名/集数，搜索页与换源面板共用。
class AggregateDramaTile extends StatelessWidget {
  const AggregateDramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.autofocus = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sourceName = SourceSite.byId(drama.source).name;
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        autofocus: autofocus,
        leading: SizedBox(
          width: 44,
          height: 60,
          child: DramaCover(drama: drama, radius: 8, details: false),
        ),
        title: Text(drama.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            if (sourceName.isNotEmpty) sourceName,
            if (drama.displayEpisodes > 0)
              tr('共 {0} 集', [drama.displayEpisodes]),
            if (drama.category.isNotEmpty) drama.category,
            if (drama.score.isNotEmpty) '★ ${drama.score}',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall,
        ),
        trailing: const Icon(Icons.play_circle_outline_rounded),
        onTap: onTap,
      ),
    );
  }
}

/// 换源面板：以当前剧名在其他站源聚合搜索同名剧（精确同名），
/// 选中返回该站源的 Drama，调用方负责同集续播。流式到达，
/// 先到的先可选，不等全部站源搜完。
Future<Drama?> showSourceSwitchSheet(
  BuildContext context, {
  required LocalStore store,
  required Drama current,
}) {
  final repository = AppScope.of(context).repository;
  final television = AppScope.of(context).television;
  final search = AggregateSearch(repository, store);
  final stream = search.search(
    current.title,
    excludeSource: current.source,
    exactTitle: current.title,
  );
  Widget body(BuildContext context) => StreamBuilder<AggregateProgress>(
    stream: stream,
    builder: (context, snapshot) {
      final progress = snapshot.data;
      final variants = [
        for (final group in progress?.groups ?? const <AggregateGroup>[])
          ...group.variants,
      ];
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              tr('换源播放'),
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              progress == null || !progress.finished
                  ? tr('正在其他站源搜索「{0}」… {1}/{2}', [
                      current.title,
                      progress?.done ?? 0,
                      progress?.total ?? 0,
                    ])
                  : variants.isEmpty
                  ? tr('其他站源没有找到同名剧')
                  : tr('找到 {0} 个站源，点选后同集续播', [variants.length]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (progress != null && !progress.finished)
            LinearProgressIndicator(
              value: progress.total == 0
                  ? null
                  : progress.done / progress.total,
            ),
          Flexible(
            child: variants.isEmpty
                ? const SizedBox(height: 80)
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: variants.length,
                    itemBuilder: (context, index) => AggregateDramaTile(
                      drama: variants[index],
                      autofocus: television && index == 0,
                      onTap: () => Navigator.of(context).pop(variants[index]),
                    ),
                  ),
          ),
          const SizedBox(height: 12),
        ],
      );
    },
  );
  if (television) {
    return showDialog<Drama>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 720),
          child: body(context),
        ),
      ),
    );
  }
  return showModalBottomSheet<Drama>(
    context: context,
    isScrollControlled: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: SafeArea(child: body(context)),
    ),
  );
}
