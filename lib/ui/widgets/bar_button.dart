import 'package:flutter/material.dart';

import '../theme/app_skin.dart';
import '../theme/glass_surface.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';
import 'group_card.dart';

/// 顶部圆形图标钮（短剧之家标志件）：深色黑 40% 圆底 + 白图标 + 细描边，
/// 浅色米黄玻璃圆底。TV 焦点环与放大由 [FocusRing] 保留。
class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = V3.headerCircleSize,
    this.focusNode,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// TV 顶栏等需要固定焦点落点的钮传入（如设置齿轮挂
  /// _tabFocus[mine]，内容区按上/返回时焦点才有处可回）。
  final FocusNode? focusNode;

  /// 默认与首页顶栏圆钮同尺寸；分类行等矮行可传小一号。
  final double size;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    // 与首页 V3CircleButton 同尺寸，顶栏圆钮不分叉。
    final size = this.size;
    return FocusRing(
      radius: 999,
      child: GlassBackdrop(
        radius: size / 2,
        child: IconButton(
          tooltip: tooltip,
          focusNode: focusNode,
          onPressed: onPressed,
          icon: Icon(icon, size: size * 0.5),
          style: IconButton.styleFrom(
            fixedSize: Size.square(size),
            minimumSize: Size.square(size),
            backgroundColor: dark
                ? V3.circleButton
                : skin.chipFill.withValues(alpha: 0.62),
            foregroundColor: dark ? V3.textPrimary : skin.primaryText,
            disabledForegroundColor: (dark ? V3.textPrimary : skin.primaryText)
                .withValues(alpha: 0.4),
            side: BorderSide(color: dark ? V3.glassCardBorder : skin.border),
            shape: const CircleBorder(),
          ),
        ),
      ),
    );
  }
}
