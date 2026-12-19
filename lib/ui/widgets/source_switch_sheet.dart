import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import 'cover_image.dart';
import 'focus_ring.dart';
import 'follow_button.dart';

/// 聚搜结果行：封面 + 标题 + 站源名/集数，搜索页与换源面板共用。
/// [onFollow] 非空且 pad/television 时行尾渲染快速追剧胶囊
/// （行右键进钮、OK 切换不进详情、左键回行，靠页面
/// remotePageKey 几何链）；不传时行尾播放图标不变，
/// 手机/PC 即使传了也不渲染。
class AggregateDramaTile extends StatefulWidget {
  const AggregateDramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.autofocus = false,
    this.followed,
    this.onFollow,
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool autofocus;
  final bool? followed;
  final VoidCallback? onFollow;

  @override
  State<AggregateDramaTile> createState() => _AggregateDramaTileState();
}

class _AggregateDramaTileState extends State<AggregateDramaTile> {
  final _rowFocus = FocusNode(debugLabel: 'aggregate-row');
  final _followFocus = FocusNode(debugLabel: 'aggregate-follow');
  bool _followFocused = false;

  @override
  void initState() {
    super.initState();
    _rowFocus.addListener(_changed);
    FocusManager.instance.addListener(_changed);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_changed);
    _rowFocus.dispose();
    _followFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// 行尾钮在整行矩形内，几何遍历会把它当容器内嵌候选
  /// 排除，右键永远落不到——显式段表：行右键进钮、钮
  /// 左键回行；钮上下不接，冒泡页面 remotePageKey 走行列。
  KeyEventResult _onKey(KeyEvent event, bool showFollow) {
    if (event is KeyUpEvent || !showFollow) return KeyEventResult.ignored;
    final intended = intendedFocusNode();
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        (_rowFocus.hasPrimaryFocus || intended == _rowFocus)) {
      focusSync(_followFocus);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        (_followFocus.hasPrimaryFocus || intended == _followFocus)) {
      focusSync(_rowFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final drama = widget.drama;
    final sourceName = SourceSite.byId(drama.source).name;
    final form = AppScope.formFactorOf(context);
    final showFollow =
        widget.onFollow != null &&
        (form == FormFactor.pad || form == FormFactor.television);
    // 恒包 Theme+FocusOutline（同 TileFocus 常驻口径）；
    // 钮聚焦时行描边保持，不只剩钮自己的白细边。
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _onKey(event, showFollow),
      child: Theme(
        data: theme.copyWith(focusColor: Colors.transparent),
        child: FocusOutline(
          visible: focusVisible(_rowFocus.hasPrimaryFocus || _followFocused),
          radius: 20,
          offset: 3,
          child: ListTile(
            focusNode: _rowFocus,
            autofocus: widget.autofocus,
            leading: SizedBox(
              width: 44,
              height: 60,
              child: DramaCover(drama: drama, radius: 8, details: false),
            ),
            title: Text(
              drama.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                if (sourceName.isNotEmpty) sourceName,
                if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
                if (drama.category.isNotEmpty) drama.category,
                if (drama.score.isNotEmpty) '★ ${drama.score}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
            trailing: showFollow
                ? Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onFocusChange: (focused) {
                      if (_followFocused != focused) {
                        setState(() => _followFocused = focused);
                      }
                    },
                    child: FollowCapsuleButton(
                      followed: widget.followed ?? false,
                      onPressed: widget.onFollow!,
                      focusNode: _followFocus,
                    ),
                  )
                : const Icon(Icons.play_circle_outline_rounded),
            onTap: widget.onTap,
          ),
        ),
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
