import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart';
import '../calendar/calendar_page.dart';
import '../calendar/source_features.dart';
import '../ranking/ranking_page.dart';
import '../swipe/swipe_feed_page.dart';
import '../theme/motion.dart';
import '../detail/detail_page.dart';
import '../modules/modules_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../v3/v3_header.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/pill_button.dart';
import '../widgets/source_bar.dart';
import '../widgets/status_view.dart';
import '../widgets/tab_swipe.dart';
import 'explore_hero.dart';
import 'source_actions.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key, required this.store, this.initialTabId});
  final LocalStore store;

  /// 打开时先选中的分类 tab（首页分类入口直达）；为空按默认推荐/全部。
  final String? initialTabId;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage> {
  ExploreFeed? _explore;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);
  PageController? _pager;
  String? _pagerSource;

  /// 程序化切页（点分类后 _follow 跟随）的防重入守卫：
  /// 同目标在途时不重复 animate。清守卫只由发起方按代次
  /// 释放（animate 完成），手指接管/换源作废并递增代次，
  /// 旧一轮迟到的完成释放不清新一轮同目标守卫。
  int? _pagerTarget;
  int _pagerTargetGeneration = 0;
  bool _paged = false;
  bool _dragging = false;
  bool _wasPaged = false;
  String _shown = '';

  /// 各分类滚动位置（非分页模式共用一个控制器时按 tab 存；
  /// 分页模式每页独立控制器，dispose 后靠此恢复）。
  final _tabOffsets = <String, double>{};
  bool _initialTabApplied = false;
  final _selectedTabFocus = FocusNode(debugLabel: 'explore-selected-tab');
  final _firstTileFocus = FocusNode(debugLabel: 'explore-first-tile');
  bool _pendingFirstTile = false;

  /// 返回拦截已用过一次：第一次返回只回分类列（哪怕焦点
  /// 已经在分类列也停住），第二次才退页。焦点离开分类列
  /// 后复位，下次返回重新先回分类列。只看当前焦点判断会
  /// 在「上键已回分类列」时第一次返回就直接退页。
  bool _backToCategoryUsed = false;
  // TV/平板分类页显式焦点链：顶栏 → 分类胶囊 → 筛选 →
  // Hero → 网格，逐区走，不靠几何遍历乱跳（第二图问题）。
  final _headerSource = FocusNode(debugLabel: 'explore-source');
  final _headerSearch = FocusNode(debugLabel: 'explore-search');
  final _headerHide = FocusNode(debugLabel: 'explore-hide');
  final _headerSwipe = FocusNode(debugLabel: 'explore-swipe');
  final _headerRanking = FocusNode(debugLabel: 'explore-ranking');
  final _heroPlay = FocusNode(debugLabel: 'explore-hero-play');
  final _heroDetail = FocusNode(debugLabel: 'explore-hero-detail');
  final _tabFocus = <String, FocusNode>{};
  final _filterFocus = <String, FocusNode>{};

  /// 页脚重试钮 TV 六键链（每分类一格，分页并存不共用节点）：
  /// 网格末行下键落重试钮、上键/ error 消失回原末行格。
  final _footerRetryFocus = <String, FocusNode>{};
  final _gridFocusHandles = <String, DramaGridFocusHandle>{};
  final _footerReturnIndex = <String, int>{};

  FocusNode _footerRetryNode(String tabId) => _footerRetryFocus.putIfAbsent(
    tabId,
    () => FocusNode(debugLabel: 'explore-footer-retry-$tabId'),
  );

  DramaGridFocusHandle _gridHandle(String tabId) =>
      _gridFocusHandles.putIfAbsent(tabId, DramaGridFocusHandle.new);

  /// 网格末行下键：error 态才落重试钮（未构建先滚页脚出来
  /// 再落焦，落不成回原格）；无 error 返回 false 原地停住。
  bool _footerDown(String tabId, DramaFeed feed, int index) {
    if (feed.error.isEmpty || feed.loadingMore) return false;
    _footerReturnIndex[tabId] = index;
    final node = _footerRetryNode(tabId);
    if (focusNodeAttached(node)) {
      revealFocus(node);
    } else {
      final handle = _gridHandle(tabId);
      ensureFocus(
        node,
        scrollIntoView: () => handle.scrollGrid(1),
        fallback: () => handle.focusIndex(index),
      );
    }
    return true;
  }

  void _footerUp(String tabId) {
    final handle = _gridHandle(tabId);
    handle.focusIndex(_footerReturnIndex[tabId] ?? 0);
  }

  /// 筛选组上次停留下标：组间上下按记忆落点，
  /// 不再每次回首值（first value）丢位置。
  final _filterIndex = <String, int>{};

  FocusNode _tabNode(String id) => id == _explore?.tab.id
      ? _selectedTabFocus
      : _tabFocus.putIfAbsent(
          id,
          () => FocusNode(debugLabel: 'explore-tab-$id'),
        );

  FocusNode _filterNode(String key) => _filterFocus.putIfAbsent(
    key,
    () => FocusNode(debugLabel: 'explore-filter-$key'),
  );

  bool get _remote {
    final form = AppScope.formFactorOf(context);
    return form == FormFactor.pad || form == FormFactor.television;
  }

  void _focus(FocusNode node) {
    if (focusNodeAttached(node)) revealFocus(node);
  }

  /// 分类胶囊下键：筛选首钮 → Hero 立即播放 → 网格首图。
  void _tabDown() {
    final filters = _explore?.tab.filters ?? const [];
    for (final group in filters) {
      if (group.values.isEmpty) continue;
      final at = (_filterIndex[group.key] ?? 0).clamp(
        0,
        group.values.length - 1,
      );
      final node = _filterFocus['${group.key}=${group.values[at].value}'];
      if (focusNodeAttached(node)) {
        revealFocus(node!);
        return;
      }
    }
    if (focusNodeAttached(_heroPlay)) {
      revealFocus(_heroPlay);
    } else {
      _focus(_firstTileFocus);
    }
  }

  void _tabUp() {
    if (focusNodeAttached(_headerSource)) {
      revealFocus(_headerSource);
    } else {
      // TV 分类胶囊上键回壳层顶功能区（站源首钮）。
      AppShellState.of(context)?.focusTopFunctional();
    }
  }

  void _exitLeft() {
    // 平板/TV 左边缘都回侧栏发现钮（TV 壳层已是左侧栏）。
    AppShellState.of(context)?.focusSideHome();
  }

  /// 壳层顶功能区下键进内容：落选中分类胶囊，无胶囊时
  /// 落网格第一张图；都没有返回 false 交壳层兜底。
  bool focusCategoryEntry() {
    if (focusNodeAttached(_selectedTabFocus)) {
      revealFocus(_selectedTabFocus);
      return true;
    }
    if (focusNodeAttached(_firstTileFocus)) {
      revealFocus(_firstTileFocus);
      return true;
    }
    return false;
  }

  /// 顶栏/Hero/筛选区的方向键（胶囊与网格各自处理后
  /// 不会冒泡到这里）。
  KeyEventResult _onRemoteKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || !_remote) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final primary = FocusManager.instance.primaryFocus;
    // 弹窗/输入框抢键边界：页面段表让位。
    final primaryContext = primary?.context;
    if (pageRouteCovered(context) ||
        (primaryContext != null && focusedTextField() != null)) {
      return KeyEventResult.ignored;
    }
    if (primary == null || primary is FocusScopeNode) {
      // 冷启动/返回悬空：第一下先落分类胶囊。
      if (focusNodeAttached(_selectedTabFocus)) {
        revealFocus(_selectedTabFocus);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final down = key == LogicalKeyboardKey.arrowDown;
    final up = key == LogicalKeyboardKey.arrowUp;
    final left = key == LogicalKeyboardKey.arrowLeft;
    final right = key == LogicalKeyboardKey.arrowRight;
    if (!down && !up && !left && !right) return KeyEventResult.ignored;
    final header = [
      _headerSource,
      _headerSearch,
      _headerHide,
      _headerSwipe,
      _headerRanking,
    ].where((node) => focusNodeAttached(node)).toList();
    final headerAt = header.indexOf(primary);
    if (headerAt >= 0) {
      if (down) {
        _focus(_selectedTabFocus);
      } else if (right) {
        if (headerAt + 1 < header.length) {
          revealFocus(header[headerAt + 1]);
        } else {
          AppShellState.of(context)?.focusSideCalendar();
        }
      } else if (left) {
        if (headerAt > 0) {
          revealFocus(header[headerAt - 1]);
        } else {
          _exitLeft();
        }
      }
      return KeyEventResult.handled;
    }
    if (primary == _heroPlay || primary == _heroDetail) {
      if (right && primary == _heroPlay) _focus(_heroDetail);
      if (left && primary == _heroDetail) _focus(_heroPlay);
      if (left && primary == _heroPlay) _exitLeft();
      if (down) _focus(_firstTileFocus);
      if (up) _focus(_selectedTabFocus);
      return KeyEventResult.handled;
    }
    // 筛选胶囊：组内左右、组间上下，首组上回分类胶囊，
    // 末组下进 Hero/网格。
    final filters = _explore?.tab.filters ?? const [];
    for (var g = 0; g < filters.length; g++) {
      final group = filters[g];
      for (var i = 0; i < group.values.length; i++) {
        if (_filterFocus['${group.key}=${group.values[i].value}'] != primary) {
          continue;
        }
        _filterIndex[group.key] = i;
        if (right && i + 1 < group.values.length) {
          _focus(_filterNode('${group.key}=${group.values[i + 1].value}'));
        } else if (left) {
          if (i > 0) {
            _focus(_filterNode('${group.key}=${group.values[i - 1].value}'));
          } else {
            _exitLeft();
          }
        } else if (down) {
          if (g + 1 < filters.length && filters[g + 1].values.isNotEmpty) {
            final next = filters[g + 1];
            final at = (_filterIndex[next.key] ?? 0).clamp(
              0,
              next.values.length - 1,
            );
            _focus(_filterNode('${next.key}=${next.values[at].value}'));
          } else if (focusNodeAttached(_heroPlay)) {
            revealFocus(_heroPlay);
          } else {
            _focus(_firstTileFocus);
          }
        } else if (up) {
          if (g > 0 && filters[g - 1].values.isNotEmpty) {
            final prev = filters[g - 1];
            final at = (_filterIndex[prev.key] ?? 0).clamp(
              0,
              prev.values.length - 1,
            );
            _focus(_filterNode('${prev.key}=${prev.values[at].value}'));
          } else {
            _focus(_selectedTabFocus);
          }
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _selectedTabFocusChanged() {
    if (!_selectedTabFocus.hasFocus) _backToCategoryUsed = false;
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_recordScrollOffset);
    _selectedTabFocus.addListener(_selectedTabFocusChanged);
  }

  void _recordScrollOffset() {
    if (_paged || _shown.isEmpty || !_scroll.hasClients) return;
    final position = _scroll.position;
    final saved = _tabOffsets[_shown] ?? 0;
    // 内容临时变矮被钳制到底部时不覆盖已存的深处位置。
    if (position.maxScrollExtent < saved &&
        position.pixels >= position.maxScrollExtent) {
      return;
    }
    _tabOffsets[_shown] = position.pixels;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_explore == null) {
      _explore = ExploreFeed(AppScope.of(context).repository, widget.store);
      final initial = widget.initialTabId;
      if (initial != null) _explore!.select(initial);
    }
  }

  @override
  void dispose() {
    _explore?.dispose();
    _pager?.dispose();
    _scroll.removeListener(_recordScrollOffset);
    _scroll.dispose();
    _search.dispose();
    _selectedTabFocus.removeListener(_selectedTabFocusChanged);
    _selectedTabFocus.dispose();
    _firstTileFocus.dispose();
    for (final node in [
      _headerSource,
      _headerSearch,
      _headerHide,
      _headerSwipe,
      _headerRanking,
      _heroPlay,
      _heroDetail,
      ..._tabFocus.values,
      ..._filterFocus.values,
      ..._footerRetryFocus.values,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.tab.id]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh =>
      _paged ? _pages[_explore?.tab.id]?.refresh : _refreshKey;

  Future<void> refresh() async {
    _tabOffsets.remove(_shown);
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await _explore?.refresh();
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
    if (scroll.offset <= 0) {
      unawaited(_activeRefresh?.currentState?.show());
      return;
    }
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _selectTab(String id) {
    // 分类 OK：焦点落第一张图（TV/平板遥控形态）。
    final remote =
        AppScope.of(context).television ||
        AppScope.formFactorOf(context) == FormFactor.pad;
    if (remote) _pendingFirstTile = true;
    if (id != _explore!.tab.id) {
      _explore!.select(id);
      return;
    }
    if (remote) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && focusNodeAttached(_firstTileFocus)) {
          _pendingFirstTile = false;
          _firstTileFocus.requestFocus();
        }
      });
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    unawaited(
      scroll.animateTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _open(Drama drama, {bool autoplay = false}) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
  );

  String _tabName(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id || tab.id == recommendTab.id
      ? tr(tab.name)
      : tab.name;

  String? _tabTranslation(CatalogCategory tab) =>
      contentTranslation.active.value
      ? contentTranslation.lookup(_tabName(tab))
      : null;

  String _tabLabel(CatalogCategory tab) {
    final name = _tabName(tab);
    final english = _tabTranslation(tab);
    return english == null ? name : '$name · $english';
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in explore.tabs)
          ChoiceOption(
            tab.id,
            _tabName(tab),
            translate: contentTranslation.active.value ? _tabName(tab) : null,
          ),
      ],
      selected: explore.tab.id,
      grid: ChoiceGrid.categories,
    );
    if (value != null) explore.select(value);
  }

  void _searchSubmitted(SourceSite source, String query) {
    if (query.trim().isEmpty) return;
    _search.clear();
    openSearch(context, widget.store, source, query: query);
  }

  /// 非分页模式（TV/PC）切分类：保存旧分类位置，恢复新分类
  /// 上次离开的位置（没来过则顶部），切 tab 回来不丢位置。
  void _resetScroll(
    ExploreFeed explore, {
    bool force = false,
    bool restoreOffset = true,
  }) {
    final source = '${explore.source?.id}|';
    final shown = '$source${explore.tab.id}';
    if (shown == _shown && !force) return;
    if (shown != _shown && _shown.isNotEmpty && _scroll.hasClients) {
      _tabOffsets[_shown] = _scroll.offset;
    }
    _shown = shown;
    // TV 切分类回顶部：恢复深处位置会把遥控焦点所在的胶囊行滚出屏。
    final target = restoreOffset ? (_tabOffsets[shown] ?? 0) : 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _paged || !_scroll.hasClients) return;
      final position = _scroll.position;
      _scroll.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }

  /// 顶栏排行榜/日历圆钮的异步探测占位：探测中先占住与圆钮
  /// 等宽等高的位置，探测为真原地换成圆钮，顶栏其它钮不跳位；
  /// 探测为假（站源真没有）才收起，不留永久空位。
  Widget _featureSlot(
    SourceFeature feature, {
    required double width,
    required Widget child,
  }) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => FutureBuilder<bool>(
      future: probeSourceFeature(context, widget.store, feature),
      builder: (context, snapshot) {
        if (snapshot.data == true) return child;
        if (snapshot.hasData) return const SizedBox.shrink();
        return SizedBox(width: width, height: V3.headerCircleSize);
      },
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _explore!.structure,
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      // 分类 tab 异步加载，首页直达的分类出现后再补选一次。
      final initialTab = widget.initialTabId;
      if (!_initialTabApplied && initialTab != null) {
        if (explore.tab.id == initialTab) {
          _initialTabApplied = true;
        } else if (explore.tabs.any((tab) => tab.id == initialTab)) {
          _initialTabApplied = true;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => explore.select(initialTab),
          );
        }
      }
      final form = AppScope.formFactorOf(context);
      final television = form == FormFactor.television;
      final desktop = form == FormFactor.window;
      _paged = _swipes(form);
      if (!_paged) {
        _resetScroll(explore, force: _wasPaged, restoreOffset: !television);
      }
      _wasPaged = _paged;
      if (source == null) {
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television) PageHeader(title: tr('发现')),
                Expanded(
                  child: SourceSite.values.isEmpty
                      ? StatusView(
                          title: tr('还没有安装站源'),
                          message: !widget.store.transformed
                              ? tr('站源暂不可用，请稍后重试。')
                              : widget.store.profile.admin
                              ? tr('站源以模块的形式提供，请在 模块 › 仓库与接口 载入接口，或在模块页安装。')
                              : tr('请联系管理员安装站源模块。'),
                          icon: Icons.extension_off_rounded,
                          // 与 V3 首页空态一致：管理员可直接去管理站源，
                          // 不用自己摸去我的页。
                          action: widget.store.profile.admin
                              ? tr('管理站源')
                              : null,
                          autofocus: true,
                          onAction: widget.store.profile.admin
                              ? () => openPage(
                                  context,
                                  (_) => ModulesPage(store: widget.store),
                                )
                              : null,
                        )
                      : StatusView(
                          title: tr('暂无可用站源'),
                          message: widget.store.transformed
                              ? tr('请在 模块 › 仓库与接口 或 模块 › 已安装 中开启站点，或联系管理员开放权限。')
                              : tr('站源暂不可用，请稍后重试，或联系管理员开放权限。'),
                          icon: Icons.public_off_rounded,
                          action: widget.store.profile.admin
                              ? tr('管理站源')
                              : null,
                          autofocus: true,
                          onAction: widget.store.profile.admin
                              ? () => openPage(
                                  context,
                                  (_) => ModulesPage(store: widget.store),
                                )
                              : null,
                        ),
                ),
              ],
            ),
          ),
        );
      }
      // 宽屏内容限宽约 1680 居中，超宽屏不把网格/筛选拉散。
      final inset =
          switch (form) {
            FormFactor.phone => 16.0,
            FormFactor.pad || FormFactor.window => 32.0,
            FormFactor.television => televisionInset,
          } +
          (form == FormFactor.window || form == FormFactor.pad
              ? math.max(0.0, (MediaQuery.sizeOf(context).width - 1680) / 2)
              : 0.0);
      final tabs = ListenableBuilder(
        listenable: _translationListenable,
        builder: (context, _) => Padding(
          padding: EdgeInsets.only(
            left: widget.store.v3Ui && form == FormFactor.phone
                ? inset - 4
                : form == FormFactor.phone
                ? 0
                : inset,
            right: form == FormFactor.phone ? 0 : inset,
          ),
          child: CategoryTabs<String>(
            key: _tabsKey,
            options: [
              for (final tab in explore.tabs)
                ChoiceOption(tab.id, _tabLabel(tab)),
            ],
            selected: explore.tab.id,
            selectedFocusNode: _selectedTabFocus,
            focusNodeOf:
                (form == FormFactor.pad || form == FormFactor.television)
                ? _tabNode
                : null,
            onDown: _tabDown,
            onUp: _tabUp,
            onLeftEdge: _exitLeft,
            v3: widget.store.v3Ui,
            pager: _paged ? _pagerFor(explore) : null,
            onSelected: _selectTab,
            onShowAll: _pickCategory,
          ),
        ),
      );
      final page = Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // PC 左侧导航常驻，站源/搜索等在首页顶栏；
              // TV 顶部导航已含这些，不再重复。
              // 顶栏锁定位置：不随内容滚动收缩/消失。
              if (!television)
                ListenableBuilder(
                  listenable: widget.store,
                  builder: (context, _) => widget.store.v3Ui
                      ? Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: V3SourceHeader(
                            inset: inset,
                            wideSearch:
                                form == FormFactor.window ||
                                form == FormFactor.pad,
                            sourceName: source.name,
                            sourceFocusNode: form == FormFactor.pad
                                ? _headerSource
                                : null,
                            searchFocusNode: form == FormFactor.pad
                                ? _headerSearch
                                : null,
                            onSwitchSource: (anchor) =>
                                pickSource(anchor, widget.store),
                            onSearch: () =>
                                openSearch(context, widget.store, source),
                            // 顶栏图标顺序与首页一致：眼睛→刷一刷→
                            // 排行榜→日历→（搜索），切 tab 不跳位；
                            // 圆钮同用 V3CircleButton，不分叉。
                            actions: [
                              if (widget.store.blurCoversButton)
                                if (CoverBlurScope.of(context) case final blur?)
                                  V3CircleButton(
                                    focusNode: form == FormFactor.pad
                                        ? _headerHide
                                        : null,
                                    icon: blur.mode != CoverBlur.off
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded,
                                    tooltip: blur.mode != CoverBlur.off
                                        ? tr('显示封面')
                                        : tr('模糊封面'),
                                    onTap: blur.onToggle,
                                  ),
                              const SizedBox(width: 5),
                              V3CircleButton(
                                focusNode: form == FormFactor.pad
                                    ? _headerSwipe
                                    : null,
                                icon: Icons.shuffle_rounded,
                                tooltip: tr('刷一刷'),
                                onTap: () => openPage(
                                  context,
                                  (_) => SwipeFeedPage(
                                    store: widget.store,
                                    seed: [
                                      ...explore.featureds,
                                      ...explore.items,
                                    ],
                                  ),
                                ),
                              ),
                              _featureSlot(
                                SourceFeature.ranking,
                                width: 5 + V3.headerCircleSize,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const SizedBox(width: 5),
                                    V3CircleButton(
                                      focusNode: form == FormFactor.pad
                                          ? _headerRanking
                                          : null,
                                      icon: Icons.leaderboard_rounded,
                                      tooltip: tr('排行榜'),
                                      onTap: () => openPage(
                                        context,
                                        (_) =>
                                            RankingsPage(store: widget.store),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // 有侧栏（平板/PC）时日历只留侧栏一处。
                              if (form == FormFactor.phone)
                                _featureSlot(
                                  SourceFeature.calendar,
                                  width: 5 + V3.headerCircleSize,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(width: 5),
                                      V3CircleButton(
                                        icon: Icons.calendar_month_rounded,
                                        tooltip: tr('新剧日历'),
                                        onTap: () => openPage(
                                          context,
                                          (_) =>
                                              CalendarPage(store: widget.store),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              if (desktop)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const SizedBox(width: 5),
                                    V3CircleButton(
                                      icon: Icons.refresh_rounded,
                                      tooltip: tr('刷新'),
                                      onTap: explore.refresh,
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        )
                      : SourceBar(
                          source: source.name,
                          searchController: _search,
                          recentSearches: widget.store.recentSearches,
                          onForgetSearch: (query) => widget.store
                              .forgetSearch(query)
                              .catchError((Object _) {}),
                          onSwitchSource: (anchor) =>
                              pickSource(anchor, widget.store),
                          onOpenSearch: () =>
                              openSearch(context, widget.store, source),
                          onSearchSubmitted: (query) =>
                              _searchSubmitted(source, query),
                          leading: [
                            if (widget.store.blurCoversButton)
                              if (CoverBlurScope.of(context) case final blur?)
                                BarButton(
                                  icon: blur.mode != CoverBlur.off
                                      ? Icons.visibility_off_rounded
                                      : Icons.visibility_rounded,
                                  tooltip: blur.mode != CoverBlur.off
                                      ? tr('显示封面')
                                      : tr('模糊封面'),
                                  onPressed: blur.onToggle,
                                ),
                          ],
                          actions: [
                            BarButton(
                              icon: Icons.shuffle_rounded,
                              tooltip: tr('刷一刷'),
                              onPressed: () => openPage(
                                context,
                                (_) => SwipeFeedPage(
                                  store: widget.store,
                                  seed: [
                                    ...explore.featureds,
                                    ...explore.items,
                                  ],
                                ),
                              ),
                            ),
                            _featureSlot(
                              SourceFeature.ranking,
                              width: V3.headerCircleSize,
                              child: BarButton(
                                icon: Icons.leaderboard_rounded,
                                tooltip: tr('排行榜'),
                                onPressed: () => openPage(
                                  context,
                                  (_) => RankingsPage(store: widget.store),
                                ),
                              ),
                            ),
                            if (form == FormFactor.phone)
                              _featureSlot(
                                SourceFeature.calendar,
                                width: V3.headerCircleSize,
                                child: BarButton(
                                  icon: Icons.calendar_month_rounded,
                                  tooltip: tr('新剧日历'),
                                  onPressed: () => openPage(
                                    context,
                                    (_) => CalendarPage(store: widget.store),
                                  ),
                                ),
                              ),
                            if (desktop)
                              BarButton(
                                icon: Icons.refresh_rounded,
                                tooltip: tr('刷新'),
                                onPressed: explore.refresh,
                              ),
                          ],
                        ),
                ),
              if (!television) tabs,
              if (!television) _filterBar(explore, inset, television),
              if (television) _filterBar(explore, inset, television),
              if (television)
                ListenableBuilder(
                  listenable: explore.feed!,
                  builder: (context, _) => explore.feed!.items.isEmpty
                      ? tabs
                      : const SizedBox.shrink(),
                ),
              Expanded(
                child: _paged
                    ? _pagerView(explore, inset, tabs)
                    : ListenableBuilder(
                        listenable: explore.feed!,
                        builder: (context, _) => _content(
                          explore,
                          explore.tab,
                          explore.feed!,
                          inset,
                          television,
                          tabs,
                          _scroll,
                          _refreshKey,
                        ),
                      ),
              ),
            ],
          ),
        ),
      );
      final remotePage = (television || form == FormFactor.pad)
          ? ExplicitFocusScope(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _onRemoteKey,
                child: page,
              ),
            )
          : page;
      // 分类页返回先回分类列，再返回才退页（TV/平板）。
      final remoteCategory =
          widget.initialTabId != null && (television || form == FormFactor.pad);
      if (!remoteCategory) return remotePage;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_backToCategoryUsed &&
              FocusManager.instance.primaryFocus == _selectedTabFocus) {
            Navigator.of(context).pop();
          } else if (focusNodeAttached(_selectedTabFocus)) {
            // 第一次返回只回分类列停住，第二次才退页；
            // 焦点已在分类列时同样先停一次，不直接退。
            _backToCategoryUsed = true;
            _selectedTabFocus.requestFocus();
          } else {
            Navigator.of(context).pop();
          }
        },
        child: remotePage,
      );
    },
  );

  /// catvod 筛选器：当前分类有 filters 时在分类行下。
  /// 窄屏横滑 chips；宽屏（PC/平板横屏）玻璃筛选面板：
  /// 左组名、右胶囊自动换行（参考短剧之家 PC 筛选面板），
  /// 点选切换该组筛选、再点已选取消，逻辑不变。
  Widget _filterBar(ExploreFeed explore, double inset, bool television) {
    final tab = explore.tab;
    if (tab.filters.isEmpty) return const SizedBox.shrink();
    final selection = explore.filterSelectionOf(tab);
    Widget chip(CategoryFilter group, CategoryFilterValue value) => FocusRing(
      radius: 999,
      child: GlassChip(
        focusNode: _remote ? _filterNode('${group.key}=${value.value}') : null,
        label: value.name,
        selected: (selection[group.key] ?? '') == value.value,
        television: television,
        onTap: () => explore.selectFilter(
          tab,
          group.key,
          (selection[group.key] ?? '') == value.value ? '' : value.value,
        ),
      ),
    );
    Widget label(CategoryFilter group) => Text(
      group.name,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: glassDarkOf(context) ? V3.textTertiary : null,
        fontWeight: FontWeight.w600,
      ),
    );
    final wide = !television && MediaQuery.sizeOf(context).width >= 840;
    if (wide) {
      return Padding(
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: glassDarkOf(context) ? V3.glassCard : null,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: glassDarkOf(context)
                  ? V3.glassCardBorder
                  : Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                for (final group in tab.filters)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 64,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 7),
                          child: label(group),
                        ),
                      ),
                      Expanded(
                        child: Wrap(
                          spacing: 9,
                          runSpacing: 9,
                          children: [
                            for (final value in group.values)
                              chip(group, value),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(left: inset, top: 4, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final group in tab.filters)
            SizedBox(
              height: television ? V3.chipRowHeightTv : V3.chipRowHeight,
              // 选中筛选胶囊自动滚入（组名占首位，下标 +1）；
              // 已完整可见时不动，点按不跳位。
              child: CapsuleScrollRow(
                selectedIndex: _filterSelectedIndex(group, selection),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Center(child: label(group)),
                  ),
                  for (final value in group.values)
                    Padding(
                      padding: EdgeInsets.only(
                        right: television ? V3.chipGapTv : V3.chipGap,
                      ),
                      child: Center(child: chip(group, value)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  int _filterSelectedIndex(
    CategoryFilter group,
    Map<String, String> selection,
  ) {
    final selected = selection[group.key] ?? '';
    if (selected.isEmpty) return -1;
    final index = group.values.indexWhere((value) => value.value == selected);
    return index < 0 ? -1 : index + 1;
  }

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(ExploreFeed explore) {
    final source = explore.source?.id;
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _pagerSource = source;
    _invalidatePagerTarget();
    _dragging = false;
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double inset, Widget tabs) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageViewEdgeGuard(
        child: PageView.builder(
          key: ValueKey(explore.source?.id),
          controller: pager,
          allowImplicitScrolling: true,
          itemCount: pages.length,
          itemBuilder: (context, index) {
            final tab = pages[index];
            final offsetKey = '${explore.source?.id}|${tab.id}';
            return _CategoryPage(
              key: ValueKey(tab.id),
              id: tab.id,
              pages: _pages,
              initialOffset: _tabOffsets[offsetKey] ?? 0,
              onOffsetChanged: (offset, maxExtent) {
                final saved = _tabOffsets[offsetKey] ?? 0;
                if (maxExtent < saved && offset >= maxExtent) return;
                _tabOffsets[offsetKey] = offset;
              },
              builder: (context, page) {
                final feed = explore.feedOf(tab);
                return ListenableBuilder(
                  listenable: feed,
                  builder: (context, _) => _content(
                    explore,
                    tab,
                    feed,
                    inset,
                    false,
                    tabs,
                    page.scroll,
                    page.refresh,
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _dragging = true;
      _invalidatePagerTarget();
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      final explore = _explore!;
      final page = _pager?.page?.round();
      final pages = explore.tabs;
      if (page != null && page >= 0 && page < pages.length) {
        explore.select(pages[page].id);
      }
    }
    return false;
  }

  /// 落防重入守卫并返回本次代次：必须先于 jump/animate
  /// 调用。代次用于释放时认领——手指接管/换源后同目标
  /// 重新 follow 时，旧一轮的迟到释放不清新守卫。
  int _guardPagerTarget(int index) {
    _pagerTarget = index;
    return ++_pagerTargetGeneration;
  }

  /// 按代次释放守卫：只有仍是当前代次才清；已被作废或
  /// 新一轮 follow 取代时，迟到的释放直接作废。
  void _releasePagerTarget(int generation) {
    if (generation == _pagerTargetGeneration) _pagerTarget = null;
  }

  /// 作废当前守卫（手指接管/换源换分页器）：递增代次使
  /// 在途 animate 的完成释放失效。
  void _invalidatePagerTarget() {
    _pagerTarget = null;
    _pagerTargetGeneration++;
  }

  void _follow(int index) {
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _dragging) return;
    final page = pager.page;
    if (page == null || _pagerTarget == index) return;
    if ((page - index).abs() < .01) return;
    final from = page.round();
    // 守卫必须先于 jump 落下：build 后每帧排队的 _follow
    // 靠它防重入，jump/animate 期间不重复发起。
    final generation = _guardPagerTarget(index);
    if ((index - from).abs() > 1) {
      pager.jumpToPage(index > from ? index - 1 : index + 1);
    }
    unawaited(
      pager
          .animateToPage(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() => _releasePagerTarget(generation)),
    );
  }

  Widget _content(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    Widget tabs,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    final hero = _hero(explore, tab);
    final items = explore.itemsIn(tab);
    // 分页模式相邻页也会构建：只有当前选中页能落首图，
    // 相邻页的 autofocus/pending 会把焦点抢到屏外页首图
    // （grid-tile 标签、不是 explore-first-tile，实证）。
    final selected = tab.id == explore.tab.id;
    if (_pendingFirstTile && selected && items.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _pendingFirstTile &&
            focusNodeAttached(_firstTileFocus)) {
          _pendingFirstTile = false;
          _firstTileFocus.requestFocus();
        }
      });
    }
    if (feed.items.isEmpty) {
      return _ExploreContent(status: _status(feed, inset, selected: selected));
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return _ExploreContent(
      grid: _grid(
        explore,
        tab,
        feed,
        hero,
        items,
        inset,
        television,
        tabs,
        phone,
        desktop,
        scroll,
        refreshKey,
      ),
    );
  }

  Widget _status(DramaFeed feed, double inset, {bool selected = true}) {
    if (feed.loading) {
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
      );
    }
    if (feed.error.isNotEmpty) {
      return StatusView(
        key: const ValueKey('error'),
        title: tr('暂时无法加载'),
        message: feed.error,
        icon: Icons.cloud_off_rounded,
        action: tr('重试'),
        autofocus: _remote && selected,
        onAction: () => feed.reload(force: true),
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: tr('这里还没有剧'),
      message: tr('换一个分类看看'),
      icon: Icons.inbox_outlined,
      action: tr('刷新'),
      autofocus: _remote && selected,
      onAction: () => feed.reload(force: true),
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    Widget? hero,
    List<Drama> items,
    double inset,
    bool television,
    Widget tabs,
    bool phone,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    final heroSection = hero == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(
            key: hero.key,
            padding: phone
                ? EdgeInsets.zero
                : EdgeInsets.fromLTRB(inset, 16, inset, 0),
            child: hero,
          );
    final scroll = CustomScrollView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (television)
          SliverPadding(
            padding: const EdgeInsets.only(top: 8),
            sliver: SliverToBoxAdapter(child: tabs),
          ),
        SliverToBoxAdapter(
          child: television
              ? heroSection
              : _HeroSlot(
                  key: ValueKey(tab.id),
                  hasHero: hero != null,
                  child: FadeSwitcher(
                    alignment: Alignment.topCenter,
                    child: heroSection,
                  ),
                ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
          // 栅格随 store 重建：追剧切换后胶囊标签即时更新，
          // 格键稳定、焦点节点复用，重建不丢焦。
          sliver: ListenableBuilder(
            listenable: widget.store,
            builder: (context, _) => DramaSliverGrid(
              items: items,
              rankOf: (drama) => explore.rankIn(tab, drama),
              watchedOf: (drama) => widget.store.watched(drama.id) != null,
              followedOf: (drama) => widget.store.isFavorite(drama.id),
              // 分类 OK 进来（initialTabId）焦点落第一张图；
              // TV 无 Hero 时同样落第一张。返回由首页还焦分类列。
              autofocus:
                  ShellForeground.of(context) &&
                  tab.id == explore.tab.id &&
                  ((television && hero == null) ||
                      (widget.initialTabId != null &&
                          AppScope.formFactorOf(context) == FormFactor.pad)),
              showScore: tab.id != recommendTab.id,
              exploreBlur: true,
              firstFocusNode: tab.id == explore.tab.id ? _firstTileFocus : null,
              onUpEdge: () {
                if (focusNodeAttached(_heroPlay)) {
                  revealFocus(_heroPlay);
                } else {
                  _focus(_selectedTabFocus);
                }
              },
              onLeftEdge: _exitLeft,
              onDownEdge: (index) => _footerDown(tab.id, feed, index),
              focusHandle: _gridHandle(tab.id),
              onOpen: _open,
              onMore: (drama) => quickFollow(context, widget.store, drama),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            inset,
            8,
            inset,
            television ? 27 : (phone ? 96 : 16),
          ),
          sliver: SliverToBoxAdapter(
            child: FeedFooter(
              feed: feed,
              retryFocusNode: _footerRetryNode(tab.id),
              onRetryUp: () => _footerUp(tab.id),
            ),
          ),
        ),
      ],
    );
    return Stack(
      children: [
        AutoLoadMore(
          feed: feed,
          child: television
              ? scroll
              : PullRefresh(
                  key: refreshKey,
                  onRefresh: explore.refresh,
                  child: scroll,
                ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: IgnorePointer(
            child: ExcludeSemantics(
              excluding: !feed.loading,
              child: AnimatedOpacity(
                opacity: feed.loading ? 1 : 0,
                duration: Motion.of(context, Motion.medium),
                curve: Motion.standard,
                child: TickerMode(
                  enabled: feed.loading,
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    color: glassDarkOf(context)
                        ? V3.textPrimary
                        : Theme.of(context).colorScheme.onSurface,
                    backgroundColor: Colors.transparent,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget? _hero(ExploreFeed explore, CatalogCategory tab) {
    if (explore.resumeIn(tab) case final entry?) {
      final drama = entry.drama;
      final total = drama.displayEpisodes;
      final next = entry.finished && entry.episode < total
          ? entry.episode + 1
          : entry.episode;
      return ExploreHero(
        key: ValueKey(('resume', drama.id)),
        drama: drama,
        kicker: tr('继续观看'),
        meta: total > 0
            ? tr('看到第 {0} 集 · {1}', [entry.episode, drama.episodeLabel])
            : tr('看到第 {0} 集', [entry.episode]),
        progress: total > 0 ? entry.episode / total : null,
        action: tr('继续第 {0} 集', [next]),
        playFocusNode: _remote && tab.id == explore.tab.id ? _heroPlay : null,
        detailFocusNode: _remote && tab.id == explore.tab.id
            ? _heroDetail
            : null,
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    if (explore.featuredsIn(tab) case final featureds
        when featureds.isNotEmpty) {
      void play(Drama drama) => _open(drama, autoplay: true);
      void detail(Drama drama) => _open(drama);
      if (AppScope.formFactorOf(context) == FormFactor.phone) {
        return _HeroCarousel(
          key: ValueKey(('carousel', tab.id)),
          dramas: featureds,
          onPlay: play,
          onDetail: detail,
        );
      }
      final drama = featureds.first;
      return ExploreHero(
        key: ValueKey(('featured', drama.id)),
        drama: drama,
        kicker: tr('今日推荐'),
        meta: [
          if (drama.category.isNotEmpty) drama.category,
          if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
        ].join(' · '),
        action: tr('立即观看'),
        playFocusNode: _remote && tab.id == explore.tab.id ? _heroPlay : null,
        detailFocusNode: _remote && tab.id == explore.tab.id
            ? _heroDetail
            : null,
        onPlay: () => play(drama),
        onDetail: () => detail(drama),
      );
    }
    return null;
  }
}

/// 手机首页「今日推荐」：多张全幅海报定时轮播，背景与文案分开淡入淡出，
/// 按钮固定不动；只有一张时等价于原来的静态 hero。
class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    super.key,
    required this.dramas,
    required this.onPlay,
    required this.onDetail,
  });
  final List<Drama> dramas;
  final void Function(Drama drama) onPlay;
  final void Function(Drama drama) onDetail;

  /// 每张海报停留时长。
  static const interval = Duration(seconds: 5);

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  int _index = 0;

  /// 按住海报暂停轮播、松手恢复（见 [HeroCarouselClock]）。
  late final HeroCarouselClock _clock = HeroCarouselClock(
    interval: _HeroCarousel.interval,
    onAdvance: () {
      if (!mounted || widget.dramas.length < 2) return;
      setState(() => _index = (_index + 1) % widget.dramas.length);
      _clock.schedule();
    },
  );

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dramas.length != widget.dramas.length ||
        oldWidget.dramas.firstOrNull?.id != widget.dramas.firstOrNull?.id) {
      _index = 0;
      _restart();
    }
  }

  void _restart() {
    if (widget.dramas.length < 2) return;
    _clock.schedule();
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final drama = widget.dramas[math.min(_index, widget.dramas.length - 1)];
    // 按住暂停轮播、松手恢复；Listener 只旁听指针，不挡按钮点击。
    return Listener(
      onPointerDown: (_) => _clock.press(),
      onPointerUp: (_) => _clock.release(),
      onPointerCancel: (_) => _clock.release(),
      child: ExploreHero(
        drama: drama,
        kicker: tr('今日推荐'),
        meta: [
          if (drama.category.isNotEmpty) drama.category,
          if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
        ].join(' · '),
        action: tr('立即观看'),
        onPlay: () => widget.onPlay(drama),
        onDetail: () => widget.onDetail(drama),
      ),
    );
  }
}

class _HeroSlot extends StatefulWidget {
  const _HeroSlot({super.key, required this.hasHero, required this.child});
  final bool hasHero;
  final Widget child;

  @override
  State<_HeroSlot> createState() => _HeroSlotState();
}

class _HeroSlotState extends State<_HeroSlot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.hasHero ? 1 : 0,
  );
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.enter,
    reverseCurve: Motion.exit,
  );

  @override
  void didUpdateWidget(covariant _HeroSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hasHero == widget.hasHero) return;
    final duration = Motion.of(context, Motion.long);
    if (duration == Duration.zero) {
      _controller.value = widget.hasHero ? 1 : 0;
      return;
    }
    _controller.duration = duration;
    if (widget.hasHero) {
      unawaited(_controller.forward());
    } else {
      unawaited(_controller.reverse());
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    child: widget.child,
    builder: (context, child) {
      final factor = _curve.value.clamp(0.0, 1.0);
      return ClipRect(
        clipBehavior: factor >= 1 ? Clip.none : Clip.hardEdge,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: factor >= 1 ? null : factor,
          child: child,
        ),
      );
    },
  );
}

/// 骨架屏与内容网格交叉淡入，避免切换瞬间空白闪烁（上游 da987c0）。
/// 经典主题首页与 V3 分类页共用此页，版式本身不随主题变化。
class _ExploreContent extends StatefulWidget {
  const _ExploreContent({this.status, this.grid})
    : assert((status == null) != (grid == null));

  final Widget? status;
  final Widget? grid;

  @override
  State<_ExploreContent> createState() => _ExploreContentState();
}

class _ExploreContentState extends State<_ExploreContent>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _gridOpacity;
  CurvedAnimation? _statusCurve;
  Animation<double>? _statusOpacity;
  Widget? _leavingStatus;

  @override
  void didUpdateWidget(covariant _ExploreContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status != null) {
      _clearReveal();
      return;
    }
    if (oldWidget.status != null && widget.grid != null) {
      _startReveal(oldWidget.status!);
    }
  }

  void _startReveal(Widget leaving) {
    _clearReveal();
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return;
    _leavingStatus = leaving;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _clearReveal();
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    _gridOpacity = CurvedAnimation(parent: controller, curve: Motion.enter);
    final statusCurve = _statusCurve = CurvedAnimation(
      parent: controller,
      curve: Motion.exit,
    );
    _statusOpacity = Tween(begin: 1.0, end: 0.0).animate(statusCurve);
    controller.forward(from: 0);
  }

  void _clearReveal() {
    _leavingStatus = null;
    _statusOpacity = null;
    _gridOpacity?.dispose();
    _gridOpacity = null;
    _statusCurve?.dispose();
    _statusCurve = null;
    _controller?.stop();
  }

  @override
  void dispose() {
    _clearReveal();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeStatus = widget.status ?? _leavingStatus;
    final revealing = _leavingStatus != null && widget.grid != null;
    final grid = widget.grid;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (activeStatus != null)
          KeyedSubtree(
            key: const ValueKey('status'),
            child: ExcludeFocus(
              excluding: revealing,
              child: IgnorePointer(
                ignoring: revealing,
                child: ExcludeSemantics(
                  excluding: revealing,
                  child: FadeTransition(
                    opacity: _statusOpacity ?? kAlwaysCompleteAnimation,
                    child: FadeSwitcher(child: activeStatus),
                  ),
                ),
              ),
            ),
          ),
        if (grid != null)
          KeyedSubtree(
            key: const ValueKey('grid'),
            child: FadeTransition(
              opacity: _gridOpacity ?? kAlwaysCompleteAnimation,
              child: grid,
            ),
          ),
      ],
    );
  }
}

class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    super.key,
    required this.id,
    required this.pages,
    required this.initialOffset,
    required this.onOffsetChanged,
    required this.builder,
  });
  final String id;
  final Map<String, _CategoryPageState> pages;

  /// 上次离开本分类时的滚动位置，页面重建时恢复。
  final double initialOffset;
  final void Function(double offset, double maxExtent) onOffsetChanged;
  final Widget Function(BuildContext context, _CategoryPageState page) builder;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage>
    with AutomaticKeepAliveClientMixin {
  late final scroll = ScrollController(
    initialScrollOffset: widget.initialOffset,
  );
  final refresh = GlobalKey<PullRefreshState>();
  late bool _keepAlive = widget.initialOffset > 1;

  /// 滚离顶部才保活：滑过一排分类不把每页网格都留在内存里，
  /// 真正看过的深处位置切走再切回不丢；回顶部后释放保活。
  @override
  bool get wantKeepAlive => _keepAlive;

  @override
  void initState() {
    super.initState();
    widget.pages[widget.id] = this;
    scroll.addListener(_scrollChanged);
    if (widget.initialOffset > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !scroll.hasClients) return;
        final position = scroll.position;
        if (position.pixels < widget.initialOffset &&
            position.maxScrollExtent >= widget.initialOffset) {
          scroll.jumpTo(widget.initialOffset);
        }
      });
    }
  }

  void _scrollChanged() {
    if (!scroll.hasClients) return;
    final position = scroll.position;
    widget.onOffsetChanged(position.pixels, position.maxScrollExtent);
    final keep = position.pixels > 1;
    if (keep != _keepAlive) {
      _keepAlive = keep;
      updateKeepAlive();
    }
  }

  @override
  void dispose() {
    if (identical(widget.pages[widget.id], this)) {
      widget.pages.remove(widget.id);
    }
    scroll.removeListener(_scrollChanged);
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.builder(context, this);
  }
}
