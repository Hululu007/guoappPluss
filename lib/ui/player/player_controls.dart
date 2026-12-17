import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../v3/v3_tokens.dart';
import '../widgets/motion/motion_widgets.dart';

/// 播放控件统一口径（竖屏短剧页 / 横屏小窗 / 横屏全屏共用同一套）：
/// 顶栏 返回·主页·剧名/集号·追剧·小窗·锁定；
/// 底栏左胶囊 播放·上一集·下一集，右胶囊 倍速·清晰度（宽度够时）·
/// 弹幕·设置·选集·投屏·比例（宽度够时）·全屏（非全屏时）。
/// 竖屏底部只留双胶囊：倍速/清晰度走顶栏齿轮播放设置，
/// 弹幕/线路在顶栏小图标，投屏在右胶囊（Jordan 2026-12-17
/// 删底部大卡，不重复占版面）。
class PlayerGlassCapsule extends StatelessWidget {
  const PlayerGlassCapsule({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => V3Glass(
    radius: V3.radiusPill,
    color: V3.glass,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

/// 胶囊内裸图标 / 顶栏黑色圆形钮，尺寸与禁用透明度三处一致。
class PlayerControlIcon extends StatelessWidget {
  const PlayerControlIcon({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 40,
    this.iconSize = 24,
    this.color,
    this.animated = false,
    this.circled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final Color? color;
  final bool animated;

  /// 顶栏（胶囊外）黑色圆形底；胶囊内裸图标。
  final bool circled;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    icon: animated
        ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
        : Icon(icon),
    iconSize: iconSize,
    tooltip: label,
    color: color ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
      // 胶囊内裸图标：表面是胶囊毛玻璃本身，不再逐个加底/描边；
      // 顶栏圆钮走深色玻璃底+细描边（形状保持圆形）。
      backgroundColor: circled ? V3.circleButton : Colors.transparent,
      side: circled ? null : BorderSide.none,
      shape: circled
          ? const CircleBorder(side: BorderSide(color: V3.glassCardBorder))
          : null,
    ),
  );
}

/// 胶囊内文字钮（倍速/清晰度/选集），字号与内边距三处一致。
class PlayerControlText extends StatelessWidget {
  const PlayerControlText({
    super.key,
    required this.text,
    required this.label,
    required this.onPressed,
    this.bold = false,
  });

  final String text;
  final String label;
  final VoidCallback? onPressed;
  final bool bold;

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    button: true,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        textStyle: TextStyle(
          fontSize: 14,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      child: Text(text),
    ),
  );
}

/// 弹幕开关：三处都是点按切换开/关，样式（绿）设置在播放设置里，
/// 不再单独放一个调样式的钮。
class PlayerDanmakuButton extends StatelessWidget {
  const PlayerDanmakuButton({
    super.key,
    required this.enabled,
    required this.v3,
    required this.onPressed,
  });

  final bool enabled;
  final bool v3;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => PlayerControlIcon(
    icon: enabled ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
    label: enabled ? tr('关闭弹幕') : tr('打开弹幕'),
    onPressed: onPressed,
    color: enabled
        ? v3
              ? V3.switchOn
              : Theme.of(context).colorScheme.primary
        : null,
    animated: true,
  );
}
