import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../hongguo_sync.dart';
import '../../models.dart';
import '../../reserve/reserve_page.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../settings/settings_page.dart';
import '../settings/settings_sections.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/label_fit.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/search_field.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';
import '../v3/v3_tokens.dart';

typedef _View = ({
  List<WatchEntry> history,
  List<SourceSite> sources,
  String source,
  List<WatchEntry> shown,
  Set<String>? selection,
});

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.store, this.root = false});
  final LocalStore store;
  final bool root;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final _query = TextEditingController();
  final _firstPoster = FocusNode();
  final _editButton = FocusNode();
  final _searchField = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  Set<String>? _selection;

  bool get _v3 => widget.store.v3Ui;
  late Listenable _listenable = Listenable.merge([widget.store, _query]);

  @override
  void didUpdateWidget(HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _listenable = Listenable.merge([widget.store, _query]);
    }
  }

  @override
  void initState() {
    super.initState();
    if (!widget.root) _keepFocus(_firstPoster);
  }

  @override
  void dispose() {
    _query.dispose();
    _firstPoster.dispose();
    _editButton.dispose();
    _searchField.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target, [FocusNode? fallback]) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        for (final node in [target, ?fallback]) {
          if (node.context?.mounted ?? false) {
            revealFocus(node);
            return;
          }
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(_firstPoster);
  }

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(_editButton);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _remove(Set<String> ids, {required bool clear}) async {
    if (ids.isEmpty) return;
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length])),
        content: Text(
          clear
              ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
              : tr('追剧不受影响。'),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(clear ? tr('清空') : tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeHistory(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(_firstPoster, _searchField);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      final history = widget.store.history;
      final sources = watchedSources(history);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final shown = [
        for (final entry in history)
          if ((source.isEmpty || entry.drama.source == source) &&
              matchesWatchTitle(entry, _query.text))
            entry,
      ];
      final view = (
        history: history,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.drama.id,
        }),
      );
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _finishEditing();
        },
        child: switch (AppScope.formFactorOf(context)) {
          FormFactor.phone => _phone(context, view),
          FormFactor.pad || FormFactor.window => _wide(context, view),
          FormFactor.television => _television(context, view),
        },
      );
    },
  );

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _search({double height = 40, FocusNode? focusNode}) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    height: height,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async => {
      for (final entry in widget.store.history)
        if (matchesWatchTitle(entry, query)) entry.drama.title,
    }.toList(),
  );

  Widget _textButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    FocusNode? focusNode,
  }) => FocusRing(
    radius: 20,
    child: icon == null
        ? TextButton(
            focusNode: focusNode,
            onPressed: onPressed,
            style: _v3
                ? TextButton.styleFrom(foregroundColor: Colors.white)
                : null,
            child: Text(label),
          )
        : TextButton.icon(
            focusNode: focusNode,
            onPressed: onPressed,
            style: _v3
                ? TextButton.styleFrom(foregroundColor: Colors.white)
                : null,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
  );

  List<Widget> _browseActions(_View view, {bool icons = true}) => [
    _textButton(
      tr('编辑'),
      view.shown.isEmpty ? null : _startEditing,
      icon: icons ? Icons.check_box_outlined : null,
      focusNode: _editButton,
    ),
    _textButton(
      tr('清空'),
      view.shown.isEmpty ? null : () => _remove(_ids(view), clear: true),
      icon: icons ? Icons.delete_outline_rounded : null,
    ),
  ];

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty
            ? null
            : () => _remove(selection, clear: false),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  // 宽屏头部已有 × 退出编辑，不再重复放「完成」；电视无 ×，保留。
  List<Widget> _editActions(_View view, {bool done = true}) => [
    _selectAll(view),
    _deleteButton(view),
    if (done) _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(_View view, double size) => Semantics(
    header: true,
    child: FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: ValueKey(view.selection == null),
        view.selection == null
            ? tr('最近观看')
            : tr('已选择 {0} 部', [view.selection!.length]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
      ),
    ),
  );

  Widget _trailing(
    _View view,
    Widget search, {
    double spacing = 8,
    bool done = true,
  }) => FadeSwitcher(
    duration: Motion.short,
    alignment: AlignmentDirectional.centerEnd,
    child: Row(
      key: ValueKey(view.selection == null),
      mainAxisSize: MainAxisSize.min,
      spacing: spacing,
      children: view.selection == null
          ? [search, ..._browseActions(view)]
          : _editActions(view, done: done),
    ),
  );

  Widget _sourceChip(String id, String label, _View view) {
    final selected = view.source == id;
    if (!_v3) {
      return FocusRing(
        radius: 8,
        child: ChoiceChip(
          key: ValueKey('history-source-$id'),
          label: Text(label),
          showCheckmark: false,
          selected: selected,
          onSelected: (_) => setState(() => _source = id),
        ),
      );
    }
    // 胶囊 tab：选中白底黑字，未选中深色玻璃白字（短剧之家）。
    return FocusRing(
      radius: 999,
      child: Material(
        key: ValueKey('history-source-$id'),
        color: selected ? V3.pillWhite : V3.glassCard,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? Colors.transparent : V3.glassCardBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() => _source = id),
          splashColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 14,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? V3.onPillWhite : V3.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _sources(_View view, {required double inset, bool scroll = false}) {
    if (view.sources.length < 2) return null;
    final chips = [
      _sourceChip('', tr('全部'), view),
      for (final site in view.sources) _sourceChip(site.id, site.name, view),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  /// 手机 V3 头部：返回圆钮 +「最近观看 · N」（参考图）。
  /// 编辑/清空入口在胶囊行与记录卡「更多/长按」，头部不放文字按钮。
  Widget _v3Header(_View view) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
    child: Row(
      children: [
        Tooltip(
          message: tr('返回'),
          child: Material(
            color: V3.circleButton,
            shape: const CircleBorder(
              side: BorderSide(color: V3.glassCardBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => AppShellState.of(context)?.selectTab(AppTab.explore),
              splashColor: Colors.transparent,
              child: const SizedBox(
                width: 40,
                height: 40,
                child: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 20,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Semantics(
          header: true,
          child: Text.rich(
            TextSpan(
              text: tr('最近观看'),
              children: [
                TextSpan(
                  text: '  ·  ${view.history.length}',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: V3.textTertiary,
                  ),
                ),
              ],
            ),
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
      ],
    ),
  );

  /// 本机/红果分段（与追剧页一致）。
  Widget _segment(_View view) {
    Widget item(String label, bool selected, VoidCallback onTap) => Expanded(
      child: Material(
        color: selected
            ? Colors.white.withValues(alpha: 0.22)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          splashColor: Colors.transparent,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : V3.textTertiary,
              ),
            ),
          ),
        ),
      ),
    );
    return Container(
      width: 128,
      height: 42,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: V3.glassCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: V3.glassCardBorder),
      ),
      child: Row(
        children: [
          item(tr('本机'), view.source != hongguoSourceId, () {
            setState(() => _source = '');
          }),
          item(tr('红果'), view.source == hongguoSourceId, () {
            setState(() => _source = hongguoSourceId);
          }),
        ],
      ),
    );
  }

  Future<void> _hongguoSync() async {
    final service = HongguoSyncService.of(
      widget.store,
      AppScope.of(context).repository,
    );
    await service.state.load();
    if (!mounted) return;
    if (!service.state.loggedIn) {
      openPage<void>(
        context,
        (_) => SettingsPage(
          store: widget.store,
          initialGroup: SettingsGroup.backup,
        ),
      );
      return;
    }
    try {
      final report = await service.syncNow();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(report.summary)));
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$failure')));
    }
  }

  /// 清空记录 / 红果同步 / 预约下一季玻璃胶囊行（参考图）。
  Widget _chips(_View view) {
    Widget chip(IconData icon, String label, VoidCallback? onTap) => Material(
      color: V3.glassCard,
      shape: const StadiumBorder(side: BorderSide(color: V3.glassCardBorder)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 17,
                color: onTap == null ? V3.textTertiary : V3.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: onTap == null ? V3.textTertiary : Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        spacing: 10,
        children: [
          chip(
            Icons.delete_outline_rounded,
            tr('清空记录'),
            view.shown.isEmpty ? null : () => _remove(_ids(view), clear: true),
          ),
          chip(Icons.sync_rounded, tr('红果同步'), _hongguoSync),
          chip(
            Icons.event_available_outlined,
            tr('预约下一季'),
            () => openPage<void>(
              context,
              (_) => ReservePage(store: widget.store),
            ),
          ),
        ],
      ),
    );
  }

  String _clock(double seconds) {
    final total = seconds.round().clamp(0, 359999);
    final m = total ~/ 60;
    final sec = (total % 60).toString().padLeft(2, '0');
    return '$m:$sec';
  }

  String _remaining(WatchEntry entry) {
    final left = entry.duration - entry.position;
    if (entry.duration <= 0 || left <= 1) return tr('已看完');
    if (left < 60) return tr('还剩 {0} 秒', [left.ceil()]);
    return tr('还剩 {0} 分钟', [(left / 60).ceil()]);
  }

  String _watchedAt(DateTime time) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(time.hour)}:${two(time.minute)}';
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return tr('今天 {0} 看过', [hm]);
    if (diff == 1) return tr('昨天 {0} 看过', [hm]);
    return tr('{0}月{1}日看过', [time.month, time.day]);
  }

  /// 空态（与追剧页同形态）：大描边图标 + 标题 + 引导文案。
  Widget _v3Empty(_View view) {
    final empty = view.history.isEmpty;
    final message = empty
        ? missingSourceHint(
                widget.store.missingSourceRecords().history,
                tr('条观看记录'),
              ) ??
              tr('去发现页，挑一部喜欢的短剧。')
        : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 40, 32, 90),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              empty ? Icons.history_rounded : Icons.search_off_rounded,
              size: 46,
              color: Colors.white,
            ),
            const SizedBox(height: 18),
            Text(
              empty ? tr('还没有观看记录') : tr('没有匹配的记录'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: V3.textTertiary),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _phone(BuildContext context, _View view) {
    final selection = view.selection;
    final root = widget.root;
    return Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      appBar: root
          ? null
          : _v3
          ? GlassAppBar(
              title: selection == null
                  ? tr('最近观看')
                  : tr('已选择 {0} 部', [selection.length]),
              onBack: selection == null ? null : _finishEditing,
              actions: selection == null
                  ? _browseActions(view, icons: false)
                  : [_selectAll(view)],
            )
          : AppBar(
              leading: selection == null
                  ? null
                  : IconButton(
                      tooltip: tr('退出编辑'),
                      onPressed: _finishEditing,
                      icon: const Icon(Icons.close_rounded),
                    ),
              title: FadeSwitcher(
                duration: Motion.short,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  key: ValueKey(selection == null),
                  selection == null
                      ? tr('最近观看')
                      : tr('已选择 {0} 部', [selection.length]),
                ),
              ),
              actions: [
                FadeSwitcher(
                  duration: Motion.short,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Row(
                    key: ValueKey(selection == null),
                    mainAxisSize: MainAxisSize.min,
                    children: selection == null
                        ? _browseActions(view, icons: false)
                        : [_selectAll(view)],
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ),
      body: SafeArea(
        top: root,
        bottom: false,
        child: _content(
          context,
          view,
          inset: 16,
          header: [
            if (_v3 && root && selection == null) ...[
              _v3Header(view),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Row(
                  spacing: 10,
                  children: [
                    Expanded(child: _search(height: 42)),
                    _segment(view),
                  ],
                ),
              ),
              _chips(view),
              if (view.shown.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                  child: _continueBanner(context, view.shown.first),
                ),
            ] else ...[
              if (root)
                FadeSwitcher(
                  child: selection == null
                      ? PageHeader(
                          key: const ValueKey(false),
                          title: tr('最近观看'),
                          actions: _browseActions(view, icons: false),
                        )
                      : PageHeader(
                          key: const ValueKey(true),
                          title: tr('已选择 {0} 部', [selection.length]),
                          actions: [
                            _selectAll(view),
                            _textButton(tr('完成'), _finishEditing),
                          ],
                        ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(16, root ? 0 : 4, 16, 8),
                child: _search(),
              ),
              ?_sources(view, inset: 16, scroll: true),
              if (_v3 && selection == null && view.shown.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                  child: _continueBanner(context, view.shown.first),
                ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(height: 48, child: _deleteButton(view)),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view) => Scaffold(
    backgroundColor: _v3 ? V3.bgPrimary : null,
    body: SafeArea(
      bottom: false,
      child: _content(
        context,
        view,
        inset: 24,
        header: [
          LayoutBuilder(
            builder: (context, constraints) => Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 8,
                  children: [
                    ToggleIconSwitcher(
                      child: view.selection == null
                          ? widget.root
                                ? const SizedBox(key: ValueKey(false), width: 8)
                                : const BackButton(key: ValueKey(false))
                          : IconButton(
                              key: const ValueKey(true),
                              tooltip: tr('退出编辑'),
                              onPressed: _finishEditing,
                              icon: const Icon(Icons.close_rounded),
                            ),
                    ),
                    Expanded(child: _title(view, 28)),
                    _trailing(
                      view,
                      SizedBox(
                        width: (constraints.maxWidth - 400).clamp(160.0, 280.0),
                        child: _search(),
                      ),
                      done: false,
                    ),
                  ],
                ),
              ),
            ),
          ),
          ?_sources(view, inset: 24),
        ],
      ),
    ),
  );

  Widget _television(BuildContext context, _View view) => Scaffold(
    backgroundColor: _v3 ? V3.bgPrimary : null,
    body: SafeArea(
      child: _content(
        context,
        view,
        inset: televisionInset,
        top: 27,
        header: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              televisionInset,
              0,
              televisionInset,
              8,
            ),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 12,
                children: [
                  Expanded(child: _title(view, 24)),
                  _trailing(
                    view,
                    SizedBox(
                      width: 260,
                      child: _search(focusNode: _searchField),
                    ),
                    spacing: 12,
                  ),
                ],
              ),
            ),
          ),
          ?_sources(view, inset: televisionInset),
        ],
      ),
    ),
  );

  (int, double, double) _grid(BuildContext context, double width) {
    switch (AppScope.formFactorOf(context)) {
      case FormFactor.phone:
        return (3, 10, 20);
      case FormFactor.television:
        return (6, 20, 24);
      case FormFactor.pad || FormFactor.window:
        final desktop = AppScope.formFactorOf(context) == FormFactor.window;
        final minimum = desktop ? 140.0 : 120.0;
        final gap = desktop ? 18.0 : 16.0;
        final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
        return (columns, gap, desktop ? 22 : 20);
    }
  }

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth - inset * 2;
      final (columns, gap, runGap) = _grid(context, width);
      final tile = (width - gap * (columns - 1)) / columns;
      final now = DateTime.now();
      final periods = <WatchPeriod, List<WatchEntry>>{};
      for (final entry in view.shown) {
        periods
            .putIfAbsent(WatchPeriod.of(entry.updatedAt, now), () => [])
            .add(entry);
      }
      final first = view.shown.firstOrNull;
      return CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(children: header),
          ),
          if (view.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _v3 && AppScope.formFactorOf(context) == FormFactor.phone
                  ? _v3Empty(view)
                  : FadeSwitcher(
                      scale: true,
                      child: StatusView(
                        key: ValueKey(view.history.isEmpty),
                        title: view.history.isEmpty
                            ? tr('还没有观看记录')
                            : tr('没有匹配的记录'),
                        message: view.history.isEmpty
                            ? missingSourceHint(
                                widget.store.missingSourceRecords().history,
                                tr('条观看记录'),
                              )
                            : null,
                        icon: view.history.isEmpty
                            ? Icons.history_rounded
                            : Icons.search_off_rounded,
                      ),
                    ),
            )
          else ...[
            for (final MapEntry(key: period, value: entries)
                in periods.entries) ...[
              // 手机 V3 参考图无时段分组标题，记录卡直接排列。
              if (!(_v3 && AppScope.formFactorOf(context) == FormFactor.phone))
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset + 4, 12, inset, 10),
                  sliver: SliverToBoxAdapter(
                    child: Semantics(
                      header: true,
                      child: Text(
                        period.label,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              if (_v3 && AppScope.formFactorOf(context) == FormFactor.phone)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
                  sliver: SliverList.separated(
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      return Focus(
                        key: ValueKey(entry.drama.id),
                        canRequestFocus: false,
                        skipTraversal: true,
                        child: EnterOnce(
                          id: entry.drama.id,
                          played: _entered,
                          index: index,
                          child: _recordCard(
                            context,
                            entry,
                            view.selection,
                            focusNode: entry == first ? _firstPoster : null,
                          ),
                        ),
                      );
                    },
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: gap,
                      mainAxisSpacing: runGap,
                      mainAxisExtent: ProgressPoster.extentFor(context, tile),
                    ),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      return Focus(
                        key: ValueKey(entry.drama.id),
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: (_, event) =>
                            wrapGridRow(index, columns, entries.length, event),
                        child: EnterOnce(
                          id: entry.drama.id,
                          played: _entered,
                          index: index,
                          child: _poster(
                            context,
                            entry,
                            tile,
                            view.selection,
                            focusNode: entry == first ? _firstPoster : null,
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
            SliverPadding(
              padding: EdgeInsets.only(
                bottom: AppScope.of(context).television
                    ? 27
                    : AppScope.formFactorOf(context) == FormFactor.phone &&
                          _v3 &&
                          widget.root
                    ? 112
                    : 32,
              ),
            ),
          ],
        ],
      );
    },
  );

  /// 继续观看横幅（参考图）：玻璃圆角条，右端「第N集 2:13」。
  Widget _continueBanner(BuildContext context, WatchEntry entry) => Material(
    color: V3.glassCard,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: const BorderSide(color: V3.glassCardBorder),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => openPage<void>(
        context,
        (_) =>
            DetailPage(store: widget.store, drama: entry.drama, autoplay: true),
      ),
      splashColor: Colors.transparent,
      child: SizedBox(
        height: 50,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              const Icon(
                Icons.play_arrow_rounded,
                size: 21,
                color: Colors.white,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  '${tr('继续观看')} · ${entry.drama.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${tr('第 {0} 集', [entry.episode])} ${_clock(entry.position)}',
                style: const TextStyle(fontSize: 13, color: V3.textTertiary),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// 历史记录卡（手机 V3，参考图）：玻璃卡 + 海报（共N集角标）+
  /// 看到第N集/共M集 + 集内进度条 + 还剩/看过时间 + 播放/更多。
  Widget _recordCard(
    BuildContext context,
    WatchEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    // 参考图进度为本集内进度（第 2/119 集但条约八成），非集数比。
    final progress = entry.duration > 0
        ? entry.position / entry.duration
        : total > 0
        ? entry.episode / total
        : 0.0;
    final caption = total > 0 && entry.episode >= total && entry.finished
        ? tr('已看完')
        : total > 0
        ? tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total])
        : tr('看到第 {0} 集', [entry.episode]);
    final selected = selection?.contains(drama.id);
    return FocusRing(
      radius: 22,
      child: Material(
        color: V3.glassCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: V3.glassCardBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          onTap: selection == null
              ? () => openPage<void>(
                  context,
                  (_) => DetailPage(store: widget.store, drama: drama),
                )
              : () => _toggle(drama.id),
          onLongPress: selection == null
              ? () => setState(() => _selection = {drama.id})
              : null,
          splashColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                SizedBox(
                  width: 64,
                  height: 90,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      DramaCover(drama: drama, radius: 12, details: false),
                      if (total > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Color(0xB3000000)],
                              ),
                              borderRadius: BorderRadius.vertical(
                                bottom: Radius.circular(12),
                              ),
                            ),
                            child: Text(
                              tr('共 {0} 集', [total]),
                              maxLines: 1,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          color: V3.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: progress.clamp(0.0, 1.0),
                          minHeight: 3,
                          color: Colors.white,
                          backgroundColor: Colors.white.withValues(alpha: 0.18),
                          stopIndicatorColor: Colors.transparent,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${_remaining(entry)} · ${_watchedAt(entry.updatedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: V3.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (selected != null)
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 24,
                    color: selected ? Colors.white : V3.textTertiary,
                  )
                else ...[
                  IconButton(
                    tooltip: tr('继续观看'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => openPage<void>(
                      context,
                      (_) => DetailPage(
                        store: widget.store,
                        drama: drama,
                        autoplay: true,
                      ),
                    ),
                    icon: const Icon(
                      Icons.play_circle_outline_rounded,
                      size: 28,
                      color: V3.textSecondary,
                    ),
                  ),
                  IconButton(
                    tooltip: tr('编辑'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _selection = {drama.id}),
                    icon: const Icon(
                      Icons.more_horiz_rounded,
                      size: 22,
                      color: V3.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    final long = tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total]);
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: total > 0 && entry.episode >= total && entry.finished
          ? tr('已看完')
          : total > 0 && labelFits(context, long, width)
          ? long
          : tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      selected: selection?.contains(drama.id),
      onTap: selection == null
          ? () => openPage<void>(
              context,
              (_) => DetailPage(store: widget.store, drama: drama),
            )
          : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
          : null,
    );
  }
}
