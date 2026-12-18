import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import 'focus_ring.dart';

/// Slider 原生把上下键也当调值，遥控焦点会被滑杆困住
/// （如设置播放页倍速滑杆下不去默认画质）。上下键改走
/// 焦点移动，左右键仍调值。Slider 自己先处理按键，
/// 祖先 Focus 的 onKeyEvent 拦不住，必须在 HardwareKeyboard
/// 层（焦点分发之前）拦截，且只在滑杆有焦点时生效。
///
/// 逃逸口径与 remotePageKey 一致（283 自审 P0 同类）：此前
/// 走 focusInDirection 全局遍历，候选只认屏内 4px，下一项
/// 隔着卡片间距/小节标题刚出屏就被过滤、失败还吞键，滑杆
/// 在设置详情/弹幕面板里照样卡死，绕开了详情页已修的
/// 「240 放宽 + 先滚再找」。这里在同一 FocusScope 子树内
/// （设置详情 scope 只含详情、弹窗/底单只含弹层，不串侧栏/
/// 分组列）按最近邻找，找不到先滚最近的竖向滚动祖先大半
/// 屏、下一帧再找；滚不动才是真边缘。
class SliderFocusEscape extends StatefulWidget {
  const SliderFocusEscape({super.key, required this.child});
  final Widget child;

  @override
  State<SliderFocusEscape> createState() => _SliderFocusEscapeState();
}

class _SliderFocusEscapeState extends State<SliderFocusEscape> {
  var _focused = false;
  var _remote = false;

  /// 先滚再找的代际：连按时旧重试作废，不抢回旧落点
  /// （与 focus_ring 里 remotePageKey 的重试同一口径）。
  static var _scrollRetryGeneration = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (!_focused || event is KeyUpEvent) return false;
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (direction == null) return false;
    // 本页已被弹层盖住时不逃逸、更不滚底层页；遥控形态
    // 吞键防 Slider 原生调值，弹层内按键照常走弹层焦点。
    if (mounted && pageRouteCovered(context)) return _remote;
    // 连按时 primaryFocus 还停在上一格，认落焦意图目标，
    // 与 remotePageKey 一致，避免每下都从滑杆重算。
    final current =
        intendedFocusNode() ?? FocusManager.instance.primaryFocus;
    if (current == null || current is FocusScopeNode) return _remote;
    // 候选收窄到滑杆所在 FocusScope 子树：设置详情滑杆
    // 不串左侧分组列/壳层侧栏，弹层滑杆不出弹层；整页
    // scope（播放/音乐页）则全页可达。无 scope 时不限。
    final scope = current.nearestScope;
    bool inside(FocusNode node) {
      if (scope == null) return true;
      FocusNode? ancestor = node;
      while (ancestor != null) {
        if (ancestor == scope) return true;
        ancestor = ancestor.parent;
      }
      return false;
    }

    final moved = focusNearestInDirection(
      current,
      direction,
      focusSync,
      accept: inside,
      // 与 remotePageKey 同口径：下一项刚出屏（卡片间距/
      // 小节标题）仍是正确落点，落焦后 focusSync 滚入。
      viewportMargin: 240,
    );
    if (moved) return true;
    if (_scrollAndRetry(current, direction, inside)) return true;
    // 真边缘（该方向无候选且滚不动）：遥控形态必须吞键，
    // 放行的话 Slider 原生把上下当调值，用户只是想移焦点
    // 却改了设置，焦点留在滑杆上可见（remotePageKey 下
    // 边缘同为停住 handled）。手机/PC 键盘保持原行为
    // （边界上下调值）。
    return _remote;
  }

  /// 方向键无候选时先滚再找：滚滑杆最近的滚动祖先大半屏，
  /// 下一帧用同一节点重试最近邻（新候选已构建/进视口）。
  /// 返回 false 表示无可滚/已到边缘，调用方按真边缘处理。
  bool _scrollAndRetry(
    FocusNode current,
    TraversalDirection direction,
    bool Function(FocusNode node) accept,
  ) {
    final context = current.context;
    if (context == null || !context.mounted) return false;
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return false;
    final position = scrollable.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return false;
    }
    // 只滚竖向祖先：横滑带里的滑杆上下键不该把整行横滚。
    if (scrollable.axisDirection != AxisDirection.down &&
        scrollable.axisDirection != AxisDirection.up) {
      return false;
    }
    final step = position.viewportDimension * 0.75;
    final target = direction == TraversalDirection.down
        ? math.min(position.pixels + step, position.maxScrollExtent)
        : math.max(position.pixels - step, position.minScrollExtent);
    if ((target - position.pixels).abs() < 1) return false;
    final generation = ++_scrollRetryGeneration;
    position.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _scrollRetryGeneration) return;
      if (!focusNodeAttached(current)) return;
      // 焦点已被用户/新链移走就不抢。
      final primary = FocusManager.instance.primaryFocus;
      if (intendedFocusNode() != current &&
          primary != current &&
          primary != null &&
          primary is! FocusScopeNode) {
        return;
      }
      focusNearestInDirection(
        current,
        direction,
        focusSync,
        accept: accept,
        viewportMargin: 240,
      );
    });
    // 静止画面无新帧时 postFrame 永远不跑：强制调度一帧。
    WidgetsBinding.instance.ensureVisualUpdate();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // TV 与平板遥控形态同一套规则（与设置页 _remote 一致）；
    // 手机/PC 键盘边界上下仍调值。
    _remote =
        AppScope.televisionOf(context) ||
        AppScope.formFactorOf(context) == FormFactor.pad;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => _focused = focused,
      child: widget.child,
    );
  }
}

class ContainedSlider extends StatelessWidget {
  const ContainedSlider({super.key, required this.slider});

  final Slider slider;

  double _step(TargetPlatform platform) {
    final divisions = slider.divisions;
    if (divisions != null) return 1 / divisions;
    return switch (platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => .1,
      _ => .05,
    };
  }

  double _fraction(double value) => slider.max > slider.min
      ? ((value - slider.min) / (slider.max - slider.min)).clamp(0.0, 1.0)
      : 0;

  double _lerp(double fraction) =>
      slider.min + (slider.max - slider.min) * fraction.clamp(0.0, 1.0);

  String _describe(double fraction) {
    final format = slider.semanticFormatterCallback;
    return format == null
        ? '${(fraction.clamp(0.0, 1.0) * 100).round()}%'
        : format(_lerp(fraction));
  }

  void _adjust(double fraction) {
    final target = _lerp(fraction);
    slider.onChangeStart?.call(slider.value);
    slider.onChanged?.call(target);
    slider.onChangeEnd?.call(target);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = slider.onChanged != null;
    final current = _fraction(slider.value);
    final step = _step(Theme.of(context).platform);
    return Semantics(
      container: true,
      slider: true,
      enabled: enabled,
      label: slider.label,
      value: _describe(current),
      increasedValue: _describe(current + step),
      decreasedValue: _describe(current - step),
      onIncrease: enabled ? () => _adjust(current + step) : null,
      onDecrease: enabled ? () => _adjust(current - step) : null,
      child: ExcludeSemantics(
        child: SliderFocusEscape(
          child: Overlay.wrap(
            clipBehavior: Clip.none,
            alwaysSizeToContent: true,
            child: slider,
          ),
        ),
      ),
    );
  }
}
