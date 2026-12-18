import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import 'bar_button.dart';
import 'focus_ring.dart';
import 'group_card.dart';
import 'pill_button.dart';
import 'translated_text.dart';

class ChoiceOption<T> {
  const ChoiceOption(this.value, this.label, {this.translate, this.group});
  final T value;
  final String label;
  final String? translate;

  /// 文件夹标签分组（如模块/Python/JS）；多组时面板顶部出标签页。
  final String? group;
}

class ChoiceGrid {
  const ChoiceGrid({
    required this.phone,
    required this.wide,
    required this.television,
    required this.wideWidth,
    required this.televisionWidth,
  });
  final int phone;
  final int wide;
  final int television;
  final double wideWidth;
  final double televisionWidth;

  static const sources = ChoiceGrid(
    phone: 3,
    wide: 3,
    television: 2,
    wideWidth: 420,
    televisionWidth: 400,
  );
  static const categories = ChoiceGrid(
    phone: 4,
    wide: 5,
    television: 4,
    wideWidth: 520,
    televisionWidth: 440,
  );
}

typedef ChoiceAction = ({String label, IconData icon, VoidCallback onPressed});

Future<T?> showChoicePanel<T>({
  required BuildContext context,
  required String title,
  required List<ChoiceOption<T>> options,
  required T? selected,
  required ChoiceGrid grid,
  ChoiceAction? action,
  List<ChoiceAction> actions = const [],
  List<String> fixedGroups = const [],
  bool showAllGroup = true,
  Widget? header,
}) {
  final form = AppScope.formFactorOf(context);
  final twoLine = options.any((option) => option.translate != null);
  final columns = switch (form) {
    FormFactor.phone => grid.phone,
    FormFactor.pad || FormFactor.window => grid.wide,
    FormFactor.television => grid.television,
  };
  Widget panel(BuildContext context) => _ChoicePanel<T>(
    form: form,
    title: title,
    options: options,
    selected: selected,
    twoLine: twoLine,
    columns: twoLine ? math.max(2, columns - 1) : columns,
    action: action,
    actions: actions,
    fixedGroups: fixedGroups,
    showAllGroup: showAllGroup,
    header: header,
  );
  switch (form) {
    case FormFactor.phone:
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxHeight: 640),
        backgroundColor: glassDarkOf(context)
            ? V3.bgCard
            : appSkinOf(context).cardStrong,
        builder: panel,
      );
    case FormFactor.pad || FormFactor.window:
      return showAnchoredPanel<T>(
        context: context,
        width: grid.wideWidth,
        builder: panel,
      );
    case FormFactor.television:
      return showGeneralDialog<T>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, _, _) => Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: glassDarkOf(context)
                ? V3.bgCard
                : appSkinOf(context).cardStrong,
            elevation: 8,
            child: SizedBox(
              width: grid.televisionWidth,
              height: double.infinity,
              child: panel(context),
            ),
          ),
        ),
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      );
  }
}

Future<T?> showAnchoredPanel<T>({
  required BuildContext context,
  required double width,
  required WidgetBuilder builder,
  ThemeData? theme,
}) {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = context.findRenderObject()! as RenderBox;
  return navigator.push(
    _AnchoredRoute<T>(
      anchor:
          anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size,
      width: width,
      builder: builder,
      theme: theme,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _ChoicePanel<T> extends StatefulWidget {
  const _ChoicePanel({
    required this.form,
    required this.title,
    required this.options,
    required this.selected,
    required this.twoLine,
    required this.columns,
    required this.action,
    this.actions = const [],
    this.fixedGroups = const [],
    this.showAllGroup = true,
    this.header,
  });
  final FormFactor form;
  final String title;
  final List<ChoiceOption<T>> options;
  final T? selected;
  final bool twoLine;
  final int columns;
  final ChoiceAction? action;
  final List<ChoiceAction> actions;

  /// 固定分类标签（如模块/Python/JS/在线）：常显，空类也显示，
  /// 不因当前只有一组站源就整排标签消失。
  final List<String> fixedGroups;

  /// 是否显示「全部」签。站源弹窗关掉：站源多时全量列表
  /// 加载慢且难找，打开默认落在当前选中项所在分类。
  final bool showAllGroup;

  /// 标题与分类签之间的附加区（站源弹窗的配置地址输入）。
  final Widget? header;

  @override
  State<_ChoicePanel<T>> createState() => _ChoicePanelState<T>();
}

class _ChoicePanelState<T> extends State<_ChoicePanel<T>> {
  String? _group;
  ScrollController? _gridScroll;
  String? _scrollGroup;

  double get _extent => switch ((widget.form, widget.twoLine)) {
    (FormFactor.phone, false) => 36.0,
    (FormFactor.phone, true) => 50.0,
    (FormFactor.pad || FormFactor.window, false) => 34.0,
    (FormFactor.pad || FormFactor.window, true) => 48.0,
    (FormFactor.television, false) => 42.0,
    (FormFactor.television, true) => 56.0,
  };

  /// 选中项预滚偏移（残留 P1 弹窗落点）：GridView.builder
  /// 屏外项不构建，选中站源排在深处时 autofocus 永不触发、
  /// 焦点停路由 scope 方向键全死。按选中行预滚到该行，
  /// 选中格构建出来 autofocus 才落得上。无选中落首行。
  double _initialOffset(List<ChoiceOption<T>> options) {
    final at = options.indexWhere((o) => o.value == widget.selected);
    if (at <= 0) return 0;
    final spacing = widget.form == FormFactor.television
        ? V3.chipGapTv
        : V3.chipGap;
    final row = at ~/ widget.columns;
    return row * (_extent + spacing);
  }

  @override
  void initState() {
    super.initState();
    if (!widget.showAllGroup) {
      // 无「全部」签时默认打开当前选中项所在分类，
      // 找不到就落第一个分类，不显示全量列表。
      for (final option in widget.options) {
        if (option.value == widget.selected && option.group != null) {
          _group = option.group;
          break;
        }
      }
      _group ??= widget.fixedGroups.firstOrNull;
    }
  }

  @override
  void dispose() {
    _gridScroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final form = widget.form;
    final title = widget.title;
    final selected = widget.selected;
    final twoLine = widget.twoLine;
    final columns = widget.columns;
    final action = widget.action;
    final groups = <String>{
      ...widget.fixedGroups,
      for (final option in widget.options)
        if (option.group != null) option.group!,
    }.toList();
    final options = _group == null
        ? widget.options
        : [
            for (final option in widget.options)
              if (option.group == _group) option,
          ];
    // 切分类后旧偏移对新组无意义：换 controller 按新组选中
    // 项预滚，并靠 autofocus 重触发落到选中/首项（此前切组
    // 后新组首项 autofocus 不重触发、焦点悬空）。
    if (_scrollGroup != _group || _gridScroll == null) {
      _scrollGroup = _group;
      _gridScroll?.dispose();
      _gridScroll = ScrollController(
        initialScrollOffset: _initialOffset(options),
      );
    }
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final television = form == FormFactor.television;
    final spacing = television ? V3.chipGapTv : V3.chipGap;
    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: text.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontSize: television ? 25 : 20,
                ),
              ),
              Text(
                tr('{0} 个', [options.length]),
                style: (television ? text.bodyMedium : text.bodySmall)
                    ?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (form == FormFactor.phone)
          BarButton(
            icon: Icons.close_rounded,
            tooltip: tr('关闭'),
            onPressed: () => Navigator.pop(context),
          ),
      ],
    );
    return Padding(
      padding: switch (form) {
        FormFactor.phone => const EdgeInsets.fromLTRB(16, 0, 4, 20),
        FormFactor.pad ||
        FormFactor.window => const EdgeInsets.fromLTRB(16, 12, 16, 12),
        FormFactor.television => const EdgeInsets.fromLTRB(32, 36, 48, 32),
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          if (widget.header != null) ...[
            SizedBox(height: television ? 16 : 10),
            Padding(
              padding: EdgeInsets.only(
                right: form == FormFactor.phone ? 12 : 0,
              ),
              child: widget.header!,
            ),
          ],
          if (groups.length > 1 || widget.fixedGroups.isNotEmpty) ...[
            SizedBox(height: television ? 16 : 10),
            // 分类标签一行横排等宽（模块/Python/JS/在线），
            // 不竖排：PillButton 容器会撑满 Wrap 整行导致逐个换行。
            Padding(
              padding: EdgeInsets.only(
                right: form == FormFactor.phone ? 12 : 0,
              ),
              child: Row(
                spacing: V3.chipGap,
                children: [
                  for (final group in [
                    if (widget.showAllGroup) null,
                    ...groups,
                  ])
                    Expanded(
                      child: FocusRing(
                        radius: 999,
                        child: PillButton(
                          label: group ?? tr('全部'),
                          style: _group == group
                              ? PillStyle.primary
                              : PillStyle.secondary,
                          dense: true,
                          expand: true,
                          onPressed: () => setState(() => _group = group),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          SizedBox(height: television ? 20 : 12),
          // 定高滚动：不用 shrinkWrap 全量建格，站源多时只建可见格。
          SizedBox(
            height: () {
              final extent = switch ((form, twoLine)) {
                (FormFactor.phone, false) => 36.0,
                (FormFactor.phone, true) => 50.0,
                (FormFactor.pad || FormFactor.window, false) => 34.0,
                (FormFactor.pad || FormFactor.window, true) => 48.0,
                (FormFactor.television, false) => 42.0,
                (FormFactor.television, true) => 56.0,
              };
              final rows = (options.length + columns - 1) ~/ columns;
              final full =
                  rows * extent +
                  (rows > 0 ? (rows - 1) * spacing : 0) +
                  (television ? 24 : 12);
              return full.clamp(0.0, television ? 560.0 : 420.0);
            }(),
            child: Padding(
              padding: EdgeInsets.only(
                right: form == FormFactor.phone ? 12 : 0,
              ),
              child: GridView.builder(
                key: ValueKey(_group),
                controller: _gridScroll,
                padding: EdgeInsets.all(television ? 12 : 6),
                itemCount: options.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                  mainAxisExtent: switch ((form, twoLine)) {
                    (FormFactor.phone, false) => 36,
                    (FormFactor.phone, true) => 50,
                    (FormFactor.pad || FormFactor.window, false) => 34,
                    (FormFactor.pad || FormFactor.window, true) => 48,
                    (FormFactor.television, false) => 42,
                    (FormFactor.television, true) => 56,
                  },
                ),
                itemBuilder: (context, index) => _ChoiceCell<T>(
                  option: options[index],
                  selected: options[index].value == selected,
                  autofocus:
                      options[index].value == selected ||
                      (index == 0 && !options.any((o) => o.value == selected)),
                  form: form,
                ),
              ),
            ),
          ),
          if (options.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text(
                tr('这个分类里还没有站源'),
                style: text.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          if (action != null || widget.actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: V3.chipGap,
                runSpacing: V3.chipGap,
                children: [
                  for (final entry in [?action, ...widget.actions])
                    FocusRing(
                      radius: 999,
                      child: PillButton(
                        label: entry.label,
                        icon: entry.icon,
                        style: PillStyle.secondary,
                        dense: true,
                        onPressed: () {
                          Navigator.pop(context);
                          entry.onPressed();
                        },
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ChoiceCell<T> extends StatelessWidget {
  const _ChoiceCell({
    required this.option,
    required this.selected,
    this.autofocus = false,
    required this.form,
  });
  final ChoiceOption<T> option;
  final bool selected;
  final bool autofocus;
  final FormFactor form;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    final radius = switch (form) {
      FormFactor.phone => 12.0,
      FormFactor.pad || FormFactor.window => 10.0,
      FormFactor.television => 14.0,
    };
    return FocusRing(
      radius: radius,
      child: Material(
        color: selected
            ? (dark ? V3.pillWhite : skin.primaryText.withValues(alpha: 0.84))
            : (dark ? V3.glassCard : Colors.transparent),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(
            color: dark ? V3.glassCardBorder : colors.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          focusColor: Colors.transparent,
          onTap: () => Navigator.pop(context, option.value),
          child: Semantics(
            selected: selected,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: form == FormFactor.television ? 14 : 13,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w600,
                        color: selected
                            ? (dark ? V3.onPillWhite : skin.background)
                            : colors.onSurface,
                      ),
                    ),
                    if (option.translate case final source?)
                      TranslatedText(
                        source,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: form == FormFactor.television ? 13 : 11,
                          color: selected
                              ? (dark ? V3.onPillWhite : skin.background)
                              : colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnchoredRoute<T> extends PopupRoute<T> {
  _AnchoredRoute({
    required this.anchor,
    required this.width,
    required this.builder,
    this.theme,
    required this.barrierLabel,
  });
  final Rect anchor;
  final double width;
  final WidgetBuilder builder;
  final ThemeData? theme;
  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(BuildContext context, _, _) {
    final activeTheme = theme ?? Theme.of(context);
    final colors = activeTheme.colorScheme;
    final dark = activeTheme.brightness == Brightness.dark;
    final panel = Material(
      color: dark ? V3.bgCard : colors.surfaceContainerHigh,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(V3.radiusCard),
        side: BorderSide(
          color: dark ? V3.glassCardBorder : colors.outlineVariant,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Builder(builder: builder),
    );
    return CustomSingleChildLayout(
      delegate: _AnchoredLayout(anchor, width),
      child: theme != null ? Theme(data: activeTheme, child: panel) : panel,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    _,
    Widget child,
  ) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
    child: child,
  );
}

class _AnchoredLayout extends SingleChildLayoutDelegate {
  const _AnchoredLayout(this.anchor, this.width);
  final Rect anchor;
  final double width;
  static const _margin = 16.0;
  static const _gap = 6.0;

  bool _placeAbove(double maxHeight) {
    final below = maxHeight - anchor.bottom - _gap - _margin;
    final above = anchor.top - _gap - _margin;
    return below < 220 && above > below;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.min(width, constraints.maxWidth - _margin * 2);
    final above = _placeAbove(constraints.maxHeight);
    final available = above
        ? anchor.top - _gap - _margin
        : constraints.maxHeight - anchor.bottom - _gap - _margin;
    return BoxConstraints(
      maxWidth: maxWidth,
      minWidth: maxWidth,
      maxHeight: math.max(0, available),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = (anchor.right - childSize.width).clamp(
      _margin,
      math.max(_margin, size.width - childSize.width - _margin),
    );
    final y = _placeAbove(size.height)
        ? math.max(_margin, anchor.top - _gap - childSize.height)
        : anchor.bottom + _gap;
    return Offset(x.toDouble(), y.toDouble());
  }

  @override
  bool shouldRelayout(_AnchoredLayout oldDelegate) =>
      anchor != oldDelegate.anchor || width != oldDelegate.width;
}
