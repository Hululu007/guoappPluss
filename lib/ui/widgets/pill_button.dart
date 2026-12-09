import 'package:flutter/material.dart';

import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import 'group_card.dart';

enum PillStyle {
  /// 白色大胶囊（深色）/ 黑色大胶囊（浅色）：全屏最主要的动作（播放 / 登录）。
  primary,

  /// 玻璃描边胶囊：并列的次要动作（详情 / 取消）。
  secondary,

  /// 玻璃实心小胶囊：分段控件、筛选胶囊的未选态。
  chip,
}

/// 全站唯一的按钮形态：胶囊。参数只有文案、图标、样式、回调，
/// 页面不各写一套 ButtonStyle；每个按钮都接真实 [onPressed]。
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.style = PillStyle.primary,
    this.dense = false,
    this.expand = false,
    this.autofocus = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final PillStyle style;

  /// 36 高的小胶囊，用于筛选/分段；默认 52 高。
  final bool dense;
  final bool expand;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final height = dense ? 36.0 : 52.0;
    final (
      Color background,
      Color foreground,
      BorderSide? side,
    ) = switch (style) {
      PillStyle.primary =>
        dark
            ? (V3.pillWhite, V3.onPillWhite, null)
            : (skin.primaryText, skin.background, null),
      PillStyle.secondary =>
        dark
            ? (
                V3.glassCard,
                V3.textPrimary,
                const BorderSide(color: V3.glassCardBorder),
              )
            : (skin.chipFill, skin.primaryText, BorderSide(color: skin.border)),
      PillStyle.chip =>
        dark
            ? (V3.glassCard, V3.textSecondary, null)
            : (skin.chipFill, skin.chipText, null),
    };
    final enabled = onPressed != null;
    final fg = enabled ? foreground : foreground.withValues(alpha: 0.4);
    final radius = BorderRadius.circular(999);
    return Opacity(
      opacity: enabled ? 1 : 0.7,
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: side ?? BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          autofocus: autofocus,
          borderRadius: radius,
          child: Container(
            height: height,
            padding: EdgeInsets.symmetric(horizontal: dense ? 16 : 22),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 8,
              children: [
                if (icon != null) Icon(icon, size: dense ? 16 : 18, color: fg),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: dense ? 14 : 16,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 圆形图标按钮：深色黑 40% 圆底 + 白图标（顶部圆形图标组形态），
/// 浅色米黄玻璃圆底。直径默认 48，[onTap] 接真实动作。
class CircleAction extends StatelessWidget {
  const CircleAction({
    super.key,
    required this.icon,
    this.onTap,
    this.badge,
    this.size = 48,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String? badge;
  final double size;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    return Material(
      color: dark ? V3.circleButton : skin.chipFill,
      shape: CircleBorder(
        side: BorderSide(color: dark ? V3.glassCardBorder : skin.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(
                icon,
                size: 20,
                color: dark ? V3.textPrimary : skin.primaryText,
              ),
              if (badge != null)
                Positioned(
                  right: size * 0.16,
                  top: size * 0.16,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: dark ? V3.pillWhite : skin.primaryText,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      badge!,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: dark ? V3.onPillWhite : skin.background,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单选胶囊（分类 / 筛选 / 线路）：选中白底黑字，未选玻璃底白字，
/// 浅色反色。点击接真实 [onTap] 切换选中项；焦点环由外层 FocusRing 画。
class GlassChip extends StatelessWidget {
  const GlassChip({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.television = false,
    this.showCheck = false,
  });
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final bool television;
  final bool showCheck;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final bg = selected
        ? (dark ? V3.pillWhite : skin.primaryText)
        : (dark ? V3.glassCard : skin.chipFill);
    final fg = selected
        ? (dark ? V3.onPillWhite : skin.background)
        : (dark ? V3.textSecondary : skin.chipText);
    final chip = AnimatedContainer(
      duration: V3.short,
      curve: V3.ease,
      padding: EdgeInsets.symmetric(
        horizontal: television ? 16 : 18,
        vertical: television ? 8 : 9,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: selected
            ? null
            : Border.all(color: dark ? V3.glassCardBorder : skin.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected && showCheck) ...[
            Icon(Icons.check_rounded, size: television ? 16 : 14, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: television ? V3.fontChipTv : 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: fg,
            ),
          ),
        ],
      ),
    );
    return Semantics(
      label: label,
      selected: selected,
      button: onTap != null,
      excludeSemantics: true,
      child: onTap == null
          ? chip
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onTap,
                child: chip,
              ),
            ),
    );
  }
}
