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

/// 设置详情注册表：设置页持有，详情/子页往里登记两件事——
/// ①设置项锚点（搜索定位与首落点找具体控件，如倍速 chips
/// 落当前值而不是首 chip）；②子页未保存文本判据（切组/关
/// 子页前拦截，不静默丢输入）。分栏详情与手机子页守卫页
/// 各挂一份注册表；无注册表的页面锚点与守卫都是空操作。
class SettingsDetailRegistry {
  final _anchors = <String, BuildContext>{};
  bool Function()? _dirtyChecker;

  void registerAnchor(String id, BuildContext context) =>
      _anchors[id] = context;

  void unregisterAnchor(String id, BuildContext context) {
    if (_anchors[id] == context) _anchors.remove(id);
  }

  BuildContext? anchorContext(String id) {
    final context = _anchors[id];
    return context != null && context.mounted ? context : null;
  }

  void registerDirtyChecker(bool Function() checker) => _dirtyChecker = checker;

  void unregisterDirtyChecker(bool Function() checker) {
    if (_dirtyChecker == checker) _dirtyChecker = null;
  }

  bool get hasDirtyChecker => _dirtyChecker != null;
  bool get hasUnsavedText => _dirtyChecker?.call() ?? false;
}

class SettingsDetailScope extends InheritedWidget {
  const SettingsDetailScope({
    super.key,
    required this.registry,
    required super.child,
  });
  final SettingsDetailRegistry registry;

  static SettingsDetailRegistry? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsDetailScope>()?.registry;

  @override
  bool updateShouldNotify(SettingsDetailScope oldWidget) =>
      registry != oldWidget.registry;
}

/// 设置项锚点：包住一个设置项（或一排 chips），把位置登记
/// 到注册表，设置页据此落焦/滚动到该项。无注册表时直通。
class SettingsItemAnchor extends StatefulWidget {
  const SettingsItemAnchor({super.key, required this.id, required this.child});
  final String id;
  final Widget child;

  @override
  State<SettingsItemAnchor> createState() => _SettingsItemAnchorState();
}

class _SettingsItemAnchorState extends State<SettingsItemAnchor> {
  SettingsDetailRegistry? _registry;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final registry = SettingsDetailScope.maybeOf(context);
    if (registry != _registry) {
      _registry?.unregisterAnchor(widget.id, context);
      _registry = registry;
      _registry?.registerAnchor(widget.id, context);
    }
  }

  @override
  void didUpdateWidget(SettingsItemAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _registry?.unregisterAnchor(oldWidget.id, context);
      _registry?.registerAnchor(widget.id, context);
    }
  }

  @override
  void dispose() {
    _registry?.unregisterAnchor(widget.id, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 子页未保存守卫：子页表单 State 混入并实现 hasUnsavedText，
/// 登记「有没有没保存的输入」判据；设置页切组/关子页前查它，
/// 有未保存先弹确认（六键可操作），不再静默丢文本。判据要按
/// 已保存值比对（保存成功后自动变干净），不要只看字段非空。
/// 分栏子页与手机子页守卫页都挂注册表；无注册表时登记为空操作。
mixin SettingsUnsavedGuardMixin<T extends StatefulWidget> on State<T> {
  SettingsDetailRegistry? _guardRegistry;
  late final bool Function() _guardChecker = () => hasUnsavedText;

  bool get hasUnsavedText;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final registry = SettingsDetailScope.maybeOf(context);
    if (registry != _guardRegistry) {
      _guardRegistry?.unregisterDirtyChecker(_guardChecker);
      _guardRegistry = registry;
      _guardRegistry?.registerDirtyChecker(_guardChecker);
    }
  }

  @override
  void dispose() {
    _guardRegistry?.unregisterDirtyChecker(_guardChecker);
    super.dispose();
  }
}

/// 忙碌按钮：busy 时拦动作但保持可聚焦。onPressed 变 null
/// 会让正停在按钮上的遥控焦点掉回 scope，下一键被焦点
/// 自救送到页面首个控件（如设置搜索框）——全域同病统一
/// 走这里（287 设置审计 P0）。真禁用（无权限等）仍传
/// enabled:false 走 onPressed:null 跳过遍历。
class BusyButton extends StatelessWidget {
  const BusyButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.busy = false,
    this.enabled = true,
    this.filled = true,
    this.outlined = false,
    this.style,
    this.autofocus = false,
    this.focusNode,
    this.radius = 20,
  });
  final Widget child;
  final VoidCallback? onPressed;
  final bool busy;
  final bool enabled;
  final bool filled;
  final bool outlined;
  final ButtonStyle? style;
  final bool autofocus;
  final FocusNode? focusNode;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final effective = !enabled
        ? null
        : busy
        ? () {}
        : onPressed;
    final button = outlined
        ? OutlinedButton(
            style: style,
            autofocus: autofocus,
            focusNode: focusNode,
            onPressed: effective,
            child: child,
          )
        : filled
        ? FilledButton(
            style: style,
            autofocus: autofocus,
            focusNode: focusNode,
            onPressed: effective,
            child: child,
          )
        : TextButton(
            style: style,
            autofocus: autofocus,
            focusNode: focusNode,
            onPressed: effective,
            child: child,
          );
    return FocusRing(
      radius: radius,
      child: busy && enabled ? Opacity(opacity: 0.55, child: button) : button,
    );
  }
}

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
    this.busy = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget? subtitleWidget;
  final bool value;
  final ValueChanged<bool>? onChanged;

  /// 忙碌轴（保存中）：拦切换但保持可聚焦，与真禁用分开。
  /// 此前保存中 onChanged:null 把正聚焦的开关禁用，焦点
  /// 掉 scope、下一键被自救送搜索框（287 设置审计 P0）。
  final bool busy;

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
          onChanged: busy && onChanged != null ? (_) {} : onChanged,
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
    this.busy = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  /// 忙碌轴（保存中）：拦打开选项但保持可聚焦，见 SwitchTile。
  final bool busy;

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
        busy: busy,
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
      busy: busy,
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
    this.busy = false,
  });
  final String label;

  /// 选中态的附加说明（如代理方式），跟在站名后小字显示。
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;

  /// 忙碌轴（保存中）：拦点按但保持可聚焦，见 SwitchTile。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    final enabled = onTap != null && !busy;
    final foreground = selected
        ? V3.onPillWhite
        : dark
        ? V3.textPrimary
        : skin.primaryText;
    // selected 语义与白底同源：锚点定位/读屏认当前值胶囊，
    // 不落无意义的首个胶囊。
    return Semantics(
      selected: selected,
      child: FocusRing(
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
            onTap: busy && onTap != null ? () {} : onTap,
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
                        color: foreground.withValues(
                          alpha: enabled ? 0.65 : 0.3,
                        ),
                      ),
                    ),
                ],
              ),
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
