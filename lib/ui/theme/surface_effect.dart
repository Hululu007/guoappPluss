import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../v3/squircle.dart';

/// 表面特效（Jordan 2026-12-10）：毛玻璃之外的主流风格可切换，
/// 与界面风格（原版/短剧之家风）正交——两个主题共用同一套特效令牌，
/// 只换卡片/浮层/控制胶囊的表面质感，不动布局与配色。
/// 默认毛玻璃，与切换前写死的样子一致。
enum SurfaceEffect {
  glass('glass'),
  neumorphic('neumorphic'),
  clay('clay'),
  flat('flat'),
  outline('outline'),
  aurora('aurora');

  const SurfaceEffect(this.id);
  final String id;

  static SurfaceEffect byId(Object? value) => values.firstWhere(
    (effect) => effect.id == value,
    orElse: () => SurfaceEffect.glass,
  );
}

/// 特效令牌挂在 Theme 上，app.dart 按设置注入，组件只读不写死。
class SurfaceEffectTokens extends ThemeExtension<SurfaceEffectTokens> {
  const SurfaceEffectTokens(this.effect);
  final SurfaceEffect effect;

  @override
  SurfaceEffectTokens copyWith({SurfaceEffect? effect}) =>
      SurfaceEffectTokens(effect ?? this.effect);

  @override
  SurfaceEffectTokens lerp(SurfaceEffectTokens? other, double t) =>
      t < 0.5 ? this : (other ?? this);
}

SurfaceEffect surfaceEffectOf(BuildContext context) =>
    Theme.of(context).extension<SurfaceEffectTokens>()?.effect ??
    SurfaceEffect.glass;

/// 一种特效解析出的表面参数：填充/渐变、描边、模糊、阴影。
class SurfaceStyle {
  const SurfaceStyle({
    this.color,
    this.gradient,
    this.borderColor = Colors.transparent,
    this.borderWidth = 1,
    this.blur = 0,
    this.shadows = const [],
  });

  final Color? color;
  final Gradient? gradient;
  final Color borderColor;
  final double borderWidth;
  final double blur;
  final List<BoxShadow> shadows;
}

/// 按当前主题（深/浅 + 色板）解析特效。
/// [glassColor]/[glassBorderColor] 是毛玻璃档的原有写死值（V3 暖灰等），
/// 保证默认档与切换前一模一样；其余档从 ColorScheme 派生，
/// 原版跟随色板、短剧之家风跟随其固定深色 scheme。
/// [glassBlur] 为调用方原本的模糊强度，0 表示小件只用半透明底（性能克制），
/// 极光档同样尊重这个 0，不给列表小件挂实时模糊。
SurfaceStyle resolveSurfaceStyle(
  BuildContext context, {
  SurfaceEffect? effect,
  Color? glassColor,
  Color? glassBorderColor,
  double glassBlur = 18,
}) {
  final scheme = Theme.of(context).colorScheme;
  final dark = scheme.brightness == Brightness.dark;
  final ink = dark ? Colors.white : Colors.black;
  return switch (effect ?? surfaceEffectOf(context)) {
    SurfaceEffect.glass => SurfaceStyle(
      color:
          glassColor ??
          scheme.surfaceContainerLow.withValues(alpha: dark ? 0.72 : 0.62),
      borderColor: glassBorderColor ?? ink.withValues(alpha: 0.10),
      blur: glassBlur,
    ),
    // 新拟态：与背景同色，靠左上高光 + 右下暗影浮起来，无描边无模糊。
    SurfaceEffect.neumorphic => SurfaceStyle(
      color: scheme.surface,
      shadows: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.55 : 0.14),
          blurRadius: 16,
          offset: const Offset(6, 6),
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: dark ? 0.07 : 0.9),
          blurRadius: 16,
          offset: const Offset(-6, -6),
        ),
      ],
    ),
    // 黏土：实心渐变 + 柔和彩色投影，圆润厚重。
    SurfaceEffect.clay => SurfaceStyle(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [scheme.surfaceContainerHigh, scheme.surfaceContainerLow],
      ),
      borderColor: ink.withValues(alpha: 0.16),
      shadows: [
        BoxShadow(
          color: scheme.primary.withValues(alpha: dark ? 0.22 : 0.16),
          blurRadius: 24,
          offset: const Offset(0, 10),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.35 : 0.10),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ],
    ),
    // 扁平：纯实心，无描边无阴影无模糊，最省性能。
    SurfaceEffect.flat => SurfaceStyle(color: scheme.surfaceContainerLow),
    // 描边：近透明填充 + 明确边框，压在海报/视频上仍留一层底保证可读。
    SurfaceEffect.outline => SurfaceStyle(
      color: scheme.surface.withValues(alpha: dark ? 0.28 : 0.45),
      borderColor: scheme.onSurface.withValues(alpha: 0.42),
      borderWidth: 1.5,
    ),
    // 极光：紫蓝渐变半透明 + 轻模糊 + 光晕。
    SurfaceEffect.aurora => SurfaceStyle(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          scheme.primary.withValues(alpha: dark ? 0.55 : 0.45),
          scheme.secondary.withValues(alpha: dark ? 0.45 : 0.38),
        ],
      ),
      borderColor: Colors.white.withValues(alpha: 0.22),
      blur: glassBlur <= 0 ? 0 : 12,
      shadows: [
        BoxShadow(
          color: scheme.primary.withValues(alpha: 0.35),
          blurRadius: 28,
          offset: const Offset(0, 8),
        ),
      ],
    ),
  };
}

/// 特效表面容器：卡片、浮层、控制胶囊统一走这里，
/// 切换特效时全站表面一起变。阴影画在裁剪外，模糊画在裁剪内。
class EffectSurface extends StatelessWidget {
  const EffectSurface({
    super.key,
    required this.child,
    this.radius = 20,
    this.effect,
    this.glassColor,
    this.glassBorderColor,
    this.glassBlur = 18,
  });

  final Widget child;
  final double radius;

  /// 强制用某种特效渲染（设置页预览用），不传跟随当前设置。
  final SurfaceEffect? effect;
  final Color? glassColor;
  final Color? glassBorderColor;
  final double glassBlur;

  @override
  Widget build(BuildContext context) {
    final style = resolveSurfaceStyle(
      context,
      effect: effect,
      glassColor: glassColor,
      glassBorderColor: glassBorderColor,
      glassBlur: glassBlur,
    );
    final shape = SquircleBorder(
      radius: radius,
      side: BorderSide(color: style.borderColor, width: style.borderWidth),
    );
    Widget box = DecoratedBox(
      decoration: ShapeDecoration(
        color: style.gradient == null ? style.color : null,
        gradient: style.gradient,
        shape: shape,
      ),
      child: child,
    );
    if (style.blur > 0) {
      box = SquircleClip(
        radius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: style.blur, sigmaY: style.blur),
          child: box,
        ),
      );
    } else {
      box = SquircleClip(radius: radius, child: box);
    }
    if (style.shadows.isEmpty) return box;
    return DecoratedBox(
      decoration: ShapeDecoration(shape: shape, shadows: style.shadows),
      child: box,
    );
  }
}
