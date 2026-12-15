import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 横向滑切 tab 的目标预览：[label] 是拖拽中/切换后反馈胶囊的文案，
/// [canSwitch] 为假表示已到首/末 tab（只给边界反馈，不切换）。
class TabSwipePreview {
  const TabSwipePreview(this.label, {this.canSwitch = true});
  final String label;
  final bool canSwitch;
}

/// 左边缘系统返回手势区：从这里起手的横向拖拽不触发滑切，
/// 避免与 Android 全面屏返回/ iOS 边缘返回打架。
const tabSwipeEdgeGuard = 24.0;

/// 横向拖拽累计位移达到此值才切换（约一指宽，小幅误碰不切）。
const tabSwipeThreshold = 64.0;

/// 快速横甩的最小位移与速度：甩得快时不用拖满阈值。
const tabSwipeFlingDistance = 28.0;
const tabSwipeFlingVelocity = 550.0;

/// 起手位置是否落在左边缘守卫区。
bool tabSwipeEdgeGuarded(double startX) => startX <= tabSwipeEdgeGuard;

/// 一次横向拖拽结束时应切换的方向：左滑（dx<0）进下一个 tab（+1），
/// 右滑（dx>0）回上一个（-1）；未达阈值/斜向拖拽返回 0。
/// 纵向位移占主导时不切，上下滚/上下刷视频不被横向手势吞掉。
int tabSwipeDelta({
  required double dx,
  required double dy,
  required double velocityX,
}) {
  if (dx.abs() <= dy.abs()) return 0;
  final fling =
      dx.abs() >= tabSwipeFlingDistance &&
      velocityX.abs() >= tabSwipeFlingVelocity &&
      velocityX.sign == dx.sign;
  if (dx.abs() < tabSwipeThreshold && !fling) return 0;
  return dx < 0 ? 1 : -1;
}

/// 给竖向滚动/竖向 PageView 内容套一层横向阈值滑切：
/// 不嵌套横向 PageView，靠手势竞技场按方向分流——横向占主导才归它，
/// 纵向滚动、点按、内部横向滚动行（胶囊行）都照常工作。
/// 只认触摸/触控笔：鼠标拖拽（PC）、遥控按键（TV）不触发，焦点不受影响。
/// 拖拽中顶部浮出目标 tab 胶囊（进度随位移），切换后停留片刻并震动一下，
/// 切换结果明确可见，不靠猜。
class HorizontalTabSwipe extends StatefulWidget {
  const HorizontalTabSwipe({
    super.key,
    required this.child,
    required this.onSwipe,
    required this.preview,
    this.enabled = true,
    this.feedbackTop = 12,
  });
  final Widget child;

  /// 达到阈值且可切换时回调，delta 为 +1（下一个）/ -1（上一个）。
  final ValueChanged<int> onSwipe;

  /// 某方向的目标预览；返回 null 表示该方向不给反馈也不切换。
  final TabSwipePreview? Function(int delta) preview;
  final bool enabled;

  /// 反馈胶囊距本组件顶部的距离（刷一刷避开顶栏胶囊行）。
  final double feedbackTop;

  @override
  State<HorizontalTabSwipe> createState() => _HorizontalTabSwipeState();
}

class _HorizontalTabSwipeState extends State<HorizontalTabSwipe> {
  int? _pointer;
  Offset? _downGlobal;
  PointerDeviceKind? _kind;
  bool _ignored = false;
  double _dx = 0;
  double _dy = 0;
  Timer? _feedbackTimer;
  String? _feedbackLabel;
  bool _feedbackCanSwitch = true;
  int _feedbackDelta = 1;

  bool get _dragging => _dx.abs() > 8;

  @override
  void didUpdateWidget(covariant HorizontalTabSwipe oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 拖拽中途被禁用（进详情/进编辑/搜索聚焦）时清掉残留反馈。
    if (oldWidget.enabled && !widget.enabled) {
      _feedbackTimer?.cancel();
      _feedbackLabel = null;
      _dx = 0;
      _dy = 0;
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  void _pointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _downGlobal = event.position;
    _kind = event.kind;
  }

  void _pointerDone(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _downGlobal = null;
    _kind = null;
  }

  void _dragStart(DragStartDetails _) {
    _feedbackTimer?.cancel();
    _dx = 0;
    _dy = 0;
    final down = _downGlobal;
    _ignored =
        down == null ||
        tabSwipeEdgeGuarded(down.dx) ||
        (_kind != PointerDeviceKind.touch &&
            _kind != PointerDeviceKind.stylus &&
            _kind != PointerDeviceKind.invertedStylus);
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (_ignored) return;
    setState(() {
      _dx += details.delta.dx;
      _dy += details.delta.dy;
    });
  }

  void _dragEnd(DragEndDetails details) {
    if (_ignored) {
      _resetDrag();
      return;
    }
    final delta = tabSwipeDelta(
      dx: _dx,
      dy: _dy,
      velocityX: details.velocity.pixelsPerSecond.dx,
    );
    final preview = delta == 0 ? null : widget.preview(delta);
    _resetDrag();
    if (delta == 0 || preview == null) return;
    setState(() {
      _feedbackLabel = preview.label;
      _feedbackCanSwitch = preview.canSwitch;
      _feedbackDelta = delta;
    });
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _feedbackLabel = null);
    });
    if (preview.canSwitch) {
      unawaited(HapticFeedback.selectionClick());
      widget.onSwipe(delta);
    }
  }

  void _resetDrag() {
    if (_dx == 0 && _dy == 0) return;
    setState(() {
      _dx = 0;
      _dy = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final delta = _dx < 0 ? 1 : -1;
    final dragPreview = _dragging ? widget.preview(delta) : null;
    final label = dragPreview?.label ?? _feedbackLabel;
    final canSwitch = dragPreview?.canSwitch ?? _feedbackCanSwitch;
    final shownDelta = dragPreview != null ? delta : _feedbackDelta;
    final progress = (_dx.abs() / tabSwipeThreshold).clamp(0.0, 1.0);
    final colors = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: _pointerDown,
      onPointerUp: _pointerDone,
      onPointerCancel: _pointerDone,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: widget.enabled ? _dragStart : null,
        onHorizontalDragUpdate: widget.enabled ? _dragUpdate : null,
        onHorizontalDragEnd: widget.enabled ? _dragEnd : null,
        onHorizontalDragCancel: widget.enabled ? _resetDrag : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (label != null)
              Positioned(
                top: widget.feedbackTop,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Semantics(
                      liveRegion: true,
                      label: label,
                      child: ExcludeSemantics(
                        child: AnimatedOpacity(
                          key: const ValueKey('tab-swipe-feedback'),
                          opacity: dragPreview != null
                              ? 0.45 + 0.55 * progress
                              : 1,
                          duration: const Duration(milliseconds: 120),
                          child: Transform.scale(
                            scale: dragPreview != null
                                ? 0.92 + 0.08 * progress
                                : 1,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: colors.inverseSurface.withValues(
                                  alpha: canSwitch ? 0.88 : 0.62,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    shownDelta > 0
                                        ? Icons.chevron_left_rounded
                                        : Icons.chevron_right_rounded,
                                    size: 16,
                                    color: colors.onInverseSurface,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: colors.onInverseSurface,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 横向胶囊行：选中胶囊不在完整可见范围时自动滚入（居中），
/// 已完整可见时不动，点按可见胶囊不跳位。只滚本行，
/// 不像 Scrollable.ensureVisible 那样连带滚动外层竖向列表。
/// 首帧（直达深分类）、选中变化、胶囊数量变化（异步加载）都会校正。
class CapsuleScrollRow extends StatefulWidget {
  const CapsuleScrollRow({
    super.key,
    required this.children,
    required this.selectedIndex,
    this.padding = EdgeInsets.zero,
    this.spacing = 0,
  });
  final List<Widget> children;

  /// 选中胶囊下标；-1 表示无选中（如筛选未选、已看完过滤中）。
  final int selectedIndex;
  final EdgeInsets padding;
  final double spacing;

  @override
  State<CapsuleScrollRow> createState() => _CapsuleScrollRowState();
}

class _CapsuleScrollRowState extends State<CapsuleScrollRow> {
  final _scroll = ScrollController();
  final _viewport = GlobalKey();
  var _keys = <GlobalKey>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  @override
  void didUpdateWidget(covariant CapsuleScrollRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.children.length != widget.children.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    if (!mounted || !_scroll.hasClients) return;
    final index = widget.selectedIndex;
    if (index < 0 || index >= _keys.length) return;
    final position = _scroll.position;
    final viewportContext = _viewport.currentContext;
    if (viewportContext == null) return;
    final metrics = capsuleItemMetrics(viewportContext, _keys[index]);
    if (metrics == null) return;
    final target = capsuleRevealOffset(
      pixels: position.pixels,
      minExtent: position.minScrollExtent,
      maxExtent: position.maxScrollExtent,
      viewportWidth: position.viewportDimension,
      itemLeftInViewport: metrics.left,
      itemWidth: metrics.width,
    );
    if (target == null) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(target);
    } else {
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_keys.length != widget.children.length) {
      _keys = [for (final _ in widget.children) GlobalKey()];
    }
    return SingleChildScrollView(
      key: _viewport,
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: widget.padding,
      child: Row(
        spacing: widget.spacing,
        children: [
          for (final (index, child) in widget.children.indexed)
            KeyedSubtree(key: _keys[index], child: child),
        ],
      ),
    );
  }
}

/// 胶囊行选中项滚入的位移计算（供 CategoryTabs 等自有滚动控制器复用）：
/// 返回应滚动到的 offset；选中项已完整可见时返回 null（不动）。
double? capsuleRevealOffset({
  required double pixels,
  required double minExtent,
  required double maxExtent,
  required double viewportWidth,
  required double itemLeftInViewport,
  required double itemWidth,
}) {
  if (itemLeftInViewport >= 0 &&
      itemLeftInViewport + itemWidth <= viewportWidth) {
    return null;
  }
  final target =
      (pixels + itemLeftInViewport - (viewportWidth - itemWidth) / 2).clamp(
        minExtent,
        maxExtent,
      );
  return (target - pixels).abs() < 1 ? null : target;
}

/// 取 [item] 相对 [viewport] 的左偏移与宽度，供滚入计算；不可测返回 null。
({double left, double width})? capsuleItemMetrics(
  BuildContext viewportContext,
  GlobalKey itemKey,
) {
  final viewport = viewportContext.findRenderObject();
  final item = itemKey.currentContext?.findRenderObject();
  if (viewport is! RenderBox || item is! RenderBox || !item.hasSize) {
    return null;
  }
  return (
    left:
        item.localToGlobal(Offset.zero).dx -
        viewport.localToGlobal(Offset.zero).dx,
    width: math.max(item.size.width, 0),
  );
}
