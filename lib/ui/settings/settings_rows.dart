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
      FormFactor.pad ||
      FormFactor.window => MediaQuery.sizeOf(context).width >= 840,
    };

Future<void> saveSetting(
  BuildContext context,
  Future<void> Function() change,
) => change().catchError((Object failure) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('$failure')));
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
        for (final option in options.entries)
          TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              autofocus: option.key == selected,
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
              height: 40,
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 0),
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
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: (dark ? V3.textPrimary : skin.primaryText)
                          .withValues(alpha: enabled ? 1 : 0.38),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: (dark ? V3.textSecondary : skin.secondaryText)
                        .withValues(alpha: enabled ? 1 : 0.38),
                  ),
                ],
              ),
            ),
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
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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
