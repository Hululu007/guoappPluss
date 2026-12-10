import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../v3/squircle.dart';

/// 毛玻璃表面（写死，Jordan 定版）：半透明填充 + 细描边 + 背景模糊，
/// 卡片、浮层、控制胶囊统一走这里。双主题共用同一套毛玻璃，
/// 只是调用方传入的填充/描边色随主题不同。
/// [blur] 为 0 时只用半透明底、不挂实时模糊（列表小件性能克制）。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 20,
    this.color,
    this.borderColor,
    this.blur = 18,
  });

  final Widget child;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final shape = SquircleBorder(
      radius: radius,
      side: BorderSide(
        color:
            borderColor ??
            (dark ? Colors.white : Colors.black).withValues(alpha: 0.10),
      ),
    );
    Widget box = DecoratedBox(
      decoration: ShapeDecoration(
        color:
            color ??
            scheme.surfaceContainerLow.withValues(alpha: dark ? 0.72 : 0.62),
        shape: shape,
      ),
      child: child,
    );
    if (blur > 0) {
      box = SquircleClip(
        radius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: box,
        ),
      );
    } else {
      box = SquircleClip(radius: radius, child: box);
    }
    return box;
  }
}

/// 按钮毛玻璃令牌（写死，Jordan 定版）：主要/胶囊/图标按钮表面统一
/// 半透明填充 + 细描边，形状保持各按钮现有形态（胶囊仍胶囊、圆钮仍
/// 圆钮，不改形状）。真背景模糊只给少量浮层/顶栏/播放器按钮
/// （[GlassBackdrop]），列表内大量小按钮只用填充+描边模拟，避免逐个
/// BackdropFilter 拖累滚动。双主题同一套口径，仅明暗取值不同。
abstract final class GlassButtonTokens {
  /// 背景模糊强度（sigma），与 [GlassSurface] 默认值同档略收。
  static const blur = 16.0;

  /// 主按钮填充：高不透明半透明，保证压在剧照上文字仍可读，
  /// 同时透出背景氛围（深色白玻璃、浅色黑玻璃）。
  static Color primaryFill(Brightness brightness) =>
      brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.88)
      : Colors.black.withValues(alpha: 0.84);

  static Color primaryForeground(Brightness brightness) =>
      brightness == Brightness.dark ? const Color(0xFF111111) : Colors.white;

  static Color primaryBorder(Brightness brightness) =>
      brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.45)
      : Colors.black.withValues(alpha: 0.30);

  /// 次级/胶囊/图标按钮填充：低不透明玻璃。浅色用黑 5% 而非白玻璃，
  /// 保证压在深色视频上的白图标（播放器）与浅底上的深图标都可读。
  static Color fill(Brightness brightness) => brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.10)
      : Colors.black.withValues(alpha: 0.05);

  static Color border(Brightness brightness) => brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.16)
      : Colors.black.withValues(alpha: 0.10);

  static Color foreground(Brightness brightness) =>
      brightness == Brightness.dark ? Colors.white : const Color(0xFF1C1C1E);

  /// TV/键盘焦点描边：加宽加亮，焦点态在玻璃面上仍清晰可见。
  static BorderSide side(Brightness brightness, {bool primary = false}) =>
      BorderSide(
        color: primary ? primaryBorder(brightness) : border(brightness),
      );

  static BorderSide focusedSide(
    Brightness brightness, {
    bool primary = false,
  }) => BorderSide(
    color: brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.85)
        : Colors.black.withValues(alpha: 0.70),
    width: 2,
  );
}

/// 毛玻璃按钮样式：半透明填充 + 细描边 + 焦点加亮描边。
/// [shape]/[padding]/[minimumSize] 不传则保留 Material 默认形态与尺寸，
/// 不破坏现有布局；调用方显式样式仍可覆盖。
ButtonStyle glassButtonStyle({
  required Brightness brightness,
  bool primary = false,
  OutlinedBorder? shape,
  EdgeInsetsGeometry? padding,
  Size? minimumSize,
  TextStyle? textStyle,
}) {
  final fill = primary
      ? GlassButtonTokens.primaryFill(brightness)
      : GlassButtonTokens.fill(brightness);
  final foreground = primary
      ? GlassButtonTokens.primaryForeground(brightness)
      : GlassButtonTokens.foreground(brightness);
  return ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.disabled)
          ? fill.withValues(alpha: fill.a * 0.45)
          : fill,
    ),
    foregroundColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.disabled)
          ? foreground.withValues(alpha: 0.40)
          : foreground,
    ),
    overlayColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? foreground.withValues(alpha: 0.14)
          : foreground.withValues(alpha: 0.08),
    ),
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? GlassButtonTokens.focusedSide(brightness, primary: primary)
          : GlassButtonTokens.side(brightness, primary: primary),
    ),
    shape: shape == null ? null : WidgetStatePropertyAll(shape),
    padding: padding == null ? null : WidgetStatePropertyAll(padding),
    minimumSize: minimumSize == null
        ? null
        : WidgetStatePropertyAll(minimumSize),
    textStyle: textStyle == null ? null : WidgetStatePropertyAll(textStyle),
    elevation: const WidgetStatePropertyAll(0),
    shadowColor: const WidgetStatePropertyAll(Colors.transparent),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
  );
}

/// 真毛玻璃背景模糊包装：只给少量浮层/顶栏/底栏/播放器按钮用。
/// [radius] 与按钮现有圆角一致（胶囊传大值、圆钮传直径一半），
/// 不改变按钮形状与尺寸；列表内小按钮不要用这个。
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child, this.radius = 999});

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: BackdropFilter(
      filter: ImageFilter.blur(
        sigmaX: GlassButtonTokens.blur,
        sigmaY: GlassButtonTokens.blur,
      ),
      child: child,
    ),
  );
}
