import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';

/// Slider 原生把上下键也当调值，遥控焦点会被滑杆困住
/// （如设置播放页倍速滑杆下不去默认画质）。上下键改走
/// 焦点移动，左右键仍调值。Slider 自己先处理按键，
/// 祖先 Focus 的 onKeyEvent 拦不住，必须在 HardwareKeyboard
/// 层（焦点分发之前）拦截，且只在滑杆有焦点时生效。
class SliderFocusEscape extends StatefulWidget {
  const SliderFocusEscape({super.key, required this.child});
  final Widget child;

  @override
  State<SliderFocusEscape> createState() => _SliderFocusEscapeState();
}

class _SliderFocusEscapeState extends State<SliderFocusEscape> {
  var _focused = false;
  var _television = false;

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
    final focus = FocusManager.instance.primaryFocus;
    final moved = focus != null && focus.focusInDirection(direction);
    // TV 边界（该方向没有可聚焦项）必须吞键：放行的话 Slider
    // 原生把上下当调值，用户只是想移焦点却改了设置。焦点留在
    // 滑杆上可见。手机/PC 键盘保持原行为（边界上下调值）。
    return moved || _television;
  }

  @override
  Widget build(BuildContext context) {
    _television = AppScope.televisionOf(context);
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
