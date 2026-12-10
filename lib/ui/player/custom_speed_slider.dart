import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';

/// 自定义倍速滑杆：预设档之外任意调（0.25–4.0，步进 0.05）。
/// 拖动只改本地显示，松手才真正 setSpeed 并落盘，避免拖动中
/// 反复写偏好/改播放速率；两侧 ± 钮点按即生效（TV/桌面也好用）。
class CustomSpeedSlider extends StatefulWidget {
  const CustomSpeedSlider({
    super.key,
    required this.speed,
    required this.onSelected,
    this.dark = false,
  });

  final double speed;
  final Future<void> Function(double speed) onSelected;

  /// 深色浮层（横屏/桌面倍速面板）上文字图标用白色。
  final bool dark;

  @override
  State<CustomSpeedSlider> createState() => _CustomSpeedSliderState();
}

class _CustomSpeedSliderState extends State<CustomSpeedSlider> {
  late double _value = clampCustomSpeed(widget.speed);

  @override
  void didUpdateWidget(CustomSpeedSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed != widget.speed) {
      _value = clampCustomSpeed(widget.speed);
    }
  }

  void _apply(double value) {
    final speed = clampCustomSpeed(value);
    setState(() => _value = speed);
    widget.onSelected(speed);
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.dark
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;
    return Row(
      children: [
        Text(tr('自定义'), style: TextStyle(fontSize: 13, color: color)),
        IconButton(
          icon: const Icon(Icons.remove_rounded, size: 18),
          color: color,
          tooltip: tr('减小倍速'),
          visualDensity: VisualDensity.compact,
          onPressed: _value <= customSpeedMin
              ? null
              : () => _apply(_value - customSpeedStep),
        ),
        Expanded(
          child: Slider(
            value: _value,
            min: customSpeedMin,
            max: customSpeedMax,
            divisions: ((customSpeedMax - customSpeedMin) / customSpeedStep)
                .round(),
            label: speedLabel(_value),
            onChanged: (value) =>
                setState(() => _value = clampCustomSpeed(value)),
            onChangeEnd: _apply,
          ),
        ),
        IconButton(
          icon: const Icon(Icons.add_rounded, size: 18),
          color: color,
          tooltip: tr('增大倍速'),
          visualDensity: VisualDensity.compact,
          onPressed: _value >= customSpeedMax
              ? null
              : () => _apply(_value + customSpeedStep),
        ),
        SizedBox(
          width: 44,
          child: Text(
            speedLabel(_value),
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
