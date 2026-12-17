import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/glass_surface.dart';

/// V3 设计规范 Token 层（Jordan 定版 2026-12-10）：复刻短剧之家风格。
/// 暖黑氛围底（封面模糊氛围色压暗）、白色大胶囊主按钮、玻璃分组卡片、
/// 顶部圆形图标组、全幅 Hero 居中标题、底部悬浮深色胶囊栏+搜索圆钮。
/// 参考 reference-tangsanguo 49 张截图；功能保留糖果全部入口。
/// 分层对齐 ArcaneTV 的令牌思路（NtColors/TvTypography/NtSpace/NtRadius/
/// NtOpacity/MotionTokens）：颜色、字号、间距、圆角、透明度、动效全部
/// 收在这里，组件只取令牌不写死数值；数值与配色为糖果自有。
/// 不再跟随浅色/色板开关。
/// 任何 V3 组件只能从这里取色、取圆角、取间距，不允许在组件里写死数值。
abstract final class V3 {
  // ---- 颜色 ----
  static const bgPrimary = Color(0xFF17120F); // 暖黑氛围底
  static const bgCard = Color(0xFF241D19); // 玻璃卡片面（暖灰）
  static const bgSecondary = bgCard;
  static const bgTertiary = Color(0xFF322922);
  static const glass = Color(0xB3241D19); // 毛玻璃浮层：暖灰 70% + 模糊
  static const textPrimary = Color(0xFFFFFFFF);
  static const textSecondary = Color(0xFFD8D2CC);
  static const textTertiary = Color(0xFFA79E96);
  static const accentStart = Color(0xFF8B5CF6);
  static const accentEnd = Color(0xFF3B82F6);
  static const accentSolid = Color(0xFF8B5CF6);
  static const borderDefault = Color(0xFF3A322B);
  static const borderFocus = Color(0xFFFFFFFF);
  static const rating = Color(0xFFF5B544);
  static const warning = Color(0xFFE8A33D); // 口径行/部分失败提示
  static const rankGold = Color(0xFFF5C544);
  static const rankSilver = Color(0xFFD8DCE2);
  static const rankBronze = Color(0xFFE08A4C);
  static const metricExpect = Color(0xFFFF8A3D); // 预约/期待指标
  static const metricSocial = Color(0xFFD7A461); // 分享/收藏/点赞指标
  // ---- 短剧之家标志件 ----
  // 主按钮/选中胶囊：白玻璃（88% 半透明，与 GlassButtonTokens.primaryFill
  // 深色同值）；列表内选中小胶囊只用此填充模拟毛玻璃，不挂实时模糊。
  static const pillWhite = Color(0xE0FFFFFF);
  static const onPillWhite = Color(0xFF111111); // 白胶囊上黑字
  static const glassCard = Color(0x17FFFFFF); // 分组卡片：白 9% 玻璃（参考图实测）
  static const glassCardBorder = Color(0x1AFFFFFF); // 卡片细描边 白 10%
  static const circleButton = Color(0x66000000); // 顶部圆形图标钮：黑 40%
  static const switchOn = Color(0xFF34C759); // 开关绿
  static const ambientWarm = Color(0xFF2A1D16); // 氛围渐变暖端

  /// 毛玻璃背景模糊强度（sigma）。低端机卡顿可下调。
  static const glassBlur = 18.0;

  /// 主渐变：紫→蓝 135°（左上→右下），主按钮/进度条/选中态统一用。
  static const accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accentStart, accentEnd],
  );

  /// 柔光：主按钮/选中态的紫色光晕阴影。
  static const glowShadow = [
    BoxShadow(color: Color(0x598B5CF6), blurRadius: 24, offset: Offset(0, 8)),
  ];

  /// 海报 / Hero 底部压暗并融入底色 #111318，不再压到纯黑。
  static const scrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    stops: [0.35, 1],
    colors: [Color(0x0017120F), Color(0xF217120F)],
  );

  // ---- 圆角（海报/卡片/按钮走 Squircle 超椭圆曲线，见 squircle.dart）----
  static const radiusPoster = 16.0;
  static const radiusCard = 24.0;
  static const radiusButton = 999.0; // 白色大胶囊
  static const radiusChip = 999.0;
  static const radiusPill = 999.0;
  static const radiusSheet = 28.0;
  static const radiusHero = 0.0; // 整幅 Hero 不圆角
  static const radiusBadge = 6.0; // 封面角标（集数/NEW/VIP）统一圆角
  static const fontBadge = 10.0; // 封面角标字号

  // ---- 间距（基准 4dp）----
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;

  // ---- 动效 ----
  static const short = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const long = Duration(milliseconds: 350);
  static const ease = Curves.easeOutCubic;

  /// 焦点放大与描边（TV 遥控）：放大倍率、描边宽、光晕透明度。
  static const focusScale = 1.05;
  static const focusStroke = 2.0;
  static const focusGlowAlpha = 0.45;

  // ---- 透明度（NtOpacity 对应层）----
  static const opacityGlass = 0.72;
  static const opacityChipIdle = 0.08;
  static const opacityChipBorder = 0.16;
  static const opacityBadge = 0.42;
  static const opacityBorder = 0.10;

  /// Hero 背景随焦点切换时的压暗强度：保证前景文字可读，
  /// 又能透出剧照氛围（ArcaneTV Backdrop+Gradient 思路）。
  static const backdropScrimAlpha = 0.68;
  static const backdropFade = Duration(milliseconds: 450);

  // ---- 字号（TvTypography 对应层，基准值，TV/窗口再乘 textScale）----
  static const fontDisplay = 28.0;
  static const fontTabTitle = 24.0; // 底栏根页标题（追剧/最近观看）
  static const fontHeroTitle = 29.0;
  static const fontHeroTitleTv = 48.0;
  static const fontRailTitle = 20.0;
  static const fontRailTitleTv = 25.0;
  static const fontCardTitle = 15.0;
  static const fontCardSub = 12.0;
  static const fontCardSubTv = 13.0;
  // 卡片文字行高/间距（首页 _PosterCard 基准，网格 DramaTile 共用，防分叉）
  static const cardTitleLineHeight = 1.28;
  static const cardSubLineHeight = 1.28;
  static const coverCaptionGap = 8.0;
  static const cardTitleSubGap = 2.0;
  static const headerCircleSize = 36.0;
  static const fontChip = 12.0;
  static const fontChipTv = 14.0;
  static const fontCaption = 12.0;
  // UI 收敛小步（2026-12-16）：常用字号/圆角先收令牌，数值与定版一致，
  // 各页逐步替换硬编码，不改视觉。
  static const fontBody = 14.0;
  static const fontBodySmall = 13.0;
  static const fontTitle = 20.0;
  static const radiusSmall = 12.0;
  static const radiusMedium = 16.0;

  // ---- 板块间距 ----
  static const railGap = 14.0;
  static const cardGap = 11.0;
  static const cardGapTv = 18.0;
  static const sectionGap = 26.0;

  // ---- 胶囊 Chip（片源/清晰度/分类）----
  // 全站唯一胶囊尺寸（2026-12-12 整体调小一档）：首页分类、排行榜、
  // 分类页、站源弹窗、最近观看、追剧、线路、筛选全部同高同字号，
  // 不再各写一套。手机高 30 / 字 12 / 内边距 13/6 / 间距 8，
  // TV 高 34 / 字 14 / 内边距 16/7 / 间距 10。
  static const chipHeight = 30.0;
  static const chipHeightTv = 34.0;
  static const chipRowHeight = 34.0;
  static const chipRowHeightTv = 38.0;
  static const chipPaddingH = 13.0;
  static const chipPaddingV = 6.0;
  static const chipGap = 8.0;
  static const chipPaddingHTv = 16.0;
  static const chipPaddingVTv = 7.0;
  static const chipGapTv = 10.0;

  // ---- 按钮（与胶囊同批调小一档）----
  // 主胶囊高 46 / 字 15；中按钮（Filled/Outlined/Text）高 40 / 字 14；
  // 小胶囊即上面的 chip 尺寸。顶栏圆钮直径见 headerCircleSize（36）。
  static const buttonHeight = 46.0;
  static const fontButton = 15.0;
  static const buttonPaddingH = 20.0;
  static const mediumButtonHeight = 40.0;
  static const fontMediumButton = 14.0;
  static const mediumButtonPaddingH = 18.0;

  /// TV/PC 观看距离远，字号整体放大一档。
  static double textScale(FormFactor form) => switch (form) {
    FormFactor.television || FormFactor.window => 1.15,
    _ => 1.0,
  };

  /// 页面左右边距。
  static double pageInset(FormFactor form) => switch (form) {
    FormFactor.phone => lg, // 参考图边距≈16dp
    FormFactor.pad => xxl,
    FormFactor.television => 40,
    FormFactor.window => xxl,
  };

  static TextStyle display(BuildContext context) => TextStyle(
    fontSize: 28 * textScale(AppScope.formFactorOf(context)),
    fontWeight: FontWeight.w800,
    letterSpacing: -0.8,
    height: 1.2,
    color: textPrimary,
  );

  static TextStyle titleLg(BuildContext context) => TextStyle(
    fontSize: 20 * textScale(AppScope.formFactorOf(context)),
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    color: textPrimary,
  );

  static TextStyle titleMd(BuildContext context) => TextStyle(
    fontSize: 15 * textScale(AppScope.formFactorOf(context)),
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: textPrimary,
  );

  static TextStyle bodyLg(BuildContext context) => TextStyle(
    fontSize: 14 * textScale(AppScope.formFactorOf(context)),
    height: 1.5,
    color: textSecondary,
  );

  static TextStyle bodyMd(BuildContext context) => TextStyle(
    fontSize: 14 * textScale(AppScope.formFactorOf(context)),
    height: 1.45,
    color: textSecondary,
  );

  static TextStyle caption(BuildContext context) => TextStyle(
    fontSize: 12 * textScale(AppScope.formFactorOf(context)),
    height: 1.35,
    color: textTertiary,
  );

  /// V3 模式固定的深色 ColorScheme，不参与浅色/色板/纯黑开关。
  static ColorScheme scheme() =>
      ColorScheme.fromSeed(
        seedColor: accentSolid,
        brightness: Brightness.dark,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      ).copyWith(
        primary: accentSolid,
        onPrimary: Colors.white,
        primaryContainer: accentSolid,
        onPrimaryContainer: Colors.white,
        secondary: accentEnd,
        onSecondary: Colors.white,
        secondaryContainer: bgTertiary,
        onSecondaryContainer: textSecondary,
        surface: bgPrimary,
        surfaceDim: bgPrimary,
        surfaceBright: bgSecondary,
        surfaceContainerLowest: bgPrimary,
        surfaceContainerLow: bgSecondary,
        surfaceContainer: bgSecondary,
        surfaceContainerHigh: bgTertiary,
        surfaceContainerHighest: bgTertiary,
        onSurface: textPrimary,
        onSurfaceVariant: textSecondary,
        outline: textTertiary,
        outlineVariant: borderDefault,
        surfaceTint: Colors.transparent,
      );
}

/// V3 毛玻璃容器：背景模糊 + 半透明表面 + 细描边。
/// 规范 `surface/glass`：控制条、浮层、Tab、悬浮按钮统一走这里，
/// 不再各处手写半透明色（145 版只有半透明、没有真模糊）。
class V3Glass extends StatelessWidget {
  const V3Glass({
    super.key,
    required this.child,
    this.radius = 20,
    this.color,
    this.borderColor,
    this.blur = V3.glassBlur,
  });

  final Widget child;
  final double radius;

  /// 表面色，默认 [V3.glass]（72% 不透明）。
  final Color? color;
  final Color? borderColor;
  final double blur;

  @override
  Widget build(BuildContext context) {
    // 毛玻璃写死：暖灰半透明 + 细描边 + 模糊，两套主题共用。
    // blur<=0 不挂 BackdropFilter：列表/卡片上的小件只用填充底，
    // 避免实时模糊拖累滚动与转场（性能克制）。
    return GlassSurface(
      radius: radius,
      color: color ?? V3.glass,
      borderColor:
          borderColor ?? Colors.white.withValues(alpha: V3.opacityBorder),
      blur: blur,
      child: child,
    );
  }
}
