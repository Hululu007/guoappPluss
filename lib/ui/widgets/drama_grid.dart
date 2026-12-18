import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'drama_tile.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';
import 'group_card.dart';
import 'pill_button.dart';
import 'motion/motion_widgets.dart';

(int, double, double) _gridLayoutFor(FormFactor form, double width) =>
    switch (form) {
      FormFactor.phone => (3, V3.cardGap, 22.0),
      FormFactor.television => (
        ((width + V3.cardGapTv) / 120).floor().clamp(3, 8),
        V3.cardGapTv,
        24.0,
      ),
      FormFactor.window => (
        math.max(2, ((width + 16) / 164).floor()),
        16.0,
        24.0,
      ),
      FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 22.0),
    };

(int, double, double) _posterGridLayoutFor(FormFactor form, double width) =>
    switch (form) {
      FormFactor.phone => (3, V3.cardGap, 22.0),
      FormFactor.television => (6, V3.cardGapTv, 24.0),
      FormFactor.pad || FormFactor.window => (() {
        final desktop = form == FormFactor.window;
        final minimum = desktop ? 140.0 : 120.0;
        final gap = 16.0;
        final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
        return (columns, gap, 22.0);
      })(),
    };

(int, double, double) _gridLayout(BuildContext context, double width) =>
    _gridLayoutFor(AppScope.formFactorOf(context), width);

double dramaTileWidth(BuildContext context, double width) {
  final (columns, spacing, _) = _gridLayout(context, width);
  return (width - (columns - 1) * spacing) / columns;
}

SliverGridDelegate dramaGridDelegate(BuildContext context, double width) {
  final (columns, spacing, runSpacing) = _gridLayout(context, width);
  final tile = dramaTileWidth(context, width);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(context, tile),
  );
}

class GridColumnsRef {
  int value = 1;
}

class AdaptivePosterGridDelegate extends SliverGridDelegate {
  AdaptivePosterGridDelegate({
    required this.formFactor,
    required this.textScaler,
    required this.television,
    this.dramaTile = false,
    this.columnsRef,
  });

  factory AdaptivePosterGridDelegate.drama(
    BuildContext context, {
    GridColumnsRef? columnsRef,
  }) => AdaptivePosterGridDelegate(
    formFactor: AppScope.formFactorOf(context),
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: true,
    columnsRef: columnsRef,
  );

  factory AdaptivePosterGridDelegate.progress(
    BuildContext context, {
    GridColumnsRef? columnsRef,
  }) => AdaptivePosterGridDelegate(
    formFactor: AppScope.formFactorOf(context),
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: false,
    columnsRef: columnsRef,
  );

  final FormFactor formFactor;
  final TextScaler textScaler;
  final bool television;
  final bool dramaTile;
  final GridColumnsRef? columnsRef;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final (columns, spacing, runSpacing) = dramaTile
        ? _gridLayoutFor(formFactor, width)
        : _posterGridLayoutFor(formFactor, width);
    columnsRef?.value = columns;
    final usableWidth = math.max(0.0, width - spacing * (columns - 1));
    final tileWidth = usableWidth / columns;
    final mainExtent = dramaTile
        ? DramaTile.extentForMetrics(
            tileWidth,
            textScaler: textScaler,
            television: television,
          )
        : ProgressPoster.extentForMetrics(
            tileWidth,
            textScaler: textScaler,
            television: television,
          );
    return SliverGridRegularTileLayout(
      crossAxisCount: columns,
      mainAxisStride: mainExtent + runSpacing,
      crossAxisStride: tileWidth + spacing,
      childMainAxisExtent: mainExtent,
      childCrossAxisExtent: tileWidth,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(covariant AdaptivePosterGridDelegate oldDelegate) =>
      oldDelegate.formFactor != formFactor ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.television != television ||
      oldDelegate.dramaTile != dramaTile;
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatefulWidget {
  const DramaSliverGrid({
    super.key,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.entered,
    this.showScore = false,
    this.exploreBlur = false,
    this.firstFocusNode,
    this.onUpEdge,
    this.onLeftEdge,
  });
  final bool exploreBlur;
  final FocusNode? firstFocusNode;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final Set<Object>? entered;
  final bool showScore;

  /// 首行上键 / 首列左键的出口（回分类胶囊 / 回侧栏）；
  /// 不传则停在原地，不靠几何遍历乱跳到顶栏或侧栏。
  final VoidCallback? onUpEdge;
  final VoidCallback? onLeftEdge;

  @override
  State<DramaSliverGrid> createState() => _DramaSliverGridState();
}

class _DramaSliverGridState extends State<DramaSliverGrid> {
  final _columns = GridColumnsRef();
  final _tileFocus = <String, FocusNode>{};

  FocusNode _nodeFor(int index, Drama drama) {
    if (index == 0 && widget.firstFocusNode != null) {
      return widget.firstFocusNode!;
    }
    // 键带下标：同剧在网格里重复出现时不共用一个节点。
    return _tileFocus.putIfAbsent(
      '$index:${drama.id}',
      () => FocusNode(debugLabel: 'grid-tile-${drama.id}'),
    );
  }

  @override
  void dispose() {
    for (final node in _tileFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// TV/平板网格显式方向键：左右行内走（行尾续下一行首）、
  /// 上下同列走，首行上/首列左走出口，其余边缘停住。
  /// 不用 nextFocus/几何遍历，避免焦点串到侧栏、顶栏、
  /// 相邻分页或屏外卡（分类页焦点乱跑的根源）。
  KeyEventResult _onTileKey(int index, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final form = AppScope.formFactorOf(context);
    if (form != FormFactor.pad && form != FormFactor.television) {
      return wrapGridRow(index, _columns.value, widget.items.length, event);
    }
    final columns = _columns.value < 1 ? 1 : _columns.value;
    final count = widget.items.length;
    int? target;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowRight:
        target = index + 1 < count ? index + 1 : null;
      case LogicalKeyboardKey.arrowLeft:
        if (index % columns == 0) {
          widget.onLeftEdge?.call();
          return KeyEventResult.handled;
        }
        target = index - 1;
      case LogicalKeyboardKey.arrowDown:
        target = index + columns < count ? index + columns : null;
      case LogicalKeyboardKey.arrowUp:
        if (index < columns) {
          widget.onUpEdge?.call();
          return KeyEventResult.handled;
        }
        target = index - columns;
      default:
        return KeyEventResult.ignored;
    }
    if (target != null) {
      final node = _nodeFor(target, widget.items[target]);
      if (node.context != null) revealFocus(node);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => SliverGrid.builder(
    gridDelegate: AdaptivePosterGridDelegate.drama(
      context,
      columnsRef: _columns,
    ),
    itemCount: widget.items.length,
    itemBuilder: (context, index) {
      final drama = widget.items[index];
      final tile = Focus(
        key: ValueKey(drama.id),
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => _onTileKey(index, event),
        child: DramaTile(
          drama: drama,
          rank: widget.rankOf?.call(drama),
          watched: widget.watchedOf?.call(drama) ?? false,
          focusNode: _nodeFor(index, drama),
          autofocus: widget.autofocus && index == 0,
          showScore: widget.showScore,
          exploreBlur: widget.exploreBlur,
          onTap: () => widget.onOpen(drama),
          onMore: widget.onMore == null ? null : () => widget.onMore!(drama),
        ),
      );
      final played = widget.entered;
      if (played == null) return tile;
      return EnterOnce(
        key: ValueKey(drama.id),
        id: drama.id,
        played: played,
        index: index,
        child: tile,
      );
    },
  );
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({super.key, required this.feed, required this.child});
  final DramaFeed feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed == widget.feed) return;
    oldWidget.feed.removeListener(_feedChanged);
    widget.feed.addListener(_feedChanged);
  }

  @override
  void dispose() {
    widget.feed.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (!widget.feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    final feed = widget.feed;
    if (metrics.extentAfter < 600 && feed.canLoadMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) => feed.loadMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: glassDarkOf(context)
                          ? V3.textPrimary
                          : theme.colorScheme.onSurface,
                    ),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        radius: 999,
                        child: PillButton(
                          label: tr('重试'),
                          style: PillStyle.secondary,
                          dense: true,
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text(tr('已经到底了'), style: caption),
          ),
        ),
      ),
    );
  }
}

class DramaGridSkeleton extends StatefulWidget {
  const DramaGridSkeleton({super.key, required this.padding});
  final EdgeInsets padding;

  @override
  State<DramaGridSkeleton> createState() => _DramaGridSkeletonState();
}

class _DramaGridSkeletonState extends State<DramaGridSkeleton>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final _opacity = Tween(
    begin: .45,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Motion.standard));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('正在加载'),
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding;
          final width = constraints.maxWidth - padding.horizontal;
          final (columns, _, runSpacing) = _gridLayout(context, width);
          final extent = DramaTile.extentFor(
            context,
            dramaTileWidth(context, width),
          );
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (extent + runSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          final fill = glassDarkOf(context)
              ? V3.glassCard
              : Theme.of(context).colorScheme.surfaceContainerHighest;
          return FadeTransition(
            opacity: _opacity,
            child: GridView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              gridDelegate: dramaGridDelegate(context, width),
              itemCount: rows * columns,
              itemBuilder: (context, _) => _SkeletonTile(fill: fill),
            ),
          );
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({required this.fill});
  final Color fill;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title =
        scaler.scale(DramaTile.titleStyle(context).fontSize!) *
        V3.cardTitleLineHeight;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) *
        V3.cardSubLineHeight;
    Widget bar(double height, double width) => Padding(
      padding: EdgeInsets.zero,
      child: SizedBox(
        height: height,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: width,
          heightFactor: .7,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(V3.radiusPoster),
            ),
          ),
        ),
        const SizedBox(height: V3.coverCaptionGap),
        bar(title, .9),
        bar(title, .6),
        const SizedBox(height: V3.cardTitleSubGap),
        bar(subtitle, .4),
      ],
    );
  }
}
