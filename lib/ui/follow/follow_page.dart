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
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';
import '../widgets/tab_swipe.dart';
import '../v3/v3_tokens.dart';

typedef _View = ({
  List<Drama> follows,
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
    this.entryFocus,
    this.onExitUp,
  });
  final LocalStore store;
  final FollowUpdater? updater;

  /// tab 形态由壳层传入口节点与上边缘出口；TV「我的」
  /// 瓷砖 push 形态不传，内部自建节点并初始落焦，
  /// 上边缘回页首（见 _exitUp）。
  final FocusNode? entryFocus;
  final VoidCallback? onExitUp;

  @override
  State<FollowPage> createState() => _FollowPageState();
}

class _FollowPageState extends State<FollowPage> with ShellTabBarHider {
  // 批量选择时底部操作栏占位，手机悬浮底栏让位隐藏。
  @override
  bool get shellTabBarHidden => _selection != null;

  final _query = TextEditingController();
  final _ownEntry = FocusNode(debugLabel: 'follow-entry');
  final _searchFocus = FocusNode();
  final _refreshButton = FocusNode();
  final _editButton = FocusNode();
  final _entered = <Object>{};
  final _gridColumns = GridColumnsRef();
  var _tab = _FollowTab.all;
  var _finishedOnly = false;
  Set<String>? _selection;

  bool get _v3 => widget.store.v3Ui;

  FocusNode get _entry => widget.entryFocus ?? _ownEntry;

  /// 上边缘出口：tab 形态交壳层回侧栏；push 形态回页首
  /// 入口（首卡/搜索框/空态落点），不困死也不退页。
  void _exitUp() {
    final exit = widget.onExitUp;
    if (exit != null) {
      exit();
    } else if (focusNodeAttached(_entry)) {
      revealFocus(_entry);
    }
  }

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
  void initState() {
    super.initState();
    // 搜索框聚焦时禁用横向滑切，拖选文字/移光标不误切 tab。
    _searchFocus.addListener(_searchFocusChanged);
    // push 形态（TV「我的」瓷砖进来）初始落焦首卡/搜索框/
    // 空态落点；tab 形态焦点归壳层侧栏，不抢。
    if (widget.entryFocus == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        // 焦点还停在被盖住的「我的」瓷砖上也算没进本页，
        // 不能只看 primary 是否真实节点就放行。
        final primary = FocusManager.instance.primaryFocus;
        var inside = false;
        primary?.context?.visitAncestorElements((element) {
          if (element == context) {
            inside = true;
            return false;
          }
          return true;
        });
        if (!inside) ensureFocus(_entry);
      });
    }
  }

  void _searchFocusChanged() {
    if (mounted) setState(() {});
  }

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
    _searchFocus.removeListener(_searchFocusChanged);
    _ownEntry.dispose();
    _searchFocus.dispose();
    _query.dispose();
    _refreshButton.dispose();
    _editButton.dispose();
    super.dispose();
  }

  /// 切换状态 tab 的统一入口（胶囊点按/文字 tab/横向滑切共用）：
  /// 清除「已看完」过滤并回列表顶部，新 tab 从头看，不停在旧列表深处。
  void _selectTab(_FollowTab tab) {
    if (tab == _tab && !_finishedOnly) return;
    setState(() {
      _tab = tab;
      _finishedOnly = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final primary = PrimaryScrollController.maybeOf(context);
      if (primary == null) return;
      for (final position in primary.positions) {
        if (position.pixels > position.minScrollExtent) {
          position.jumpTo(position.minScrollExtent);
        }
      }
    });
  }

  TabSwipePreview _swipePreview(int delta) {
    final next = _tab.index + delta;
    if (next < 0 || next >= _FollowTab.values.length) {
      return TabSwipePreview(
        tr(delta > 0 ? '已是最后一个分类' : '已是第一个分类'),
        canSwitch: false,
      );
    }
    return TabSwipePreview(
      tr(switch (_FollowTab.values[next]) {
        _FollowTab.all => '全部',
        _FollowTab.want => '想看',
        _FollowTab.watching => '在看',
        _FollowTab.updates => '有更新',
      }),
    );
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) {
          revealFocus(target);
        } else {
          _exitUp();
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(_entry);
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

  Future<void> _refresh() {
    final active = _refreshing;
    if (active != null) return active;
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return Future.value();
    final task = _runRefresh(updater);
    _refreshing = task;
    return task.whenComplete(() {
      if (identical(_refreshing, task)) _refreshing = null;
    });
  }

  Future<void> _runRefresh(FollowUpdater updater) async {
    final result = await updater.refresh();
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
    // 单部取消追剧傻瓜化：不弹确认，直接取消 + SnackBar 撤销
    // （追剧状态原样恢复）；批量/整系列多季影响大，保留确认框。
    if (selected.length == 1 && ids.length == 1) {
      final id = ids.single;
      final drama = widget.store.favoritesAll
          .where((item) => item.id == id)
          .firstOrNull;
      final state = widget.store.following(id);
      final messenger = ScaffoldMessenger.of(context);
      await saveSetting(context, () => widget.store.removeFavorites(ids));
      if (!mounted) return;
      setState(() => _selection = null);
      _keepFocus(_entry);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            persist: false,
            content: Text(
              drama == null ? tr('已取消追剧') : tr('已取消追剧「{0}」', [drama.title]),
            ),
            action: drama == null
                ? null
                : SnackBarAction(
                    label: tr('撤销'),
                    onPressed: () => widget.store
                        .restoreFavorites([(drama: drama, state: state)])
                        .catchError(
                          (Object failure) => messenger.showSnackBar(
                            SnackBar(content: Text('$failure')),
                          ),
                        ),
                  ),
          ),
        );
      return;
    }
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
    _keepFocus(_entry);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      syncShellTabBar();
      final follows = widget.store.favorites;
      final entries = groupFollowedDramas(
        follows,
        stateOf: widget.store.following,
        watchOf: widget.store.watched,
      );
      final shown = [
        for (final entry in entries)
          if ((!_finishedOnly || _isFinished(entry)) &&
              _matchesTab(entry) &&
              matchesFollowEntry(entry, _query.text))
            entry,
      ];
      final view = (
        follows: follows,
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
    focusNode: focusNode ?? _searchFocus,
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

  bool _hasRefreshTargets(_View view) => view.follows.isNotEmpty;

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
      _hasRefreshTargets(view) ? () => _refresh() : null,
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
        child: Container(
          height: V3.chipHeight,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingH),
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: V3.fontChip,
              fontWeight: FontWeight.w600,
              color: selected ? V3.onPillWhite : V3.textSecondary,
            ),
          ),
        ),
      ),
    ),
  );

  /// 状态 tab 行：全部 / 想看 / 在看 / 有更新，真实过滤列表。
  Widget _tabsRow({required double inset}) => CapsuleScrollRow(
    selectedIndex: _finishedOnly ? -1 : _tab.index,
    padding: EdgeInsets.fromLTRB(inset, 2, inset, 8),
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
          selected: _tab == tab && !_finishedOnly,
          onTap: () => _selectTab(tab),
        ),
    ],
  );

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
          width: V3.headerCircleSize,
          height: V3.headerCircleSize,
          child: spinning
              ? const Padding(
                  padding: EdgeInsets.all(9),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: V3.textPrimary,
                  ),
                )
              : Icon(
                  icon,
                  size: 18,
                  color: onTap == null
                      ? V3.textPrimary.withValues(alpha: 0.35)
                      : V3.textPrimary,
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
            icon: Icons.arrow_back_rounded,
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
                      fontSize: V3.fontCardTitle,
                      fontWeight: FontWeight.w600,
                      color: V3.textTertiary,
                    ),
                  ),
                ],
              ),
              style: const TextStyle(
                fontSize: V3.fontTabTitle,
                fontWeight: FontWeight.w800,
                color: V3.textPrimary,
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
                  ? () => _refresh()
                  : null,
            ),
        ],
      ),
    );
  }

  /// 文字 tab + 白色下划线（参考图），替代胶囊 tab（仅手机 V3）。
  Widget _textTabs() => Padding(
    padding: const EdgeInsets.fromLTRB(0, 14, 0, 4),
    child: CapsuleScrollRow(
      selectedIndex: _finishedOnly ? -1 : _tab.index,
      padding: const EdgeInsets.symmetric(horizontal: 16),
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
              onTap: () => _selectTab(tab),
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
        // 顶栏行锁定位置（与首页顶栏同高同边距），不随内容
        // 滚动移位/消失；搜索/tab 等次级行仍随内容滚动。
        child: Column(
          children: [
            if (_v3 && selection == null)
              _v3Header(view)
            else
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
            Expanded(
              child: _content(
                context,
                view,
                inset: 16,
                header: [
                  if (_v3 && selection == null) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: _search(height: 40),
                    ),
                    _textTabs(),
                    _strip(),
                  ] else ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: _search(),
                    ),
                    if (_v3 && selection == null) _tabsRow(inset: 16),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      // 与历史批量栏一致走 ShellActionBar：底栏让位后按钮
      // 完整落在系统安全区上方（普通 SafeArea 在嵌套壳层里
      // 拿到 0，见 ShellActionBar 说明）。
      bottomNavigationBar: selection == null
          ? null
          : ShellActionBar(
              child: SizedBox(
                key: const ValueKey('follow-batch-bar'),
                height: 48,
                child: _unfollowButton(view),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) =>
        AppScope.formFactorOf(context) == FormFactor.pad
        ? remotePageKey(context, event)
        : KeyEventResult.ignored,
    child: _wideBody(context, view),
  );

  Widget _wideBody(BuildContext context, _View view) {
    // 头部控件在 LayoutBuilder 外构建，缩放只重排搜索框宽度（上游 09683df）。
    final title = _title(tr('追剧'), 28);
    final search = _search();
    final refresh = _refreshButtonFor(view);
    final edit = _editButtonFor(view);
    return Scaffold(
      backgroundColor: _v3 ? V3.bgPrimary : null,
      body: SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: 24,
          header: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: FadeSwitcher(
                  child: view.selection == null
                      ? Padding(
                          key: const ValueKey(false),
                          padding: const EdgeInsets.only(left: 12),
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              spacing: 8,
                              children: [
                                Expanded(child: title),
                                SizedBox(
                                  width: (constraints.maxWidth + 48 - 460)
                                      .clamp(140.0, 280.0),
                                  child: search,
                                ),
                                ?refresh,
                                edit,
                              ],
                            ),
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
            if (_v3 && view.selection == null) _tabsRow(inset: 24),
          ],
        ),
      ),
    );
  }

  Widget _television(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => remotePageKey(context, event, onUpEdge: _exitUp),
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
                                  focusNode: view.shown.isEmpty ? _entry : null,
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
            if (_v3 && view.selection == null) _tabsRow(inset: televisionInset),
          ],
        ),
      ),
    ),
  );

  /// 无追剧空态的 TV 焦点落点：头部搜索行此时不建，
  /// 入口节点改挂空态，push 进来/壳层下键都有处可落；
  /// 有追剧但筛选为空时入口在搜索框，不重复挂同一节点。
  Widget _emptyLanding(_View view, Widget child) =>
      view.follows.isEmpty && AppScope.of(context).television
      ? Focus(focusNode: _entry, child: child)
      : child;

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) {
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
    final delegate = AdaptivePosterGridDelegate.progress(
      context,
      columnsRef: _gridColumns,
    );
    final scroll = CustomScrollView(
      physics: pullable ? const AlwaysScrollableScrollPhysics() : null,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(top: top),
          sliver: SliverList.list(children: header),
        ),
        // 追剧按模块隔离：当前模块无追剧自动换源时标注来源模块。
        if (widget.store.favoritesAutoSwitchNote case final note?
            when view.follows.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
            sliver: SliverToBoxAdapter(
              child: Row(
                spacing: 5,
                children: [
                  const Icon(Icons.swap_horiz_rounded, size: 15),
                  Flexible(
                    child: Text(note, style: const TextStyle(fontSize: 13)),
                  ),
                ],
              ),
            ),
          ),
        if (view.shown.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _v3 && AppScope.formFactorOf(context) == FormFactor.phone
                ? _v3Empty(view)
                : _emptyLanding(
                    view,
                    FadeSwitcher(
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
                  ),
          )
        else ...[
          for (final (label, dramas) in sections) ...[
            if (label != null)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 10),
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
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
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
                gridDelegate: delegate,
                itemCount: dramas.length,
                itemBuilder: (context, index) {
                  final entry = dramas[index];
                  return Focus(
                    key: ValueKey(entry.key),
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => wrapGridRow(
                      index,
                      _gridColumns.value,
                      dramas.length,
                      event,
                    ),
                    child: EnterOnce(
                      id: entry.key,
                      played: _entered,
                      index: index,
                      child: _poster(
                        context,
                        entry,
                        view.selection,
                        focusNode: entry == first ? _entry : null,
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
                  ? 110 + ShellTabBar.bottomInsetOf(context)
                  : 32,
            ),
          ),
        ],
      ],
    );
    final body = pullable
        ? PullRefresh(onRefresh: () => _refresh(), child: scroll)
        : scroll;
    // 左右滑切状态 tab：与竖向滚动/下拉刷新按方向分流，
    // 内部胶囊行横滚优先于滑切；编辑多选、搜索聚焦时禁用，
    // 左边缘 24dp 不触发防撞系统返回。TV 遥控/PC 鼠标不触发。
    return HorizontalTabSwipe(
      enabled: view.selection == null && !_searchFocus.hasFocus,
      preview: _swipePreview,
      onSwipe: (delta) {
        final next = _tab.index + delta;
        if (next >= 0 && next < _FollowTab.values.length) {
          _selectTab(_FollowTab.values[next]);
        }
      },
      child: body,
    );
  }

  Widget _poster(
    BuildContext context,
    FollowEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.displayDrama;
    final watch = widget.store.watched(drama.id);
    final total = drama.displayEpisodes;
    final String caption;
    String? longCaption;
    if (watch == null) {
      caption = drama.episodeLabel.isNotEmpty
          ? tr('未观看 · {0}', [drama.episodeLabel])
          : tr('未观看');
    } else if (total > 0 && watch.episode >= total && watch.finished) {
      caption = tr('已看完');
    } else {
      caption = tr('看到第 {0} 集', [watch.episode]);
      if (total > 0) {
        longCaption = tr('看到第 {0} 集 / {1}', [
          watch.episode,
          drama.episodeLabel,
        ]);
      }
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
      focusNode: focusNode,
      progress: watch != null && total > 0 ? watch.episode / total : 0,
      caption: caption,
      longCaption: longCaption,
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
