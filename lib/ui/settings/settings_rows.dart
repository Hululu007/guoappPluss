import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import '../widgets/group_card.dart';

bool settingsSplit(BuildContext context) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => false,
      FormFactor.television => true,
      FormFactor.pad || FormFactor.window => AppScope.roomyOf(context),
    };

Future<void> saveSetting(
  BuildContext context,
  Future<void> Function() change,
) => change().catchError((Object failure) {
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure')));
  }
});

Future<T?> showOptionDialog<T>(
  BuildContext context, {
  required String title,
  required Map<T, String> options,
  required T? selected,
}) => showDialog<T>(
  context: context,
  builder: (context) => Theme(
    data: glassOverlayTheme(context),
    child: SimpleDialog(
      title: Text(title),
      children: [
        for (final (index, option) in options.entries.indexed)
          TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              autofocus:
                  option.key == selected ||
                  (index == 0 && !options.containsKey(selected)),
              selected: option.key == selected,
              selectedTileColor: glassDarkOf(context)
                  ? V3.glassCard
                  : appSkinOf(context).chipFill,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Text(option.value),
              trailing: option.key == selected
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(context, option.key),
            ),
          ),
      ],
    ),
  ),
);

class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GroupCard(
    children: [
      for (final (index, child) in children.indexed) ...[
        if (index > 0) const Divider(indent: 64, endIndent: 16),
        child,
      ],
    ],
  );
}

class SwitchTile extends StatelessWidget {
  const SwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.subtitleWidget,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? subtitleWidget;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    return TileFocus(
      builder: (focusNode) => ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: subtitle == null && subtitleWidget == null ? 56 : 68,
        ),
        child: SwitchListTile(
          focusNode: focusNode,
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          secondary: SettingsIconBadge(
            icon: icon ?? settingsIconFor(title),
            color: iconColor ?? settingsIconColor(title),
          ),
          title: Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: dark ? V3.textPrimary : skin.primaryText,
            ),
          ),
          subtitle:
              subtitleWidget ??
              (subtitle == null
                  ? null
                  : Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.45,
                        color: dark ? V3.textTertiary : skin.tertiaryText,
                      ),
                    )),
          value: value,
          onChanged: onChanged,
          // 开关绿（短剧之家）；不依赖外层主题，单独使用也一致。
          activeThumbColor: Colors.white,
          activeTrackColor: V3.switchOn,
          inactiveThumbColor: Colors.white,
          inactiveTrackColor: dark
              ? Colors.white.withValues(alpha: 0.24)
              : Colors.black.withValues(alpha: 0.16),
          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
    );
  }
}

class ValueTile<T> extends StatelessWidget {
  const ValueTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.options,
    required this.value,
    required this.onChanged,
    this.icon,
    this.iconColor,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  Future<void> _choose(BuildContext context) async {
    final selection = await showOptionDialog<T>(
      context,
      title: title,
      options: options,
      selected: value,
    );
    if (selection != null && selection != value) onChanged?.call(selection);
  }

  @override
  Widget build(BuildContext context) {
    final label = options[value];
    final enabled = onChanged != null;
    final onTap = enabled ? () => _choose(context) : null;
    if (!settingsSplit(context)) {
      return SettingsTile(
        title: title,
        subtitle: subtitle,
        icon: icon,
        iconColor: iconColor,
        value: label,
        enabled: enabled,
        onTap: onTap,
      );
    }
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    return SettingsTile(
      title: title,
      subtitle: subtitle,
      icon: icon,
      iconColor: iconColor,
      enabled: enabled,
      onTap: onTap,
      trailing: label == null
          ? null
          : Container(
              height: 34,
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              decoration: BoxDecoration(
                color: dark ? V3.glassCard : skin.chipFill,
                border: Border.all(
                  color: dark ? V3.glassCardBorder : skin.border,
                ),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: (dark ? V3.textPrimary : skin.primaryText)
                          .withValues(alpha: enabled ? 1 : 0.38),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 16,
                    color: (dark ? V3.textSecondary : skin.secondaryText)
                        .withValues(alpha: enabled ? 1 : 0.38),
                  ),
                ],
              ),
            ),
    );
  }
}

/// 站点紧凑胶囊：站点多时不再一站一行，Wrap 网格排布，
/// 选中白底黑字，未选玻璃底；点按由调用方处理
/// （开关切换或弹出选项）。与首页胶囊同尺寸（高 30 / 字 12 w600）。
class SiteCapsule extends StatelessWidget {
  const SiteCapsule({
    super.key,
    required this.label,
    this.detail,
    required this.selected,
    required this.onTap,
  });
  final String label;

  /// 选中态的附加说明（如代理方式），跟在站名后小字显示。
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    final enabled = onTap != null;
    final foreground = selected
        ? V3.onPillWhite
        : dark
        ? V3.textPrimary
        : skin.primaryText;
    return FocusRing(
      radius: 999,
      child: Material(
        color: selected
            ? V3.pillWhite
            : dark
            ? V3.glassCard
            : skin.chipFill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(
            color: selected
                ? Colors.transparent
                : dark
                ? V3.glassCardBorder
                : skin.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: V3.chipHeight,
            padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingH),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: V3.fontChip,
                    fontWeight: FontWeight.w600,
                    color: foreground.withValues(alpha: enabled ? 1 : 0.38),
                  ),
                ),
                if (detail case final detail?)
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: foreground.withValues(alpha: enabled ? 0.65 : 0.3),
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

/// 站点胶囊网格卡：顶部一行小字汇总（已选数/总数与操作提示），
/// 下面 Wrap 紧凑排布，几十上百个站也不用逐行划。
class SiteCapsuleCard extends StatelessWidget {
  const SiteCapsuleCard({
    super.key,
    required this.summary,
    required this.children,
  });
  final String summary;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Text(
                summary,
                style: TextStyle(
                  fontSize: 12,
                  color: dark ? V3.textTertiary : skin.tertiaryText,
                ),
              ),
              Wrap(spacing: 8, runSpacing: 8, children: children),
            ],
          ),
        ),
      ],
    );
  }
}

class SettingsGroupItem extends StatelessWidget {
  const SettingsGroupItem({
    super.key,
    required this.label,
    required this.selected,
    required this.focusNode,
    required this.autofocus,
    required this.onTap,
    required this.onFocus,
    this.icon,
    this.iconColor,
  });
  final String label;
  final IconData? icon;
  final Color? iconColor;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final item = FocusPill(
      focusNode: focusNode,
      selected: selected,
      textStyle: theme.textTheme.titleSmall?.copyWith(
        fontSize: 15,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
      child: InkWell(
        focusNode: focusNode,
        autofocus: autofocus,
        focusColor: television ? Colors.transparent : null,
        onTap: onTap,
        onFocusChange: (focused) {
          if (focused) onFocus?.call();
        },
        child: Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          child: Row(
            spacing: 12,
            children: [
              SettingsIconBadge(
                icon: icon ?? settingsIconFor(label),
                color: iconColor ?? settingsIconColor(label),
                size: 32,
              ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      child: television ? item : FocusRing(radius: 24, scale: 1, child: item),
    );
  }
}
