import 'package:flutter/material.dart';

import '../app_scope.dart';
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
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final television = AppScope.of(context).television;
    final size = television ? 40.0 : 38.0;
    return FocusRing(
      radius: 999,
      child: GlassBackdrop(
        radius: size / 2,
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: Icon(icon, size: 20),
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
