import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../follow_list.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../reserve/reserve_page.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/label_fit.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';
import '../v3/v3_tokens.dart';

typedef _View = ({
  List<Drama> follows,
  List<SourceSite> sources,
  String source,
  List<FollowEntry> shown,
  Set<String>? selection,
});

/// 追剧状态 tab（短剧之家）：全部 / 想看（未观看）/ 在看 / 有更新。
enum _FollowTab { all, want, watching, updates }

class FollowPage extends StatefulWidget {
  const FollowPage({
    super.key,
    required this.store,
    this.updater,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final FollowUpdater? updater;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  State<FollowPage> createState() => _FollowPageState();
}

class _FollowPageState extends State<FollowPage> {
  final _query = TextEditingController();
  final _refreshButton = FocusNode();
  final _editButton = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  var _tab = _FollowTab.all;
  var _finishedOnly = false;
  Set<String>? _selection;

  bool get _v3 => widget.store.v3Ui;

  bool _matchesTab(FollowEntry entry) => switch (_tab) {
    _FollowTab.all => true,
    _FollowTab.updates => entry.hasUpdates,
    _FollowTab.want => entry.followedIds.every(
      (id) => widget.store.watched(id) == null,
    ),
    _FollowTab.watching => entry.followedIds.any(
      (id) => widget.store.watched(id) != null,
    ),
  };
  bool _isFinished(FollowEntry entry) => entry.followedDramas.any((drama) {
    final watch = widget.store.watched(drama.id);
    return watch != null &&
        watch.finished &&
        (drama.episodes <= 0 || watch.episode >= drama.episodes);
  });

  Future<void>? _refreshing;
  late Listenable _listenable = _buildListenable();

  Listenable _buildListenable() => Listenable.merge([
    widget.store,
    _query,
    if (widget.updater != null) widget.updater!,
  ]);

  @override
  void didUpdateWidget(FollowPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store ||
        oldWidget.updater != widget.updater) {
      _listenable = _buildListenable();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _refreshButton.dispose();
    _editButton.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) {
          revealFocus(target);
        } else {
          widget.onExitUp();
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(widget.entryFocus);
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

  Future<void> _refresh(String source) {
    final active = _refreshing;
    if (active != null) return active;
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return Future.value();
    final task = _runRefresh(updater, source);
    _refreshing = task;
    return task.whenComplete(() {
      if (identical(_refreshing, task)) _refreshing = null;
    });
  }

  Future<void> _runRefresh(FollowUpdater updater, String source) async {
    final result = await updater.refresh(
      source: source.isEmpty ? null : source,
    );
    if (!mounted) return;
    final String message;
    if (result.cancelled) {
      message = result.updated > 0
          ? tr('已停止，发现 {0} 部有更新', [result.updated])
          : tr('已停止检查更新');
    } else if (result.checked == 0) {
      message = tr('当前追剧无需检查更新');
    } else if (result.updated > 0) {
      message = result.failed > 0
          ? tr('发现 {0} 部有更新，{1} 部检查失败', [result.updated, result.failed])
          : tr('发现 {0} 部追剧有更新', [result.updated]);
    } else if (result.failed == result.checked) {
      message = tr('检查更新失败，请稍后再试');
    } else if (result.failed > 0) {
      message = tr('暂无更新，{0} 部检查失败', [result.failed]);
    } else {
      message = tr('已检查 {0} 部追剧，暂无更新', [result.checked]);
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _open(FollowEntry entry) {
    if (entry.hasUpdates) {
      saveSetting(
        context,
        () => widget.store.markUpdatesReadBatch(entry.followedIds),
      );
    }
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: entry.displayDrama),
    );
  }

  Future<void> _unfollow(List<FollowEntry> selected) async {
    final ids = {for (final entry in selected) ...entry.followedIds};
    if (ids.isEmpty) return;
    final hasSeries = ids.length > selected.length;
    final title = !hasSeries
        ? tr('取消追剧 {0} 部？', [ids.length])
        : selected.length == 1
        ? tr('取消追剧该系列（共 {0} 季）？', [ids.length])
        : tr('取消追剧 {0} 项（共 {1} 季）？', [selected.length, ids.length]);
    final content = hasSeries ? tr('将取消所选系列中全部已追季，观看记录会保留。') : tr('观看记录会保留。');
    final colors = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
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
              child: Text(tr('取消追剧')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeFavorites(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    _keepFocus(widget.entryFocus);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      final follows = widget.store.favorites;
      final sources = followedSources(follows);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final entries = groupFollowedDramas(
        follows,
        stateOf: widget.store.following,
        watchOf: widget.store.watched,
      );
      final shown = [
        for (final entry in entries)
          if ((source.isEmpty || entry.source == source) &&
              (!_finishedOnly || _isFinished(entry)) &&
              _matchesTab(entry) &&
              matchesFollowEntry(entry, _query.text))
            entry,
      ];
      final view = (
        follows: follows,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.key,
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

  Set<String> _ids(_View view) => {for (final entry in view.shown) entry.key};

  Widget _search({FocusNode? focusNode, double height = 40}) => SearchField(
    hint: tr('搜索追剧'),
    height: height,
    controller: _query,
    focusNode: focusNode,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async {
      final entries = groupFollowedDramas(
        widget.store.favorites,
        stateOf: widget.store.following,
        watchOf: widget.store.watched,
      );
      return {
        for (final entry in entries)
          if (matchesFollowEntry(entry, query)) entry.displayDrama.title,
      }.toList();
    },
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

  bool _hasRefreshTargets(_View view) => view.source.isEmpty
      ? view.follows.isNotEmpty
      : view.follows.any((drama) => drama.source == view.source);

  Widget? _refreshButtonFor(_View view, {bool icon = true}) {
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return null;
    if (updater.manualRefreshing) {
      final total = updater.manualTotal;
      final label = total > 0
          ? tr('检查中 {0}/{1}', [updater.manualCompleted, total])
          : tr('检查中');
      return FocusRing(
        radius: 20,
        child: TextButton.icon(
          focusNode: _refreshButton,
          onPressed: updater.cancelRefresh,
          icon: const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          label: Text(label),
        ),
      );
    }
    return _textButton(
      tr('刷新'),
      _hasRefreshTargets(view) ? () => _refresh(view.source) : null,
      icon: icon ? Icons.refresh_rounded : null,
      focusNode: _refreshButton,
    );
  }

  Widget _editButtonFor(_View view, {bool icon = true}) => _textButton(
    tr('编辑'),
    view.shown.isEmpty ? null : _startEditing,
    icon: icon ? Icons.check_box_outlined : null,
    focusNode: _editButton,
  );

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _unfollowButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    final selected = [
      for (final entry in view.shown)
        if (selection.contains(entry.key)) entry,
    ];
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selected.isEmpty ? null : () => _unfollow(selected),
        icon: const Icon(Icons.bookmark_remove_outlined, size: 18),
        label: Text(tr('取消追剧')),
      ),
    );
  }

  // 宽屏头部已有 × 退出编辑，不再重复放「完成」；电视无 ×，保留。
  List<Widget> _editActions(_View view, {bool done = true}) => [
    _selectAll(view),
    _unfollowButton(view),
    if (done) _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(String text, double size) => Semantics(
    header: true,
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
    ),
  );

  /// 胶囊 tab：选中白底黑字，未选中深色玻璃白字（短剧之家）。
  Widget _pill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Key? key,
  }) => FocusRing(
    radius: 999,
    child: Material(
      key: key,
      color: selected ? V3.pillWhite : V3.glassCard,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? Colors.transparent : V3.glassCardBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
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

  Widget _sourceChip(String id, String label, _View view) => _v3
      ? _pill(
          key: ValueKey('follow-source-$id'),
          label: label,
          selected: view.source == id,
          onTap: () => setState(() => _source = id),
        )
      : FocusRing(
          radius: 8,
          child: ChoiceChip(
            key: ValueKey('follow-source-$id'),
            label: Text(label),
            showCheckmark: false,
            selected: view.source == id,
            onSelected: (_) => setState(() => _source = id),
          ),
        );

  /// 状态 tab 行：全部 / 想看 / 在看 / 有更新，真实过滤列表。
  Widget _tabsRow({required double inset}) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: EdgeInsets.fromLTRB(inset, 2, inset, 8),
    child: Row(
      spacing: 8,
      children: [
        for (final (tab, label) in [
          (_FollowTab.all, tr('全部')),
          (_FollowTab.want, tr('想看')),
          (_FollowTab.watching, tr('在看')),
          (_FollowTab.updates, tr('有更新')),
        ])
          _pill(
            key: ValueKey('follow-tab-${tab.name}'),
            label: label,
            selected: _tab == tab,
            onTap: () => setState(() => _tab = tab),
          ),
      ],
    ),
  );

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

  /// 参考图圆形钮：黑 40% 圆底 + 白图标（返回/刷新）。
  Widget _circleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool spinning = false,
  }) => Tooltip(
    message: tooltip,
    child: Material(
      color: V3.circleButton,
      shape: const CircleBorder(side: BorderSide(color: V3.glassCardBorder)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.transparent,
        child: SizedBox(
          width: 40,
          height: 40,
          child: spinning
              ? const Padding(
                  padding: EdgeInsets.all(11),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Icon(
                  icon,
                  size: 20,
                  color: onTap == null
                      ? Colors.white.withValues(alpha: 0.35)
                      : Colors.white,
                ),
        ),
      ),
    ),
  );

  /// 手机 V3 头部：返回圆钮 +「追剧 · N」+ 刷新圆钮（参考图）。
  /// 编辑入口改为长按海报（_poster onMore），头部不再放文字按钮。
  Widget _v3Header(_View view) {
    final updater = widget.updater;
    final refreshing = updater?.manualRefreshing ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          _circleButton(
            icon: Icons.arrow_back_ios_new_rounded,
            tooltip: tr('返回'),
            onTap: () => AppShellState.of(context)?.selectTab(AppTab.explore),
          ),
          const SizedBox(width: 12),
          Semantics(
            header: true,
            child: Text.rich(
              TextSpan(
                text: tr('追剧'),
                children: [
                  TextSpan(
                    text: '  ·  ${view.follows.length}',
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
          const Spacer(),
          if (updater != null && updater.supportsRefresh)
            _circleButton(
              icon: Icons.refresh_rounded,
              tooltip: refreshing ? tr('停止检查') : tr('刷新'),
              spinning: refreshing,
              onTap: refreshing
                  ? updater.cancelRefresh
                  : _hasRefreshTargets(view)
                  ? () => _refresh(view.source)
                  : null,
            ),
        ],
      ),
    );
  }

  /// 本机/红果分段：选中灰底白字，未选中透明灰字（参考图）。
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

  /// 文字 tab + 白色下划线（参考图），替代胶囊 tab（仅手机 V3）。
  Widget _textTabs() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
    child: Row(
      spacing: 28,
      children: [
        for (final (tab, label) in [
          (_FollowTab.all, tr('全部')),
          (_FollowTab.want, tr('想看')),
          (_FollowTab.watching, tr('在看')),
          (_FollowTab.updates, tr('有更新')),
        ])
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('follow-tab-${tab.name}'),
              onTap: () => setState(() {
                _tab = tab;
                _finishedOnly = false;
              }),
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: _tab == tab && !_finishedOnly
                          ? FontWeight.w800
                          : FontWeight.w600,
                      color: _tab == tab && !_finishedOnly
                          ? Colors.white
                          : V3.textTertiary,
                    ),
                  ),
                  const SizedBox(height: 5),
                  AnimatedContainer(
                    duration: V3.medium,
                    curve: V3.ease,
                    width: 18,
                    height: 3,
                    decoration: BoxDecoration(
                      color: _tab == tab && !_finishedOnly
                          ? Colors.white
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  /// 已看完 / 预约下一季双入口玻璃条（参考图）。
  Widget _strip() {
    Widget entry(IconData icon, String label, VoidCallback onTap) => Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          splashColor: Colors.transparent,
          highlightColor: Colors.white.withValues(alpha: 0.05),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: V3.textSecondary),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: V3.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          color: V3.glassCard,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: V3.glassCardBorder),
        ),
        child: Row(
          children: [
            entry(
              Icons.check_circle_outline_rounded,
              tr('已看完'),
              () => setState(() => _finishedOnly = !_finishedOnly),
            ),
            Container(width: 1, height: 24, color: V3.glassCardBorder),
            entry(
              Icons.event_available_outlined,
              tr('预约下一季'),
              () => openPage<void>(
                context,
                (_) => ReservePage(store: widget.store),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 空态（参考图）：大书签描边图标 + 标题 + 引导文案，无圆底。
  Widget _v3Empty(_View view) {
    final empty = view.follows.isEmpty;
    final message = empty
        ? missingSourceHint(
                widget.store.missingSourceRecords().follows,
                tr('部追剧'),
              ) ??
              (widget.store.canBrowse
                  ? tr('去发现页，挑一部喜欢的短剧。')
                  : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
        : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 40, 32, 90),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              empty ? Icons.bookmark_border_rounded : Icons.search_off_rounded,
              size: 46,
              color: Colors.white,
            ),
            const SizedBox(height: 18),
            Text(
              empty ? tr('还没有追剧') : tr('没有匹配的追剧'),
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
    return Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      body: SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: 16,
          header: [
            if (_v3 && selection == null) ...[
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
              _textTabs(),
              _strip(),
            ] else ...[
              FadeSwitcher(
                child: selection == null
                    ? PageHeader(
                        key: const ValueKey(false),
                        title: tr('追剧'),
                        actions: [
                          ?_refreshButtonFor(view, icon: false),
                          _editButtonFor(view, icon: false),
                        ],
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
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _search(),
              ),
              ?_sources(view, inset: 16, scroll: true),
              if (_v3 && selection == null) _tabsRow(inset: 16),
            ],
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(height: 48, child: _unfollowButton(view)),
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
                child: FadeSwitcher(
                  child: view.selection == null
                      ? Padding(
                          key: const ValueKey(false),
                          padding: const EdgeInsets.only(left: 12),
                          child: Row(
                            spacing: 8,
                            children: [
                              Expanded(child: _title(tr('追剧'), 28)),
                              SizedBox(
                                width: (constraints.maxWidth - 460).clamp(
                                  140.0,
                                  280.0,
                                ),
                                child: _search(),
                              ),
                              ?_refreshButtonFor(view),
                              _editButtonFor(view),
                            ],
                          ),
                        )
                      : Row(
                          key: const ValueKey(true),
                          spacing: 8,
                          children: [
                            IconButton(
                              tooltip: tr('退出编辑'),
                              onPressed: _finishEditing,
                              icon: const Icon(Icons.close_rounded),
                            ),
                            Expanded(
                              child: _title(
                                tr('已选择 {0} 部', [view.selection!.length]),
                                28,
                              ),
                            ),
                            ..._editActions(view, done: false),
                          ],
                        ),
                ),
              ),
            ),
          ),
          ?_sources(view, inset: 24),
          if (_v3 && view.selection == null) _tabsRow(inset: 24),
        ],
      ),
    ),
  );

  Widget _television(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      final moved = FocusManager.instance.primaryFocus?.focusInDirection(
        TraversalDirection.up,
      );
      if (moved != true) widget.onExitUp();
      return KeyEventResult.handled;
    },
    child: Scaffold(
      body: SafeArea(
        top: false,
        child: _content(
          context,
          view,
          inset: televisionInset,
          top: 14,
          header: [
            if (view.follows.isNotEmpty || view.selection != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  8,
                ),
                child: SizedBox(
                  height: 48,
                  child: FadeSwitcher(
                    child: Row(
                      key: ValueKey(view.selection == null),
                      spacing: 12,
                      children: view.selection == null
                          ? [
                              SizedBox(
                                width: 260,
                                child: _search(
                                  focusNode: view.shown.isEmpty
                                      ? widget.entryFocus
                                      : null,
                                ),
                              ),
                              const Spacer(),
                              ?_refreshButtonFor(view),
                              _editButtonFor(view),
                            ]
                          : [
                              Expanded(
                                child: _title(
                                  tr('已选择 {0} 部', [view.selection!.length]),
                                  24,
                                ),
                              ),
                              ..._editActions(view),
                            ],
                    ),
                  ),
                ),
              ),
            ?_sources(view, inset: televisionInset),
            if (_v3 && view.selection == null) _tabsRow(inset: televisionInset),
          ],
        ),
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
      final updated = [
        for (final entry in view.shown)
          if (entry.hasUpdates) entry,
      ];
      final rest = [
        for (final entry in view.shown)
          if (!entry.hasUpdates) entry,
      ];
      final sections = <(String?, List<FollowEntry>)>[
        if (_tab == _FollowTab.updates)
          if (view.shown.isNotEmpty) (null, view.shown) else ...[]
        else ...[
          if (updated.isNotEmpty) (tr('有更新'), updated),
          if (rest.isNotEmpty) (updated.isEmpty ? null : tr('其他追剧'), rest),
        ],
      ];
      final first = view.shown.isEmpty
          ? null
          : (updated.firstOrNull ?? rest.first);
      final pullable =
          !AppScope.of(context).television &&
          view.selection == null &&
          widget.updater?.supportsRefresh == true &&
          _hasRefreshTargets(view);
      final scroll = CustomScrollView(
        physics: pullable ? const AlwaysScrollableScrollPhysics() : null,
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
                        key: ValueKey(view.follows.isEmpty),
                        title: view.follows.isEmpty
                            ? tr('还没有追剧')
                            : tr('没有匹配的追剧'),
                        message: view.follows.isEmpty
                            ? missingSourceHint(
                                    widget.store.missingSourceRecords().follows,
                                    tr('部追剧'),
                                  ) ??
                                  (widget.store.canBrowse
                                      ? null
                                      : tr(
                                          '当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。',
                                        ))
                            : null,
                        icon: view.follows.isEmpty
                            ? Icons.bookmark_border_rounded
                            : Icons.search_off_rounded,
                      ),
                    ),
            )
          else ...[
            for (final (label, dramas) in sections) ...[
              if (label != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset + 4, 12, inset, 10),
                  sliver: SliverToBoxAdapter(
                    child: Semantics(
                      header: true,
                      child: Text.rich(
                        TextSpan(
                          text: label,
                          children: [
                            TextSpan(
                              text: '  ${dramas.length}',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  label == null ? 12 : 0,
                  inset,
                  0,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: runGap,
                    mainAxisExtent: ProgressPoster.extentFor(context, tile),
                  ),
                  itemCount: dramas.length,
                  itemBuilder: (context, index) {
                    final entry = dramas[index];
                    return Focus(
                      key: ValueKey(entry.key),
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) =>
                          wrapGridRow(index, columns, dramas.length, event),
                      child: EnterOnce(
                        id: entry.key,
                        played: _entered,
                        index: index,
                        child: _poster(
                          context,
                          entry,
                          tile,
                          view.selection,
                          focusNode: entry == first ? widget.entryFocus : null,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            SliverPadding(
              padding: EdgeInsets.only(
                // 手机悬浮底栏压在内容上，底部留白避开胶囊栏+搜索圆钮。
                bottom: AppScope.of(context).television
                    ? 27
                    : AppScope.formFactorOf(context) == FormFactor.phone && _v3
                    ? 112
                    : 32,
              ),
            ),
          ],
        ],
      );
      return pullable
          ? PullRefresh(onRefresh: () => _refresh(view.source), child: scroll)
          : scroll;
    },
  );

  Widget _poster(
    BuildContext context,
    FollowEntry entry,
    double width,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.displayDrama;
    final watch = widget.store.watched(drama.id);
    final total = drama.episodes;
    final String caption;
    if (watch == null) {
      caption = total > 0 ? tr('未观看 · 共 {0} 集', [total]) : tr('未观看');
    } else if (total > 0 && watch.episode >= total && watch.finished) {
      caption = tr('已看完');
    } else {
      final long = tr('看到第 {0} 集 / 共 {1} 集', [watch.episode, total]);
      caption = total > 0 && labelFits(context, long, width)
          ? long
          : tr('看到第 {0} 集', [watch.episode]);
    }
    final cornerBadge = entry.isSeries
        ? (
            entry.watchingSeason != null
                ? tr('在看第{0}季', [entry.watchingSeason!])
                : tr('未观看'),
            tr('共{0}季', [entry.seasonCount]),
          )
        : null;
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: watch != null && total > 0 ? watch.episode / total : 0,
      caption: caption,
      tag: SourceSite.byId(drama.source).name,
      badge: entry.updateBadge,
      cornerBadge: cornerBadge,
      selected: selection?.contains(entry.key),
      onTap: selection == null ? () => _open(entry) : () => _toggle(entry.key),
      onMore: selection == null
          ? () => setState(() => _selection = {entry.key})
          : null,
    );
  }
}
