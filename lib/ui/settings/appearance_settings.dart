import 'package:flutter/material.dart';

import '../../app_flavor.dart';
import '../../app_language.dart';
import '../../content_translation.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../../tmdb.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../theme/surface_effect.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import 'settings_rows.dart';
import 'translation_tile.dart';

Map<String, String> get themeModes => {
  'light': tr('浅色'),
  'dark': tr('深色'),
  'system': tr('跟随系统'),
};

/// 表面特效：两套主题（原版/短剧之家风）共用，只换卡片与浮层质感。
Map<String, String> get surfaceEffectNames => {
  'glass': tr('毛玻璃'),
  'neumorphic': tr('新拟态'),
  'clay': tr('黏土'),
  'flat': tr('扁平'),
  'outline': tr('描边'),
  'aurora': tr('极光'),
};

Map<String, String> get displayModes => {
  'auto': tr('自动识别设备'),
  'television': tr('电视'),
  'phone': tr('手机'),
  'pad': tr('平板'),
  'window': tr('窗口'),
};

Map<String, String> get availableDisplayModes => {
  for (final MapEntry(:key, :value) in displayModes.entries)
    if (desktopPlatform || key != 'window') key: value,
};

String platformDisplayMode(String mode) =>
    mode == 'window' && !desktopPlatform ? 'pad' : mode;

String _languageLabel(String key) =>
    key == 'system' ? tr(appLanguages[key]!) : appLanguages[key]!;

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final systemColorAvailable = AppScope.of(context).systemColorAvailable;
    final following = systemColorAvailable && store.followSystemColor;
    return Column(
      spacing: 12,
      children: [
        GroupCard(
          children: [
            SettingsTile(
              icon: Icons.language_rounded,
              title: tr('语言'),
              value: _languageLabel(store.language),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('语言'),
                  options: {
                    for (final key in appLanguages.keys)
                      key: _languageLabel(key),
                  },
                  selected: store.language,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setLanguage(selection),
                  );
                }
              },
            ),
            if (englishActive && ContentTranslation.supported) ...[
              const Divider(indent: 64, endIndent: 16),
              TranslationTile(store: store),
            ],
            const Divider(indent: 64, endIndent: 16),
            SettingsTile(
              icon: Icons.dark_mode_rounded,
              title: tr('主题模式'),
              value: themeModes[store.themeMode] ?? themeModes['system']!,
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('主题模式'),
                  options: themeModes,
                  selected: store.themeMode,
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setThemeMode(selection),
                  );
                }
              },
            ),
            const Divider(indent: 64, endIndent: 16),
            SettingsTile(
              icon: Icons.dashboard_customize_rounded,
              title: tr('界面风格'),
              subtitle: store.v3Ui ? tr('固定深色，不受主题模式与色板影响') : tr('跟随主题模式与色板'),
              value: store.v3Ui ? tr('短剧之家风') : tr('原版'),
              onTap: () async {
                final selection = await showOptionDialog(
                  context,
                  title: tr('界面风格'),
                  options: {'v3': tr('短剧之家风（深色）'), 'classic': tr('原版（跟随主题模式）')},
                  selected: store.v3Ui ? 'v3' : 'classic',
                );
                if (selection != null && context.mounted) {
                  await saveSetting(
                    context,
                    () => store.setV3Ui(selection == 'v3'),
                  );
                }
              },
            ),
            const Divider(indent: 64, endIndent: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(tr('表面特效'), style: text.titleMedium),
                      Text(
                        tr('卡片与浮层的质感，原版与短剧之家风共用'),
                        style: text.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const effects = SurfaceEffect.values;
                      final columns =
                          constraints.maxWidth >= effects.length * 64
                          ? effects.length
                          : 3;
                      return Wrap(
                        runSpacing: 12,
                        children: [
                          for (final effect in effects)
                            SizedBox(
                              width: constraints.maxWidth / columns,
                              child: _EffectPreview(
                                effect: effect,
                                label: surfaceEffectNames[effect.id]!,
                                selected: store.surfaceEffect == effect.id,
                                onPressed: () => saveSetting(
                                  context,
                                  () => store.setSurfaceEffect(effect.id),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            const Divider(indent: 64, endIndent: 16),
            SwitchTile(
              title: tr('纯黑深色模式'),
              subtitle: tr('深色时背景改为纯黑，适合 OLED 屏幕'),
              value: store.pureBlack,
              onChanged: (value) =>
                  saveSetting(context, () => store.setPureBlack(value)),
            ),
            const Divider(indent: 64, endIndent: 16),
            SwitchTile(
              icon: Icons.color_lens_rounded,
              title: tr('跟随系统取色'),
              subtitle: systemColorAvailable
                  ? tr('Android 12 及以上跟随壁纸，Windows 跟随系统强调色')
                  : tr('本机不支持系统取色，使用预设色板'),
              value: following,
              onChanged: systemColorAvailable
                  ? (value) => saveSetting(
                      context,
                      () => store.setFollowSystemColor(value),
                    )
                  : null,
            ),
            const Divider(indent: 64, endIndent: 16),
            Opacity(
              opacity: following ? 0.45 : 1,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(tr('预设色板'), style: text.titleMedium),
                        Text(
                          following ? tr('关闭「跟随系统取色」后可选') : tr('选一个种子色生成整套配色'),
                          style: text.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        const colors = ThemeColor.values;
                        final columns =
                            constraints.maxWidth >= colors.length * 50
                            ? colors.length
                            : 4;
                        return Wrap(
                          runSpacing: 12,
                          children: [
                            for (final color in colors)
                              SizedBox(
                                width: constraints.maxWidth / columns,
                                child: _Swatch(
                                  color: color,
                                  selected:
                                      !following && store.themeColor == color,
                                  onPressed: following
                                      ? null
                                      : () => saveSetting(
                                          context,
                                          () => store.setThemeColor(color),
                                        ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        SectionHeader(
          title: tr('首页与海报'),
          padding: const EdgeInsets.fromLTRB(14, 7, 0, 2),
        ),
        GroupCard(
          children: [
            SwitchTile(
              title: tr('发现页显示横幅卡片'),
              subtitle: tr('关闭后不显示发现页顶部的继续观看与今日推荐横幅'),
              value: store.exploreBanner,
              onChanged: (value) =>
                  saveSetting(context, () => store.setExploreBanner(value)),
            ),
            const Divider(indent: 64, endIndent: 16),
            SettingsTile(
              icon: Icons.trending_up_rounded,
              title: tr('TMDB 每周趋势'),
              subtitle: store.tmdbApiKey.isEmpty
                  ? tr('填入 TMDB API key 后，首页显示每周趋势与评分徽章')
                  : tr('已填写 API key，首页显示每周趋势；点开可修改或清空'),
              onTap: () => _editTmdbKey(context),
            ),
            const Divider(indent: 64, endIndent: 16),
            if (!AppScope.of(context).television) ...[
              SwitchTile(
                title: tr('在主页底栏显示历史'),
                subtitle: tr('关闭后仍可在「我的」里打开观看记录'),
                value: store.historyTab,
                onChanged: (value) =>
                    saveSetting(context, () => store.setHistoryTab(value)),
              ),
              const Divider(indent: 64, endIndent: 16),
              SwitchTile(
                title: tr('在主页显示模糊封面按钮'),
                subtitle: tr('发现页站源按钮左边显示眼睛按钮，点一下模糊封面，再点恢复'),
                value: store.blurCoversButton,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setBlurCoversButton(value),
                ),
              ),
              const Divider(indent: 64, endIndent: 16),
              SwitchTile(
                title: tr('模糊所有界面的封面'),
                subtitle: store.blurCoversButton
                    ? tr('关闭后只模糊发现页的封面')
                    : tr('需先打开在主页显示模糊封面按钮'),
                value: store.blurCoversButton && store.blurAllCovers,
                onChanged: store.blurCoversButton
                    ? (value) => saveSetting(
                        context,
                        () => store.setBlurAllCovers(value),
                      )
                    : null,
              ),
              const Divider(indent: 64, endIndent: 16),
              SettingsTile(
                title: tr('开屏自动模糊封面'),
                subtitle: store.blurCoversButton
                    ? coverBlurLaunchModes[store.blurCoversLaunch]!
                    : tr('需先打开在主页显示模糊封面按钮'),
                enabled: store.blurCoversButton,
                onTap: store.blurCoversButton
                    ? () async {
                        final selection = await showOptionDialog(
                          context,
                          title: tr('开屏自动模糊封面'),
                          options: coverBlurLaunchModes,
                          selected: store.blurCoversLaunch,
                        );
                        if (selection != null && context.mounted) {
                          await saveSetting(
                            context,
                            () => store.setBlurCoversLaunch(selection),
                          );
                        }
                      }
                    : null,
              ),
            ],
            if (AppScope.of(context).television)
              SwitchTile(
                title: tr('搜索用字母键盘'),
                subtitle: tr('开启后按确认键弹出字母键盘，可按拼音首字母搜；关闭时使用系统输入法'),
                value: store.televisionKeyboard,
                onChanged: (value) => saveSetting(
                  context,
                  () => store.setTelevisionKeyboard(value),
                ),
              ),
          ],
        ),
        GroupCard(
          children: [
            SettingsTile(
              icon: Icons.devices_rounded,
              title: tr('界面模式'),
              subtitle: isTelevisionFlavor ? tr('电视版固定使用电视界面') : null,
              value: displayModes[platformDisplayMode(store.displayMode)],
              onTap: isTelevisionFlavor
                  ? null
                  : () async {
                      final selection = await showOptionDialog(
                        context,
                        title: tr('界面模式'),
                        options: availableDisplayModes,
                        selected: platformDisplayMode(store.displayMode),
                      );
                      if (selection != null && context.mounted) {
                        await saveSetting(
                          context,
                          () => store.setDisplayMode(selection),
                        );
                      }
                    },
            ),
          ],
        ),
      ],
    );
  }
}

extension _TmdbKeyEdit on AppearanceSettings {
  Future<void> _editTmdbKey(BuildContext context) async {
    final controller = TextEditingController(text: store.tmdbApiKey);
    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('TMDB API key')),
        content: SizedBox(
          width: 420,
          child: FormTextField(
            controller: controller,
            autofocus: true,
            onSubmitted: (value) => Navigator.pop(dialogContext, value),
            decoration: InputDecoration(
              hintText: tr('粘贴 TMDB API key 或读访问令牌'),
              helperText: tr('在 themoviedb.org 免费申请；清空后首页恢复现有榜单'),
              helperMaxLines: 2,
            ),
          ),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, controller.text),
              child: Text(tr('保存')),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (saved == null || !context.mounted) return;
    final key = saved.trim();
    await saveSetting(context, () => store.setTmdbApiKey(key));
    if (!context.mounted) return;
    if (key.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('已清空 TMDB API key'))));
      return;
    }
    try {
      final trends = await TmdbService().trendingWeek(key, force: true);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('TMDB 已连接，本周趋势 {0} 部', [trends.length]))),
      );
    } catch (failure) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$failure')));
    }
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onPressed,
  });
  final ThemeColor color;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: Color(color.seed),
      brightness: theme.brightness,
    );
    final white = color == ThemeColor.white;
    final ring = white ? theme.colorScheme.onSurface : scheme.primary;
    return Column(
      spacing: 6,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: color.label,
          excludeSemantics: true,
          child: FocusRing(
            radius: 999,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              width: 50,
              height: 50,
              padding: const EdgeInsets.all(3),
              decoration: ShapeDecoration(
                shape: CircleBorder(
                  side: BorderSide(
                    color: selected ? ring : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Material(
                color: white ? Colors.white : scheme.primary,
                shape: CircleBorder(
                  side: white
                      ? BorderSide(color: theme.colorScheme.outline)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  child: ToggleIconSwitcher(
                    child: selected
                        ? Icon(
                            Icons.check_rounded,
                            key: const ValueKey(true),
                            color: white ? Colors.black : scheme.onPrimary,
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(
          color.label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 特效预览小卡：用该特效本身渲染，点选即切换，选中加描边环。
class _EffectPreview extends StatelessWidget {
  const _EffectPreview({
    required this.effect,
    required this.label,
    required this.selected,
    required this.onPressed,
  });
  final SurfaceEffect effect;
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      spacing: 6,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: label,
          excludeSemantics: true,
          child: FocusRing(
            radius: 18,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              width: 56,
              height: 44,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected
                      ? theme.colorScheme.onSurface
                      : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: onPressed,
                  child: EffectSurface(
                    effect: effect,
                    radius: 14,
                    glassBlur: 0,
                    child: Center(
                      child: Icon(
                        selected
                            ? Icons.check_rounded
                            : Icons.auto_awesome_rounded,
                        size: 18,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
