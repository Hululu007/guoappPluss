import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_skin.dart';
import '../theme/glass_surface.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';

/// 短剧之家风格（Jordan 定版）：深色走暖黑玻璃令牌（白 12% 玻璃卡、
/// 细描边、白胶囊、开关绿），浅色经典皮肤保留米黄底但几何与控件形态一致。
bool glassDarkOf(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// 设置行彩色圆图标色板（iOS 式分类色，只给行首图标，不给功能按钮上色）。
const settingsIconPalette = <Color>[
  Color(0xFFFF9500), // 橙
  Color(0xFF0A84FF), // 蓝
  Color(0xFF30D158), // 绿
  Color(0xFFBF5AF2), // 紫
  Color(0xFFFF375F), // 粉红
  Color(0xFF64D2FF), // 青
  Color(0xFF5E5CE6), // 靛
  Color(0xFFFFD60A), // 黄
  Color(0xFFAC8E68), // 棕
  Color(0xFF8E8E93), // 灰
];

/// 按标题稳定取色：同一行每次打开颜色一致，相邻行靠标题差异错开。
Color settingsIconColor(String title) =>
    settingsIconPalette[title.hashCode.abs() % settingsIconPalette.length];

/// 按标题关键词给设置行配图标；未命中用通用调节图标。
/// 标题已翻译成英文时关键词不命中，仍有彩色圆图标，只是图形通用。
IconData settingsIconFor(String title) {
  const rules = <(List<String>, IconData)>[
    (['弹幕'], Icons.subtitles_rounded),
    (['下载', '导出'], Icons.download_rounded),
    (['备份', '恢复'], Icons.backup_rounded),
    (['红果'], Icons.favorite_rounded),
    (['语言', '翻译'], Icons.translate_rounded),
    (['主题', '外观', '色板', '取色', '纯黑', '界面'], Icons.palette_rounded),
    (['倍速', '速度'], Icons.speed_rounded),
    (['清晰度', '画质', '渲染', '解码', '内核'], Icons.high_quality_rounded),
    (['音量', '音频', '听'], Icons.volume_up_rounded),
    (['缓存', '存储', '目录', '空间'], Icons.folder_rounded),
    (['代理', '网络', '连接', '站源'], Icons.language_rounded),
    (['通知', '提醒'], Icons.notifications_rounded),
    (['更新', '版本'], Icons.system_update_rounded),
    (['账号', '用户', '登录', '密码'], Icons.manage_accounts_rounded),
    (['键盘', '键位', '老板键', '鼠标'], Icons.keyboard_rounded),
    (['手势', '滑动', '双击', '长按'], Icons.touch_app_rounded),
    (['小窗', '画中画', '窗口', '置顶', '贴边'], Icons.picture_in_picture_alt_rounded),
    (['后台', '锁屏', '继续播放'], Icons.play_circle_outline_rounded),
    (['跳过', '片头', '片尾'], Icons.skip_next_rounded),
    (['广告'], Icons.block_rounded),
    (['统计', '日记', '日志', '诊断'], Icons.receipt_long_rounded),
    (['删除', '清理'], Icons.delete_outline_rounded),
    (['时间', '时钟', '网速'], Icons.schedule_rounded),
    (['横屏', '竖屏', '全屏', '状态栏'], Icons.screen_rotation_rounded),
    (['追剧', '收藏'], Icons.bookmark_rounded),
    (['历史', '记录'], Icons.history_rounded),
    (['搜索'], Icons.search_rounded),
    (['模糊', '封面', '海报'], Icons.visibility_off_rounded),
    (['音乐', '歌'], Icons.music_note_rounded),
    (['播放', '连播', '预开'], Icons.play_arrow_rounded),
  ];
  for (final (keywords, icon) in rules) {
    if (keywords.any(title.contains)) return icon;
  }
  return Icons.tune_rounded;
}

/// 行首彩色圆图标：直径 34（参考图 920px/2.6≈35），白图标。
class SettingsIconBadge extends StatelessWidget {
  const SettingsIconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 34,
  });
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    child: Icon(icon, size: size * 0.53, color: Colors.white),
  );
}

/// 分组玻璃卡片：圆角 24、白 12% 玻璃、细描边（深色）；浅色为米白卡。
/// 全站设置、统计、下载等信息面板的统一容器。
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.padding});
  final List<Widget> children;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    // 毛玻璃写死，两套主题共用同一套玻璃卡值。
    return GlassSurface(
      radius: V3.radiusCard,
      color: dark ? V3.glassCard : skin.card,
      borderColor: dark ? V3.glassCardBorder : skin.border,
      blur: 0,
      child: Material(
        color: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(V3.radiusCard),
        ),
        child: Padding(
          padding: padding ?? EdgeInsets.zero,
          child: Column(children: children),
        ),
      ),
    );
  }
}

/// 玻璃主题覆盖：套在设置/发现页子树上，让子树里的原生控件
/// （FilledButton/TextButton/Switch/SegmentedButton/TextField/Slider/
/// 对话框/底栏面板）统一成白胶囊 + 玻璃 + 开关绿，不逐个改按钮。
/// 只改样式不改行为，所有控件回调原样保留。
ThemeData glassOverlayTheme(BuildContext context) {
  final theme = Theme.of(context);
  final skin = appSkinOf(context);
  final dark = theme.brightness == Brightness.dark;
  final primaryText = dark ? V3.textPrimary : skin.primaryText;
  final secondaryText = dark ? V3.textSecondary : skin.secondaryText;
  final tertiaryText = dark ? V3.textTertiary : skin.tertiaryText;
  // 主按钮/选中态毛玻璃：深色白玻璃黑字，浅色黑玻璃白字，
  // 高不透明半透明保证可读（GlassButtonTokens 写死口径）。
  final brightness = dark ? Brightness.dark : Brightness.light;
  final pillBg = GlassButtonTokens.primaryFill(brightness);
  final pillFg = GlassButtonTokens.primaryForeground(brightness);
  // 控件填充/描边走写死毛玻璃值（两套主题共用）。
  final glassFill = dark ? V3.glassCard : skin.chipFill.withValues(alpha: 0.62);
  final glassBorder = dark ? V3.glassCardBorder : skin.border;
  final divider = dark ? Colors.white.withValues(alpha: 0.08) : skin.divider;
  const stadium = StadiumBorder();
  ButtonStyle pillStyle(Color bg, Color fg, {BorderSide? side}) => ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.disabled)
          ? bg.withValues(alpha: 0.4)
          : bg,
    ),
    foregroundColor: WidgetStatePropertyAll(fg),
    overlayColor: WidgetStatePropertyAll(fg.withValues(alpha: 0.08)),
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? GlassButtonTokens.focusedSide(brightness)
          : side ?? GlassButtonTokens.side(brightness, primary: true),
    ),
    shape: const WidgetStatePropertyAll(stadium),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: V3.mediumButtonPaddingH),
    ),
    minimumSize: const WidgetStatePropertyAll(Size(0, V3.mediumButtonHeight)),
    textStyle: const WidgetStatePropertyAll(
      TextStyle(fontSize: V3.fontMediumButton, fontWeight: FontWeight.w600),
    ),
  );
  OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: color, width: width),
      );
  return theme.copyWith(
    dividerTheme: DividerThemeData(color: divider, space: 1, thickness: 1),
    filledButtonTheme: FilledButtonThemeData(style: pillStyle(pillBg, pillFg)),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(primaryText),
        overlayColor: WidgetStatePropertyAll(
          primaryText.withValues(alpha: 0.08),
        ),
        shape: const WidgetStatePropertyAll(stadium),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: V3.mediumButtonPaddingH),
        ),
        minimumSize: const WidgetStatePropertyAll(
          Size(0, V3.mediumButtonHeight),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: V3.fontMediumButton, fontWeight: FontWeight.w600),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: pillStyle(
        glassFill,
        primaryText,
        side: BorderSide(color: glassBorder),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? pillBg : glassFill,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? pillFg : secondaryText,
        ),
        side: WidgetStatePropertyAll(BorderSide(color: glassBorder)),
        shape: const WidgetStatePropertyAll(stadium),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(
            horizontal: V3.chipPaddingH,
            vertical: V3.chipPaddingV,
          ),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, V3.chipHeight)),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: V3.fontChip, fontWeight: FontWeight.w600),
        ),
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? V3.switchOn
            : dark
            ? Colors.white.withValues(alpha: 0.24)
            : Colors.black.withValues(alpha: 0.16),
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? pillBg : Colors.transparent,
      ),
      checkColor: WidgetStatePropertyAll(pillFg),
      side: BorderSide(color: glassBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    radioTheme: RadioThemeData(fillColor: WidgetStatePropertyAll(primaryText)),
    chipTheme: theme.chipTheme.copyWith(
      backgroundColor: glassFill,
      selectedColor: pillBg,
      labelStyle: TextStyle(
        color: secondaryText,
        fontSize: V3.fontChip,
        fontWeight: FontWeight.w600,
      ),
      secondaryLabelStyle: TextStyle(
        color: pillFg,
        fontSize: V3.fontChip,
        fontWeight: FontWeight.w600,
      ),
      side: BorderSide(color: glassBorder),
      shape: stadium,
      showCheckmark: false,
    ),
    sliderTheme: theme.sliderTheme.copyWith(
      activeTrackColor: primaryText,
      inactiveTrackColor: primaryText.withValues(alpha: 0.24),
      thumbColor: Colors.white,
      overlayColor: primaryText.withValues(alpha: 0.12),
      valueIndicatorColor: pillBg,
      valueIndicatorTextStyle: TextStyle(
        color: pillFg,
        fontWeight: FontWeight.w700,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: primaryText,
      linearTrackColor: primaryText.withValues(alpha: 0.16),
      circularTrackColor: primaryText.withValues(alpha: 0.16),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: glassFill,
      hintStyle: TextStyle(color: tertiaryText),
      labelStyle: TextStyle(color: secondaryText),
      floatingLabelStyle: TextStyle(color: secondaryText),
      helperStyle: TextStyle(color: tertiaryText, fontSize: 12),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: inputBorder(glassBorder),
      enabledBorder: inputBorder(glassBorder),
      focusedBorder: inputBorder(primaryText, 1.5),
      disabledBorder: inputBorder(glassBorder.withValues(alpha: 0.5)),
    ),
    listTileTheme: theme.listTileTheme.copyWith(
      iconColor: secondaryText,
      textColor: primaryText,
      titleTextStyle: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: primaryText,
      ),
      subtitleTextStyle: TextStyle(
        fontSize: 12,
        height: 1.45,
        color: tertiaryText,
      ),
    ),
    dialogTheme: theme.dialogTheme.copyWith(
      backgroundColor: dark ? V3.bgCard : skin.cardStrong,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(V3.radiusSheet),
        side: BorderSide(color: glassBorder),
      ),
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        color: primaryText,
      ),
      contentTextStyle: TextStyle(
        fontSize: 14,
        height: 1.55,
        color: secondaryText,
      ),
    ),
    bottomSheetTheme: theme.bottomSheetTheme.copyWith(
      backgroundColor: dark ? V3.bgCard : skin.cardStrong,
      modalBackgroundColor: dark ? V3.bgCard : skin.cardStrong,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(V3.radiusSheet),
        ),
        side: BorderSide(color: glassBorder),
      ),
    ),
    snackBarTheme: theme.snackBarTheme.copyWith(
      backgroundColor: dark ? V3.bgTertiary : skin.cardStrong,
      contentTextStyle: TextStyle(fontSize: 14, color: primaryText),
      actionTextColor: primaryText,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: glassBorder),
      ),
    ),
  );
}

/// 设置行右侧长 value 的封顶宽：手机窄行保持 220 不回归；行越宽
/// （TV/PC 详情栏、平板）或系统字号越大封顶越宽，但不吃掉标题的
/// 最小空间（内边距 28 + 图标 34 + 间距 14 + 箭头 22 + 标题 72），
/// 也不无限放宽。窄行放大字号时仍封顶 220，避免 trailing 占满整行
/// 触发 ListTile 布局断言。
double settingsValueMaxWidth({
  required double tileWidth,
  required double textScaleFactor,
}) {
  final scaled = 220 * textScaleFactor.clamp(1.0, 1.5);
  final byWidth = tileWidth * 0.45;
  final cap = math.max(scaled, byWidth).clamp(220.0, 440.0);
  return math.min(cap, math.max(220.0, tileWidth - 170));
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.value,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.busy = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;

  /// 分类色只给设置行左侧图标；不传按标题稳定取色。
  final Color? iconColor;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  /// 忙碌轴（残留 P1）：与真禁用分开。busy 时置灰、拦动作，
  /// 但保持可聚焦——此前 enabled:!busy 按 OK 后节点被禁用、
  /// 焦点掉回 scope，忙碌结束也不还焦，遥控像失联。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final primaryText = dark ? V3.textPrimary : skin.primaryText;
    final tertiaryText = dark ? V3.textTertiary : skin.tertiaryText;
    // value 封顶随实际行宽与系统字号缩放（TV/PC 宽行、大字号放宽，
    // 手机窄行保持 220）；行宽无界时按窄行处理。
    final textScaleFactor = MediaQuery.textScalerOf(context).scale(14) / 14;
    return TileFocus(
      builder: (focusNode) => LayoutBuilder(
        builder: (context, constraints) => ListTile(
          focusNode: focusNode,
          minTileHeight: subtitle == null ? 56 : 68,
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          horizontalTitleGap: 14,
          leading: SettingsIconBadge(
            icon: icon ?? settingsIconFor(title),
            color: iconColor ?? settingsIconColor(title),
          ),
          title: Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: enabled && !busy ? primaryText : tertiaryText,
            ),
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: tertiaryText,
                  ),
                ),
          trailing:
              trailing ??
              (value == null && onTap == null
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        if (value case final value?)
                          // 长 value（如平台串）不设上限会占满整行宽
                          // 触发 ListTile 布局断言；封顶省略，封顶宽
                          // 随行宽/字号缩放（见 settingsValueMaxWidth）。
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: settingsValueMaxWidth(
                                tileWidth: constraints.maxWidth.isFinite
                                    ? constraints.maxWidth
                                    : 0,
                                textScaleFactor: textScaleFactor,
                              ),
                            ),
                            child: Text(
                              value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontSize: 14,
                                color: tertiaryText,
                              ),
                            ),
                          ),
                        if (onTap != null)
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: tertiaryText,
                          ),
                      ],
                    )),
          // busy 时 onTap 换 guard noop 保焦防重入；真禁用
          // （无权限等）仍 enabled:false 跳过遍历。
          onTap: busy ? () {} : onTap,
          enabled: enabled,
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.action,
    this.onAction,
    this.padding = const EdgeInsets.fromLTRB(20, 20, 8, 8),
  });
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: dark ? V3.textTertiary : skin.tertiaryText,
                ),
              ),
            ),
          ),
          if (action != null)
            FocusRing(
              radius: 999,
              child: TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(
                  foregroundColor: dark ? V3.textPrimary : skin.primaryText,
                  backgroundColor: dark ? V3.glassCard : skin.chipFill,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: V3.chipPaddingH,
                  ),
                  minimumSize: const Size(0, V3.chipHeight),
                  textStyle: const TextStyle(
                    fontSize: V3.fontChip,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: Text(action!),
              ),
            ),
        ],
      ),
    );
  }
}
