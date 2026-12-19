import 'package:flutter/material.dart';

import '../theme/app_skin.dart';
import '../theme/glass_surface.dart';
import '../v3/v3_tokens.dart';
import 'group_card.dart';

enum PillStyle {
  /// 毛玻璃主胶囊：深色白玻璃黑字 / 浅色黑玻璃白字（播放 / 登录）。
  primary,

  /// 毛玻璃描边胶囊：并列的次要动作（详情 / 取消）。
  secondary,

  /// 毛玻璃小胶囊：分段控件、筛选胶囊的未选态（只模拟不真模糊）。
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
    this.focusNode,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final PillStyle style;

  /// 小胶囊与分类胶囊同尺寸（高 30 / 字 12），用于筛选/分段；
  /// 默认主胶囊高 46 / 字 15。
  final bool dense;
  final bool expand;
  final bool autofocus;

  /// 外层显式焦点链（TV 页脚重试钮等）指定落点；不传走 InkWell 自带节点。
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final height = dense ? V3.chipHeight : V3.buttonHeight;
    final brightness = dark ? Brightness.dark : Brightness.light;
    final (
      Color background,
      Color foreground,
      BorderSide? side,
    ) = switch (style) {
      PillStyle.primary => (
        GlassButtonTokens.primaryFill(brightness),
        GlassButtonTokens.primaryForeground(brightness),
        GlassButtonTokens.side(brightness, primary: true),
      ),
      PillStyle.secondary =>
        dark
            ? (
                V3.glassCard,
                V3.textPrimary,
                const BorderSide(color: V3.glassCardBorder),
              )
            : (
                skin.chipFill.withValues(alpha: 0.62),
                skin.primaryText,
                BorderSide(color: skin.border),
              ),
      PillStyle.chip =>
        dark
            ? (
                V3.glassCard,
                V3.textSecondary,
                const BorderSide(color: V3.glassCardBorder),
              )
            : (
                skin.chipFill.withValues(alpha: 0.62),
                skin.chipText,
                BorderSide(color: skin.border),
              ),
    };
    final enabled = onPressed != null;
    final fg = enabled ? foreground : foreground.withValues(alpha: 0.4);
    final radius = BorderRadius.circular(999);
    final button = Opacity(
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
          focusNode: focusNode,
          autofocus: autofocus,
          focusColor: foreground.withValues(alpha: 0.14),
          hoverColor: foreground.withValues(alpha: 0.08),
          borderRadius: radius,
          child: Container(
            height: height,
            padding: EdgeInsets.symmetric(
              horizontal: dense ? V3.chipPaddingH : V3.buttonPaddingH,
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: dense ? 6 : 8,
              children: [
                if (icon != null) Icon(icon, size: dense ? 14 : 17, color: fg),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: dense ? V3.fontChip : V3.fontButton,
                      fontWeight: dense ? FontWeight.w600 : FontWeight.w700,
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
    // 大胶囊多在浮层/Hero 上，少量真模糊；dense 小胶囊在列表里只模拟。
    return dense ? button : GlassBackdrop(child: button);
  }
}

/// 圆形图标按钮：深色黑 40% 圆底 + 白图标（顶部圆形图标组形态），
/// 浅色米黄玻璃圆底。直径默认与首页顶栏圆钮一致（36），[onTap] 接真实动作。
class CircleAction extends StatelessWidget {
  const CircleAction({
    super.key,
    required this.icon,
    this.onTap,
    this.badge,
    this.size = V3.headerCircleSize,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String? badge;
  final double size;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    return GlassBackdrop(
      radius: size / 2,
      child: Material(
        color: dark ? V3.circleButton : skin.chipFill.withValues(alpha: 0.62),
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
                  size: size * 0.5,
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
      ),
    );
  }
}

/// 单选胶囊（分类 / 筛选 / 线路）：选中毛玻璃主胶囊，未选玻璃底，
/// 浅色反色。列表内大量出现，只用半透明填充+描边模拟不真模糊。
/// 点击接真实 [onTap] 切换选中项；焦点环由外层 FocusRing 画。
class GlassChip extends StatelessWidget {
  const GlassChip({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.television = false,
    this.showCheck = false,
    this.focusNode,
  });
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final bool television;
  final bool showCheck;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final brightness = dark ? Brightness.dark : Brightness.light;
    final bg = selected
        ? GlassButtonTokens.primaryFill(brightness)
        : (dark ? V3.glassCard : skin.chipFill.withValues(alpha: 0.62));
    final fg = selected
        ? GlassButtonTokens.primaryForeground(brightness)
        : (dark ? V3.textSecondary : skin.chipText);
    final chip = AnimatedContainer(
      duration: V3.short,
      curve: V3.ease,
      height: television ? V3.chipHeightTv : V3.chipHeight,
      alignment: Alignment.center,
      padding: EdgeInsets.symmetric(
        horizontal: television ? V3.chipPaddingHTv : V3.chipPaddingH,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected
              ? GlassButtonTokens.primaryBorder(brightness)
              : (dark ? V3.glassCardBorder : skin.border),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected && showCheck) ...[
            Icon(Icons.check_rounded, size: television ? 15 : 13, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: television ? V3.fontChipTv : V3.fontChip,
              fontWeight: FontWeight.w600,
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
                focusNode: focusNode,
                borderRadius: BorderRadius.circular(999),
                onTap: onTap,
                child: chip,
              ),
            ),
    );
  }
}
