import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_notifications.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../explore/explore_page.dart';
import '../theme/glass_surface.dart';
import '../v3/squircle.dart';
import '../v3/v3_home.dart';
import '../v3/v3_tokens.dart';
import '../explore/source_actions.dart';
import '../follow/follow_page.dart';
import '../history/history_page.dart';
import '../mine/mine_page.dart';
import '../settings/settings_page.dart';
import '../calendar/calendar_page.dart';
import '../calendar/source_features.dart';
import '../ranking/ranking_page.dart';
import '../swipe/swipe_feed_page.dart';
import '../player/docked_playback_bar.dart';
import '../update_prompt.dart';
import '../modules/module_install.dart';
import '../widgets/bar_button.dart';
import '../theme/app_skin.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';

enum AppTab {
  explore('首页', Icons.home_outlined, Icons.home_rounded),
  follow('追剧', Icons.bookmark_border_rounded, Icons.bookmark_rounded),
  history('历史', Icons.history_rounded, Icons.history_rounded),
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded);

  const AppTab(this._label, this.icon, this.selectedIcon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;
  final IconData selectedIcon;
}

/// 二级页连点闸：只挡 400ms 内打开同一目标的重复触发
/// （卡片连点/遥控连发确认键曾叠出两个详情页，返回要退两次）；
/// 不同目标的点击不吞，快速点另一张卡/另一个入口照常打开。
@visibleForTesting
class PagePushGate {
  static const window = Duration(milliseconds: 400);

  Object? _target;
  DateTime? _at;

  /// 返回 true 表示放行并记录本次目标；同目标在窗口内返回 false。
  bool tryAcquire(Object target, DateTime now) {
    final at = _at;
    if (at != null && _target == target && now.difference(at) < window) {
      return false;
    }
    _target = target;
    _at = now;
    return true;
  }

  void reset() {
    _target = null;
    _at = null;
  }
}

/// Esc 退页闸：一次 Esc 只退一页。长按连发/连按在窗口内
/// 的后续 Esc 直接吞掉，不连退多页把用户甩回首页；
/// 输入框聚焦时 Esc 先让给输入框（取消编辑/收键盘），
/// 不退页。纯逻辑可测，壳层快捷键与它共用口径。
@visibleForTesting
class EscapePopGate {
  static const window = Duration(milliseconds: 350);

  DateTime? _lastPopAt;

  /// 返回 true 表示本次 Esc 可以退页并记录时刻。
  bool tryPop(DateTime now, {required bool textFieldFocused}) {
    if (textFieldFocused) return false;
    final last = _lastPopAt;
    if (last != null && now.difference(last) < window) return false;
    _lastPopAt = now;
    return true;
  }
}

final _pagePushGate = PagePushGate();

@visibleForTesting
void resetPagePushGate() => _pagePushGate.reset();

/// 目标身份：详情页按剧（+自动播放/集号）、分类页按 tab 区分，
/// 其余按页面类型+key；同类型不同参数的页面可传 [openPage] 的
/// target 显式区分。
@visibleForTesting
Object pageTargetOf(Widget page) => switch (page) {
  DetailPage(:final drama, :final autoplay, :final initialEpisode) => (
    DetailPage,
    drama.id,
    autoplay,
    initialEpisode,
  ),
  ExplorePage(:final initialTabId) => (ExplorePage, initialTabId),
  _ => (page.runtimeType, page.key),
};

/// 打开二级页。[target] 为目标身份，缺省按构建出的页面推导
/// （见 [pageTargetOf]）；400ms 内同目标重复触发直接忽略。
Future<T?> openPage<T>(
  BuildContext context,
  WidgetBuilder builder, {
  Object? target,
}) {
  final identity = target ?? _probeTarget(context, builder);
  if (!_pagePushGate.tryAcquire(identity, DateTime.now())) {
    return Future<T?>.value(null);
  }
  return Navigator.of(
    context,
    rootNavigator: switch (AppScope.formFactorOf(context)) {
      FormFactor.phone || FormFactor.television => true,
      FormFactor.pad || FormFactor.window => false,
    },
  ).push(MaterialPageRoute<T>(builder: builder));
}

/// 预构建一次页面只为取目标身份，构建结果丢弃、正式打开仍走
/// 原 builder（转场重建时页面能跟随主题/尺寸更新）。
/// builder 抛错时用唯一身份，宁可放行也不能吞点击。
Object _probeTarget(BuildContext context, WidgetBuilder builder) {
  try {
    return pageTargetOf(builder(context));
  } catch (_) {
    return Object();
  }
}

class ShellForeground extends InheritedWidget {
  const ShellForeground({
    super.key,
    required this.foreground,
    required super.child,
  });
  final bool foreground;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.foreground ??
      true;

  @override
  bool updateShouldNotify(ShellForeground oldWidget) =>
      foreground != oldWidget.foreground;
}

/// 手机悬浮底栏让位信号：根页进入批量选择等底部操作场景时
/// 隐藏底栏，给页面自己的底部操作栏腾位。2.5.55 顶/底栏常驻
/// 锁定误删了滚动自动隐藏，追剧批量「取消追剧」被底栏+系统
/// 导航遮挡只露上半截——常驻只适用于普通浏览，底部操作场景
/// 必须让位。详情/播放/选集面板走根路由整屏覆盖底栏，不经此。
/// 页面以自身 State 为 token 同步进出，多个根页互不误清。
class ShellTabBar extends InheritedNotifier<ValueNotifier<Set<Object>>> {
  const ShellTabBar({
    super.key,
    required super.notifier,
    required super.child,
    this.systemBottomInset = 0,
  });

  /// 壳层 Scaffold 之上量到的系统底部安全区（虚拟键/手势条）。
  /// 壳层 Scaffold 会把 body 的 padding.bottom 与
  /// viewPadding.bottom 一并剥掉，根页在里面量不到，只能由
  /// 壳层下传给 [ShellActionBar] 兜底。
  final double systemBottomInset;

  static ValueNotifier<Set<Object>>? notifierOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellTabBar>()?.notifier;

  /// 根页列表底部留白要避开的系统底部安全区：壳内
  /// viewPadding.bottom 已被壳层 Scaffold 剥成 0，必须用
  /// 壳层下传的 [systemBottomInset]，否则虚拟键机型悬浮
  /// 底栏压住最后一行；非根页（无壳层祖先）用自身
  /// viewPadding。两者取大不叠加（同一安全区只算一次）。
  static double bottomInsetOf(BuildContext context) {
    final shell = context.dependOnInheritedWidgetOfExactType<ShellTabBar>();
    final own = MediaQuery.viewPaddingOf(context).bottom;
    final fromShell = shell?.systemBottomInset ?? 0;
    return fromShell > own ? fromShell : own;
  }

  @override
  bool updateShouldNotify(ShellTabBar oldWidget) =>
      super.updateShouldNotify(oldWidget) ||
      oldWidget.systemBottomInset != systemBottomInset;

  /// 同步 [token] 的让位状态。须在帧后调用（build 期改通知会
  /// 让壳层在构建中重建）；无壳层祖先（宽屏/TV/根路由子页）
  /// 时为空操作。状态未变不发通知。
  static void sync(BuildContext context, Object token, bool hidden) {
    final notifier = notifierOf(context);
    if (notifier != null) syncNotifier(notifier, token, hidden);
  }

  static void syncNotifier(
    ValueNotifier<Set<Object>> notifier,
    Object token,
    bool hidden,
  ) {
    final current = notifier.value;
    if (hidden == current.contains(token)) return;
    notifier.value = hidden
        ? {...current, token}
        : ({...current}..remove(token));
  }
}

/// 底栏让位动画：高度收拢到 0，壳层 Scaffold 底部高度随之
/// 缩小，页面底部操作栏（[ShellActionBar]）跟着滑到系统
/// 安全区上方。
class _HideTabBar extends StatelessWidget {
  const _HideTabBar({super.key, required this.shown, required this.child});
  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedAlign(
      alignment: Alignment.topCenter,
      heightFactor: shown ? 1 : 0,
      duration: Motion.of(context, Motion.medium),
      curve: Motion.standard,
      child: IgnorePointer(
        ignoring: !shown,
        child: ExcludeSemantics(excluding: !shown, child: child),
      ),
    ),
  );
}

/// 壳层销毁后页面 dispose 的帧后清理可能晚到，吞掉对已销毁
/// notifier 的写入，避免调试期抛错。
class _TabBarHiders extends ValueNotifier<Set<Object>> {
  _TabBarHiders() : super(const {});
  var _disposed = false;

  @override
  set value(Set<Object> newValue) {
    if (!_disposed) super.value = newValue;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 根页底部操作场景（批量选择）让位底栏的接线：页面实现
/// [shellTabBarHidden] 并在 build 里调 [syncShellTabBar]，
/// 销毁时自动清掉自己的让位标记，不把底栏永久藏掉。
mixin ShellTabBarHider<T extends StatefulWidget> on State<T> {
  ValueNotifier<Set<Object>>? _shellTabBar;

  bool get shellTabBarHidden;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellTabBar = ShellTabBar.notifierOf(context);
  }

  void syncShellTabBar() {
    final hidden = shellTabBarHidden;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ShellTabBar.sync(context, this, hidden);
    });
  }

  @override
  void dispose() {
    final notifier = _shellTabBar;
    if (notifier != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ShellTabBar.syncNotifier(notifier, this, false),
      );
    }
    super.dispose();
  }
}

/// 根页底部操作栏（批量选择等）的外壳：左右 16、上 8、下 12
/// 边距之外再避开底部遮挡。不能只用普通 SafeArea——壳层
/// Scaffold 有 bottomNavigationBar 时会把 body 的
/// padding.bottom 剥成 0（extendBody 时改写为壳层底栏高度）、
/// viewPadding.bottom 也连带扣减到 0，底栏让位收拢到 0 后
/// 内层 SafeArea 拿到 0，操作按钮就沉到系统虚拟键/手势条
/// 底下只露上半截。以壳层下传的系统安全区
/// （[ShellTabBar.systemBottomInset]）作 SafeArea 的 minimum
/// 下限：让位动画/停靠条在场时 padding 更大、按钮停在它们
/// 上方，收拢完成后下限兜底系统安全区。非根页（根路由
/// 整屏，无壳层祖先）用自身 viewPadding，取大不重复计。
class ShellActionBar extends StatelessWidget {
  const ShellActionBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final floor = ShellTabBar.bottomInsetOf(context);
    return SafeArea(
      minimum: EdgeInsets.only(bottom: floor),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: child,
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.store});
  final LocalStore store;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with WidgetsBindingObserver {
  static AppShellState? of(BuildContext context) =>
      context.findAncestorStateOfType<AppShellState>();

  /// 供首页板块标题/「全部」等入口切到追剧等 tab。
  /// 不可见的 tab（如关掉的历史）不切，免得 build 把它重置跳发现。
  void selectTab(AppTab tab) {
    if (_tabs.contains(tab)) _select(tab);
  }

  /// 壳层路由是否在最前：push 页盖住壳层时侧栏/顶功能区
  /// 节点仍挂载（focusNodeAttached 为真），但不能把焦点
  /// 送进被盖住的壳层，必须先判 isCurrent。
  bool get _shellCurrent => ModalRoute.of(context)?.isCurrent ?? true;

  /// 首页分类行/栅格首列左键回侧栏发现钮（平板/TV 同口径；
  /// 无发现 tab 时回我的钮，不落空）。
  void focusSideHome() {
    if (!_shellCurrent) return;
    final explore = _tabFocus[AppTab.explore.index];
    if (focusNodeAttached(explore)) {
      explore.requestFocus();
    } else if (focusNodeAttached(_tabFocus[AppTab.mine.index])) {
      _tabFocus[AppTab.mine.index].requestFocus();
    }
  }

  /// 首页顶栏右端续到日历钮：平板在侧栏，TV 在顶功能区。
  void focusSideCalendar() {
    if (!_shellCurrent) return;
    final node = AppScope.of(context).television
        ? _topCalendarFocus
        : _sideCalendarFocus;
    if (focusNodeAttached(node)) node.requestFocus();
  }

  /// TV 分类胶囊/我的页上键回顶功能区首钮（站源；无站源
  /// 时首个可见功能钮；功能钮全不可见时回侧栏当前项，
  /// 闭环不困死）。
  void focusTopFunctional() {
    if (!_shellCurrent) return;
    for (final node in _topNodes) {
      if (focusNodeAttached(node)) {
        node.requestFocus();
        return;
      }
    }
    final current = _tabFocus[_tab.index];
    if (focusNodeAttached(current)) current.requestFocus();
  }

  /// 设置分组列左键交回侧栏设置钮（平板/TV 遥控）。
  /// 设置页 push 后壳层被盖住：侧栏节点仍挂载，必须加
  /// 路由 isCurrent 守卫，盖住时返回 false 让设置页退页
  /// （返回后落回侧栏设置钮），不再左键被吞（残留 P1）。
  bool focusSideSettings() {
    if (!_shellCurrent || !focusNodeAttached(_sideSettingsFocus)) {
      return false;
    }
    _sideSettingsFocus.requestFocus();
    return true;
  }

  /// 进内容恢复链落不上时的兜底：焦点已在内容区真实节点上
  /// （用户已自行进入/切页）就不抢回顶栏；焦点悬空
  /// （null/路由 scope）或还停在壳层导航钮上时，先落当前
  /// tab 内容区首个可焦点项——entry 18 帧没构建出来（重
  /// 列表页）时停在顶栏等于按下没反应；内容区实在没有
  /// 可落点才回当前 tab，不停在 _ModalScope 整页按键失效。
  /// ensureFocus 重试耗尽直接调 fallback，此前无条件同步
  /// 抢焦会把刚进内容的焦点拉回顶部。
  void _entryFallback() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null &&
        primary is! FocusScopeNode &&
        !_shellFocusNodes.contains(primary)) {
      return;
    }
    final navigatorContext = _navigator?.context;
    if (navigatorContext != null &&
        focusFirstInContent(
          navigatorContext,
          exclude: {_header, ..._shellFocusNodes},
        )) {
      return;
    }
    final current = _tabFocus[_tab.index];
    if (focusNodeAttached(current)) {
      current.requestFocus();
    } else if (focusNodeAttached(_tabFocus[AppTab.mine.index])) {
      _tabFocus[AppTab.mine.index].requestFocus();
    }
  }

  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  final _tabFocus = [
    for (final tab in AppTab.values) FocusNode(debugLabel: 'nav-${tab.name}'),
  ];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _followEntry = FocusNode();
  final _historyEntry = FocusNode();
  final _mineEntry = FocusNode();
  // 壳层两条进内容恢复链各用独立 token：侧栏右键与顶栏
  // 下键同时触发时互不作废，也不受页面级落焦请求影响。
  final _sidebarEntryToken = FocusChainToken();
  final _headerEntryToken = FocusChainToken();
  final _header = FocusNode();
  final _sideMenuFocus = FocusNode(debugLabel: 'side-menu');
  final _sideCalendarFocus = FocusNode(debugLabel: 'side-calendar');
  final _sideSettingsFocus = FocusNode(debugLabel: 'side-settings');
  // TV 侧栏动作项（推荐/下载 push 打开，不切 tab）与
  // 顶功能区四钮（站源/排行榜/新剧日历/搜索）的显式节点。
  final _sideRecommendFocus = FocusNode(debugLabel: 'side-recommend');
  final _sideDownloadsFocus = FocusNode(debugLabel: 'side-downloads');
  final _topSourceFocus = FocusNode(debugLabel: 'top-source');
  final _topRankingFocus = FocusNode(debugLabel: 'top-ranking');
  final _topCalendarFocus = FocusNode(debugLabel: 'top-calendar');
  final _topSearchFocus = FocusNode(debugLabel: 'top-search');

  /// 顶功能区钮序（左→右）：站源、排行榜、新剧日历、搜索。
  List<FocusNode> get _topNodes => [
    _topSourceFocus,
    _topRankingFocus,
    _topCalendarFocus,
    _topSearchFocus,
  ];

  /// 壳层全部导航节点：进内容兜底/左边缘判定共用排除集，
  /// 新增壳层钮必须登记进来，否则兜底会把焦点抢回壳层。
  List<FocusNode> get _shellFocusNodes => [
    ..._tabFocus,
    _sideMenuFocus,
    _sideCalendarFocus,
    _sideSettingsFocus,
    _sideRecommendFocus,
    _sideDownloadsFocus,
    ..._topNodes,
  ];
  var _wasPad = false;
  var _padInitialFocusLanded = false;
  final _explore = GlobalKey<ExplorePageState>();
  final _v3Home = GlobalKey<V3HomeState>();
  final _tabBarHiders = _TabBarHiders();
  late var _tab = widget.store.canBrowse ? AppTab.explore : AppTab.follow;
  late final _visitedTabs = <AppTab>{_tab};
  var _headerFocused = false;
  var _wasTelevision = false;
  var _wasCovered = false;
  AppTab? _wasTab;
  Timer? _exitWindow;
  final _escapePopGate = EscapePopGate();
  Timer? _startupTimer;
  DownloadOverview? _downloads;
  DownloadConverter? _converter;
  MergeQueue? _merges;
  FollowUpdater? _followUpdater;

  NavigatorState? get _navigator => _navigators[_tab.index].currentState;

  bool get canPopCurrentTab => _navigator?.canPop() ?? false;

  Future<bool> popCurrentTab() async {
    final navigator = _navigator;
    if (navigator == null || !navigator.canPop()) return false;
    return navigator.maybePop();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await offerRestoredModules(context, widget.store);
      } catch (_) {}
      if (!mounted) return;
      unawaited(_openPendingFollow());
      _startupTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        unawaited(runStartupChecks(context, widget.store));
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_downloads == null) {
      final overview = DownloadOverview(
        AppScope.of(context).repository,
        widget.store,
      );
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        overview.setForeground(false);
      }
      _downloads = overview;
    }
    _converter ??= DownloadConverter(
      AppScope.of(context).repository,
      _downloads!,
    );
    _merges ??= MergeQueue(AppScope.of(context).repository)
      ..onFinished = _mergeFinished;
    _followUpdater ??= FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
    )..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _downloads?.setForeground(true);
        _followUpdater?.trigger(delay: const Duration(seconds: 3));
        unawaited(_openPendingFollow());
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _downloads?.setForeground(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final node in _tabFocus) {
      node.dispose();
    }
    for (final scroll in _tabScrolls) {
      scroll.dispose();
    }
    _followEntry.dispose();
    _historyEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _sideMenuFocus.dispose();
    _sideCalendarFocus.dispose();
    _sideSettingsFocus.dispose();
    _sideRecommendFocus.dispose();
    _sideDownloadsFocus.dispose();
    _topSourceFocus.dispose();
    _topRankingFocus.dispose();
    _topCalendarFocus.dispose();
    _topSearchFocus.dispose();
    _tabBarHiders.dispose();
    _exitWindow?.cancel();
    _startupTimer?.cancel();
    stopBackgroundStartupTasks();
    _converter?.dispose();
    _merges?.dispose();
    _downloads?.dispose();
    _followUpdater?.dispose();
    super.dispose();
  }

  List<AppTab> get _tabs {
    // TV 壳层对齐糖葫芦：真 tab 只留发现/我的；推荐/下载/
    // 设置是侧栏动作项 push 打开，追剧收进「我的」瓷砖、
    // 历史在「我的」最近观看排，不再占 tab。手机/平板/PC
    // 原样（历史 tab 开关照旧）。
    if (AppScope.of(context).television) {
      return [if (widget.store.canBrowse) AppTab.explore, AppTab.mine];
    }
    return [
      for (final tab in AppTab.values)
        if (switch (tab) {
          AppTab.explore => widget.store.canBrowse,
          AppTab.history => widget.store.historyTab,
          AppTab.follow || AppTab.mine => true,
        })
          tab,
    ];
  }

  /// 点击追剧更新通知进来：能找到剧就直达详情，新季等不在追剧列表里的
  /// 先落到追剧页看角标。
  Future<void> _openPendingFollow() async {
    final id = await FollowNotifier.takePendingDramaId();
    if (id == null || !mounted) return;
    final drama = widget.store.favoritesAll
        .where((item) => item.id == id)
        .firstOrNull;
    if (drama == null) {
      // TV 无追剧 tab，落「我的」从追剧瓷砖进。
      _select(AppScope.of(context).television ? AppTab.mine : AppTab.follow);
      return;
    }
    await openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: drama),
    );
  }

  void _select(AppTab tab) {
    _visitedTabs.add(tab);
    setState(() => _tab = tab);
    if (tab == AppTab.follow) _followUpdater?.trigger();
  }

  bool get _v3Ui => widget.store.v3Ui;

  void _tap(AppTab tab) {
    if (tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      return navigator.popUntil((route) => route.isFirst);
    }
    if (tab == AppTab.explore) {
      if (_v3Ui) return _v3Home.currentState?.reselect();
      return _explore.currentState?.reselect();
    }
    for (final position in _tabScrolls[tab.index].positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: Motion.of(context, Motion.long),
          curve: Motion.enter,
        ),
      );
    }
  }

  void _mergeFinished(MergeTask task) {
    if (task.state == MergeState.cancelled) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          task.state == MergeState.done
              ? '「${task.fileName}」${task.message}'
              : tr('「{0}」合并失败：{1}', [task.fileName, task.message]),
        ),
      ),
    );
  }

  /// TV 初始焦点落侧栏当前 tab 钮。只靠 InkWell autofocus
  /// 不够：内容区也有 autofocus 且各在不同 Navigator scope，
  /// 实测启动后 primaryFocus 只剩整页 FocusScope、画面上
  /// 没有任何可见落点，遥控第一键不知落哪。进入电视形态
  /// （启动/自救切形态）、子页返回、或切 tab（新 tab 的
  /// Navigator 首次挂载时 route scope 会把侧栏焦点抢成
  /// 悬空 scope）时，若焦点悬空（null 或只有 scope），
  /// 显式落到侧栏当前 tab；已有真实焦点（如设置页里
  /// 切形态、push 页返回还焦）不抢。
  void _landTelevisionFocus() {
    // 连查两帧：切 tab 时新 Navigator 的 route scope 是
    // 下一帧才抢焦的，只查当帧会看到旧焦点还在、放行，
    // 下一帧就悬空了（实测右移切追剧）。
    void check() {
      if (!mounted || !AppScope.of(context).television) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode) return;
      final node = _tabFocus[_tab.index];
      if (focusNodeAttached(node)) node.requestFocus();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      check();
      // 主动排一帧：没有动画时下一帧不会自己来，
      // 第二查就一直等不到。
      WidgetsBinding.instance.scheduleFrame();
      WidgetsBinding.instance.addPostFrameCallback((_) => check());
    });
  }

  /// pad 初始/悬空焦点落侧栏当前 tab，与 TV 顶栏同口径。
  void _landPadFocus({bool force = false}) {
    void check() {
      if (!mounted || AppScope.formFactorOf(context) != FormFactor.pad) {
        return;
      }
      final primary = FocusManager.instance.primaryFocus;
      if (!force && primary != null && primary is! FocusScopeNode) return;
      final node = _tabFocus[_tab.index];
      if (focusNodeAttached(node)) {
        node.requestFocus();
        _padInitialFocusLanded = true;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      check();
      WidgetsBinding.instance.scheduleFrame();
      // 第二查不 force：内容区 autofocus 已落真实焦点就不抢。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final primary = FocusManager.instance.primaryFocus;
        if (primary != null && primary is! FocusScopeNode) {
          _padInitialFocusLanded = true;
          return;
        }
        check();
      });
    });
  }

  /// 侧栏钮序：TV 五项发现/推荐/我的/下载/设置（无发现
  /// tab 时四项）；平板 tab 们+日历（无数据跳过）+设置。
  List<FocusNode> get _sideNodes => AppScope.of(context).television
      ? [
          if (widget.store.canBrowse) _tabFocus[AppTab.explore.index],
          _sideRecommendFocus,
          _tabFocus[AppTab.mine.index],
          _sideDownloadsFocus,
          _sideSettingsFocus,
        ]
      : [
          for (final tab in _tabs) _tabFocus[tab.index],
          if (focusNodeAttached(_sideCalendarFocus)) _sideCalendarFocus,
          _sideSettingsFocus,
        ];

  /// 侧栏动作项 push 打开（推荐/下载/设置）：TV 返回后
  /// 焦点落回对应侧栏钮；平板保持原样不抢焦。
  Future<void> _pushSideAction(
    Future<void> Function() open,
    FocusNode node,
  ) async {
    await open();
    if (!mounted || !AppScope.of(context).television) return;
    if (focusNodeAttached(node)) node.requestFocus();
  }

  void _openRecommend() => unawaited(
    _pushSideAction(
      () => openPage(
        context,
        (_) => SwipeFeedPage(store: widget.store),
        target: ('swipe-feed', null),
      ),
      _sideRecommendFocus,
    ),
  );

  void _openDownloads() => unawaited(
    _pushSideAction(
      () => openPage(
        context,
        (_) => DownloadsPage(
          store: widget.store,
          downloads: _downloads!,
          converter: _converter!,
          merges: _merges!,
        ),
        target: ('downloads', null),
      ),
      _sideDownloadsFocus,
    ),
  );

  void _openSettings() => unawaited(
    _pushSideAction(
      () => openPage(
        context,
        (_) => SettingsPage(store: widget.store),
        target: ('settings', null),
      ),
      _sideSettingsFocus,
    ),
  );

  void _openCalendar() =>
      openPage(context, (_) => CalendarPage(store: widget.store));

  /// TV 进当前 tab 内容：发现落分类胶囊、我的落入口瓷砖/
  /// 首张历史卡；落不上交 _entryFallback 找内容首项。
  void _enterContent() {
    final covered = _navigator?.canPop() ?? false;
    if (!covered && _tab == AppTab.explore) {
      final landed = _v3Ui
          ? _v3Home.currentState?.focusCategoryEntry() ?? false
          : _explore.currentState?.focusCategoryEntry() ?? false;
      if (landed) return;
    }
    final entry = covered
        ? null
        : switch (_tab) {
            AppTab.follow => _followEntry,
            AppTab.history => _historyEntry,
            AppTab.mine => _mineEntry,
            AppTab.explore => null,
          };
    if (focusNodeAttached(entry)) {
      ensureFocus(entry!, token: _headerEntryToken, fallback: _entryFallback);
    } else {
      _entryFallback();
    }
  }

  KeyEventResult _onSideKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final primary = FocusManager.instance.primaryFocus;
    final nodes = _sideNodes;
    final at = primary == null ? -1 : nodes.indexOf(primary);
    // 焦点悬空/不在侧栏钮上时方向键先落当前 tab 钮，不让
    // 上下左右全部没反应（焦点丢失自救的侧栏版）。
    if (at < 0 &&
        (event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.arrowDown ||
            event.logicalKey == LogicalKeyboardKey.arrowLeft ||
            event.logicalKey == LogicalKeyboardKey.arrowRight)) {
      _tabFocus[_tab.index].requestFocus();
      return KeyEventResult.handled;
    }
    // 上下键只在侧栏钮内循环移动焦点，不切页；OK 才进入。
    if (at >= 0 &&
        (event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.arrowDown)) {
      final delta = event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1;
      nodes[(at + delta) % nodes.length].requestFocus();
      return KeyEventResult.handled;
    }
    // 遥控 OK（DPAD_CENTER/手柄 A）：InkWell 只认回车/空格，
    // 这里补确认键进入当前钮，避免焦点到了按 OK 没反应。
    if (at >= 0 &&
        event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
      if (primary == _sideCalendarFocus) {
        _openCalendar();
      } else if (primary == _sideRecommendFocus) {
        _openRecommend();
      } else if (primary == _sideDownloadsFocus) {
        _openDownloads();
      } else if (primary == _sideSettingsFocus) {
        _openSettings();
      } else {
        // tab 钮按节点身份分发，不按侧栏下标回查 _tabs
        // （TV 侧栏混有动作项，下标与 tab 序不一致）。
        final tabIndex = _tabFocus.indexOf(primary!);
        if (tabIndex >= 0) _tap(AppTab.values[tabIndex]);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    // TV 侧栏右键进顶功能区首钮（站源；动作项右键同样进，
    // 不停住装死）；无可见功能钮时直进内容，闭环不困死。
    if (AppScope.of(context).television) {
      for (final node in _topNodes) {
        if (focusNodeAttached(node)) {
          node.requestFocus();
          return KeyEventResult.handled;
        }
      }
      _enterContent();
      return KeyEventResult.handled;
    }
    // 子页盖住根页时入口节点在被盖住的根页，不能送进去。
    final covered = _navigator?.canPop() ?? false;
    final entry = covered
        ? null
        : switch (_tab) {
            AppTab.follow => _followEntry,
            AppTab.history => _historyEntry,
            AppTab.mine => _mineEntry,
            AppTab.explore => null,
          };
    if (focusNodeAttached(entry)) {
      ensureFocus(entry!, token: _sidebarEntryToken, fallback: _entryFallback);
      return KeyEventResult.handled;
    }
    final moved =
        FocusManager.instance.primaryFocus?.focusInDirection(
          TraversalDirection.right,
        ) ??
        false;
    return moved ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  /// TV 顶功能区方向键：左右在四钮间横穿、左端回侧栏
  /// 当前项、右端停住、下键进内容、上键停住不乱跳。
  KeyEventResult _onTopKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final primary = FocusManager.instance.primaryFocus;
    final nodes = _topNodes.where(focusNodeAttached).toList();
    final at = primary == null ? -1 : nodes.indexOf(primary);
    if (at < 0) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        if (at > 0) {
          nodes[at - 1].requestFocus();
        } else {
          final current = _tabFocus[_tab.index];
          if (focusNodeAttached(current)) current.requestFocus();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        if (at + 1 < nodes.length) nodes[at + 1].requestFocus();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _enterContent();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  KeyEventResult _onContentKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        textFieldKeepsKey(LogicalKeyboardKey.arrowLeft)) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || primary is FocusScopeNode) {
      return KeyEventResult.ignored;
    }
    // 首页/分类页段表 handled 的左键不会冒泡到这里；我的页
    // 左边缘 ignored 冒泡上来即页内无左移，TV 直接回侧栏
    // 当前 tab 钮，不靠几何猜落点串顶功能区/动作项。
    if (AppScope.of(context).television) {
      _tabFocus[_tab.index].requestFocus();
      return KeyEventResult.handled;
    }
    final moved = primary.focusInDirection(TraversalDirection.left);
    final now = FocusManager.instance.primaryFocus;
    if (!moved || _shellFocusNodes.contains(now)) {
      _tabFocus[_tab.index].requestFocus();
    }
    return KeyEventResult.handled;
  }

  /// 退出判据：已在首页 tab 且焦点在顶功能区或侧栏发现钮
  /// （TV）；内容区/我的页按返回先回首页，不直接退出。
  bool get _atExitPoint {
    final home = _tabs.first;
    if (_tab != home) return false;
    if (!AppScope.of(context).television) return true;
    return _headerFocused ||
        FocusManager.instance.primaryFocus == _tabFocus[home.index];
  }

  Future<void> _back() async {
    final navigator = _navigator;
    if (navigator != null && await navigator.maybePop()) return;
    if (!mounted) return;
    final television = AppScope.of(context).television;
    final home = _tabs.first;
    if (_atExitPoint) {
      _armExit();
      return;
    }
    if (_tab == AppTab.explore) {
      if (_v3Ui) {
        _v3Home.currentState?.refresh();
      } else {
        _explore.currentState?.refresh();
      }
    }
    _select(home);
    if (television) _tabFocus[home.index].requestFocus();
  }

  void _armExit() {
    const window = Duration(seconds: 2);
    setState(() {
      _exitWindow = Timer(window, () {
        if (mounted) setState(() => _exitWindow = null);
      });
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(tr('再按一次返回退出应用')), duration: window),
      );
  }

  Widget _root(AppTab tab) => switch (tab) {
    AppTab.explore =>
      _v3Ui
          ? V3Home(key: _v3Home, store: widget.store)
          : ExplorePage(key: _explore, store: widget.store),
    AppTab.follow => FollowPage(
      store: widget.store,
      updater: _followUpdater,
      entryFocus: _followEntry,
      onExitUp: _tabFocus[AppTab.follow.index].requestFocus,
    ),
    AppTab.history => HistoryPage(
      store: widget.store,
      root: true,
      entryFocus: _historyEntry,
    ),
    AppTab.mine => MinePage(
      store: widget.store,
      downloads: _downloads!,
      converter: _converter!,
      merges: _merges!,
      entryFocus: _mineEntry,
      followUpdater: _followUpdater,
      // 形态可中途切换，上边缘出口按当前形态动态分发：
      // TV 回顶功能区，平板回侧栏我的钮。
      onExitUp: () {
        if (AppScope.of(context).television) {
          focusTopFunctional();
        } else {
          _tabFocus[AppTab.mine.index].requestFocus();
        }
      },
    ),
  };

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final tabs = _tabs;
    final home = tabs.first;
    if (!tabs.contains(_tab)) {
      // 形态切 TV 时停在追剧/历史映射我的（TV 无此二 tab，
      // 入口都在我的页）；无站源初始落我的同理走 home。
      _tab =
          television &&
              (_tab == AppTab.follow || _tab == AppTab.history) &&
              tabs.contains(AppTab.mine)
          ? AppTab.mine
          : home;
    }
    _visitedTabs.add(_tab);
    final stack = NotificationListener<NavigationNotification>(
      onNotification: (_) {
        setState(() {});
        return false;
      },
      child: IndexedStack(
        index: _tab.index,
        children: [
          for (final tab in AppTab.values)
            if ((tab == AppTab.explore && !widget.store.canBrowse) ||
                !_visitedTabs.contains(tab))
              const SizedBox.shrink()
            else
              TickerMode(
                enabled: tab == _tab,
                // 不可见 tab 不进焦点序：遥控方向键不能落到屏外页，
                // 按 OK 不知播哪。切回该 tab 时恢复其原焦点记忆。
                child: ExcludeFocus(
                  excluding: tab != _tab,
                  child: _FreezeOffstage(
                    frozen: tab != _tab,
                    child: _TabFade(
                      selected: tab == _tab,
                      child: Navigator(
                        key: _navigators[tab.index],
                        routeTraversalEdgeBehavior:
                            TraversalEdgeBehavior.parentScope,
                        routeDirectionalTraversalEdgeBehavior:
                            TraversalEdgeBehavior.parentScope,
                        onGenerateInitialRoutes: (_, _) => [
                          MaterialPageRoute<void>(
                            builder: (_) => PrimaryScrollController(
                              controller: _tabScrolls[tab.index],
                              child: _root(tab),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
        ],
      ),
    );
    final pages = ShellForeground(
      foreground: ModalRoute.of(context)?.isCurrent ?? true,
      child: stack,
    );
    final covered = _navigator?.canPop() ?? false;
    if (television &&
        (!_wasTelevision || (_wasCovered && !covered) || _tab != _wasTab)) {
      _landTelevisionFocus();
    }
    final pad = AppScope.formFactorOf(context) == FormFactor.pad;
    if (pad && (!covered)) {
      if (!_padInitialFocusLanded) {
        _landPadFocus(force: true);
      } else if (!_wasPad || (_wasCovered && !covered)) {
        _landPadFocus();
      }
    }
    _wasPad = pad;
    _wasTelevision = television;
    _wasCovered = covered;
    _wasTab = _tab;
    return PopScope(
      canPop: _exitWindow != null && !covered && _atExitPoint,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (AppScope.formFactorOf(context)) {
        // 手机底栏锁定位置：四 tab 位置一致、不随内容滚动隐藏；
        // 子页 covered（进详情/播放）整栏不建，根页批量选择等
        // 底部操作场景经 ShellTabBar 让位隐藏（见 ShellTabBar）。
        FormFactor.phone => ShellTabBar(
          notifier: _tabBarHiders,
          // 在壳层 Scaffold 之上量系统安全区，下传给根页
          // 底部操作栏兜底（Scaffold 内量不到，见 ShellActionBar）。
          systemBottomInset: MediaQuery.viewPaddingOf(context).bottom,
          child: Scaffold(
            // V3 内容滑到悬浮深色胶囊底栏下（各 tab 底部已留白）。
            extendBody: _v3Ui,
            body: pages,
            bottomNavigationBar: ValueListenableBuilder<Set<Object>>(
              valueListenable: _tabBarHiders,
              builder: (context, hiders, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 底栏让位时停靠条成最底一栏，须自带系统安全区。
                  DockedPlaybackBar(
                    store: widget.store,
                    bottomInset: covered || hiders.isNotEmpty,
                  ),
                  if (!covered)
                    _HideTabBar(
                      key: const ValueKey('shell-tab-bar'),
                      shown: hiders.isEmpty,
                      child: FloatingTabBar(
                        names: [for (final tab in tabs) tab.name],
                        // V3 手机底栏：发现/追剧/最近观看/我的
                        // + 指南针/书签/时钟/人像；「我的」是个人中心，
                        // 设置在「我的」页内与顶栏齿轮直达，不再把
                        // tab 叫设置（内容不只是设置）。经典模式同理。
                        labels: [
                          for (final tab in tabs)
                            _v3Ui
                                ? switch (tab) {
                                    AppTab.explore => tr('发现'),
                                    AppTab.follow => tr('追剧'),
                                    AppTab.history => tr('最近观看'),
                                    AppTab.mine => tr('我的'),
                                  }
                                : tab.label,
                        ],
                        icons: [
                          for (final tab in tabs)
                            _badged(
                              tab,
                              Icon(
                                _v3Ui
                                    ? switch (tab) {
                                        AppTab.explore =>
                                          Icons.explore_outlined,
                                        AppTab.follow =>
                                          Icons.bookmark_border_rounded,
                                        AppTab.history => Icons.history_rounded,
                                        AppTab.mine =>
                                          Icons.person_outline_rounded,
                                      }
                                    : tab.icon,
                              ),
                            ),
                        ],
                        selectedIcons: [
                          for (final tab in tabs)
                            _badged(
                              tab,
                              Icon(
                                _v3Ui
                                    ? switch (tab) {
                                        AppTab.explore => Icons.explore_rounded,
                                        AppTab.follow => Icons.bookmark_rounded,
                                        AppTab.history => Icons.history_rounded,
                                        AppTab.mine => Icons.person_rounded,
                                      }
                                    : tab.selectedIcon,
                              ),
                            ),
                        ],
                        selected: tabs.indexOf(_tab),
                        v3: _v3Ui,
                        // 搜索圆钮只在 V3 底栏出现；经典主题顶栏已有
                        // 搜索钮，底栏不再重复放一个。
                        onSearch:
                            _v3Ui &&
                                widget.store.canBrowse &&
                                widget.store.source.isNotEmpty
                            ? () => openSearch(
                                context,
                                widget.store,
                                SourceSite.byId(widget.store.source),
                              )
                            : null,
                        onTap: (index) => _tap(tabs[index]),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        FormFactor.pad || FormFactor.window => _wide(pages),
        // TV 壳层对齐糖葫芦：164 左侧栏（发现/推荐/我的/
        // 下载/设置，上下移焦不切页、OK 进入）+ 右侧顶
        // 功能区（站源/排行榜/新剧日历/搜索）+ 内容。
        // push 页走根路由整屏覆盖；tab 内子页 covered 时
        // 侧栏/顶功能区常驻（与平板同口径）。
        FormFactor.television => Scaffold(
          body: Row(
            children: [
              Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _onSideKey,
                child: _SideBar(
                  television: true,
                  tabFocus: _tabFocus,
                  menuFocus: _sideMenuFocus,
                  calendarFocus: _sideCalendarFocus,
                  settingsFocus: _sideSettingsFocus,
                  recommendFocus: _sideRecommendFocus,
                  downloadsFocus: _sideDownloadsFocus,
                  store: widget.store,
                  v3: _v3Ui,
                  tabs: _tabs,
                  selected: _tab,
                  expanded: true,
                  // TV 下载角标挂侧栏下载项，「我的」不再挂。
                  badged: (_, icon) => icon,
                  downloadBadge: (icon) =>
                      _DownloadBadge(downloads: _downloads!, child: icon),
                  onSelect: _tap,
                  onCalendar: _openCalendar,
                  onSettings: _openSettings,
                  onRecommend: _openRecommend,
                  onDownloads: _openDownloads,
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    Focus(
                      focusNode: _header,
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) =>
                          setState(() => _headerFocused = focused),
                      onKeyEvent: _onTopKey,
                      child: _topNav(),
                    ),
                    Expanded(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: _onContentKey,
                        child: SafeArea(
                          top: false,
                          left: false,
                          right: false,
                          child: pages,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      },
    );
  }

  Widget _badged(AppTab tab, Widget icon) => tab == AppTab.mine
      ? _DownloadBadge(downloads: _downloads!, child: icon)
      : icon;

  Widget _wide(Widget pages) {
    // PC/平板左侧导航常驻不隐藏（Jordan 定版）：展开/图标两态，
    // 永不进入隐藏态，旧版已存的隐藏标记直接忽略。
    // TV 走 164 展开侧栏+顶功能区，见 build 的 television 分支。
    final pad = AppScope.formFactorOf(context) == FormFactor.pad;
    final roomy = AppScope.sidebarRoomyOf(context);
    // 平板侧栏只留一个图标宽（Jordan 2026-12-18 定版）：
    // 图标态常驻、无展开钮，标签靠选中胶囊与焦点环辨认，
    // 内容区最大化。PC 仍可展开/收起。
    final expanded = !pad && roomy && widget.store.sideBarExpanded;
    void cycleSidebar() {
      // 窄窗口侧栏强制图标态：菜单钮/Ctrl+B 是死键，不写偏好，
      // 免得窗口变宽后侧栏状态被窄窗时的误触改掉。
      if (!roomy || pad) return;
      if (widget.store.sideBarHidden) {
        widget.store.setSideBarHidden(false);
      }
      widget.store.setSideBarExpanded(!expanded);
    }

    final bodyContent = Column(
      children: [
        Expanded(child: pages),
        DockedPlaybackBar(store: widget.store, bottomInset: true),
      ],
    );
    final scaffold = Scaffold(
      body: Row(
        children: [
          Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: pad ? _onSideKey : null,
            child: _SideBar(
              tabFocus: _tabFocus,
              menuFocus: _sideMenuFocus,
              calendarFocus: _sideCalendarFocus,
              settingsFocus: _sideSettingsFocus,
              store: widget.store,
              v3: _v3Ui,
              tabs: _tabs,
              selected: _tab,
              expanded: expanded,
              badged: _badged,
              onSelect: _tap,
              onCalendar: _openCalendar,
              // PC 无顶栏：侧栏底部齿轮直达设置页，「我的」tab 只管
              // 个人中心（下载/统计/模块等），与 TV 侧栏同口径。
              onSettings: _openSettings,
              // 窄窗口隐藏菜单钮（点了也没反应，不留死键）。
              // TV/平板遥控形态不要展开钮（Jordan 口述清单）；
              // PC 窗口保留展开/收起。
              onToggle: !pad && roomy ? cycleSidebar : null,
            ),
          ),
          Expanded(
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: pad ? _onContentKey : null,
              child: RepaintBoundary(
                child: Builder(
                  builder: (body) => MediaQuery.paddingOf(body).left == 0
                      ? bodyContent
                      : MediaQuery.removePadding(
                          context: body,
                          removeLeft: true,
                          child: bodyContent,
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    // 快捷键：Ctrl+B 侧栏展开/收起（不隐藏）、Ctrl+K/Ctrl+F 搜索、
    // Ctrl+1~4 切页、Esc 返回上一页。组合键输入框里同样生效；
    // Esc 只在当前 tab 有子页时退页，输入框聚焦时让给输入框、
    // 连按不连退（播放页 Esc 先被播放器
    // 处理关面板/退全屏，不会落到这里重复退）。
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          // 输入框聚焦时 Esc 让给输入框；长按连发/连按不连退。
          if (!_escapePopGate.tryPop(
            DateTime.now(),
            textFieldFocused: focusedTextField() != null,
          )) {
            return;
          }
          final navigator = _navigator;
          if (navigator != null && navigator.canPop()) {
            unawaited(navigator.maybePop());
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyB, control: true):
            cycleSidebar,
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openSearchShortcut,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearchShortcut,
        for (final (index, tab) in _tabs.indexed)
          SingleActivator(
            [
              LogicalKeyboardKey.digit1,
              LogicalKeyboardKey.digit2,
              LogicalKeyboardKey.digit3,
              LogicalKeyboardKey.digit4,
            ][index],
            control: true,
          ): () =>
              _tap(tab),
      },
      child: Focus(
        autofocus: !pad,
        canRequestFocus: !pad,
        skipTraversal: pad,
        child: scaffold,
      ),
    );
  }

  /// TV 顶功能区动作（站源/排行榜/日历/搜索）：打开前
  /// 记住来源 tab，关闭后恢复 tab 并把焦点还回触发钮
  /// （restoreFocus），不落在侧栏或内容区乱跑。
  Future<void> _topAction(
    Future<void> Function() open, {
    FocusNode? restoreFocus,
  }) async {
    final origin = _tab;
    await open();
    if (!mounted) return;
    if (_tab != origin && _tabs.contains(origin)) _select(origin);
    if (AppScope.of(context).television) {
      final node = restoreFocus ?? _tabFocus[origin.index];
      if (focusNodeAttached(node)) node.requestFocus();
    }
  }

  /// TV 顶功能区：只留站源+排行榜+新剧日历+搜索（发现/
  /// 推荐/我的/下载/设置在侧栏，不重复放控件）。四钮挂
  /// 显式焦点节点，方向键走 _onTopKey 横穿/进内容。
  Widget _topNav() {
    final store = widget.store;
    final source = store.canBrowse && store.source.isNotEmpty
        ? SourceSite.byId(store.source)
        : null;
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget pill({
      required FocusNode node,
      required String label,
      required VoidCallback onTap,
    }) => Semantics(
      button: true,
      label: label,
      child: FocusRing(
        radius: 999,
        child: Material(
          color: dark ? V3.glassCard : colors.surfaceContainerLowest,
          shape: StadiumBorder(
            side: BorderSide(
              color: dark ? V3.glassCardBorder : colors.outlineVariant,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: node,
            focusColor: Colors.transparent,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: dark ? Colors.white : colors.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _v3Ui ? V3.bgPrimary : colors.surfaceContainer,
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 72,
          child: Padding(
            // 与首页内容 inset（40）对齐，站源钮左缘与
            // 分类胶囊/栅格首列同列。
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Row(
              children: [
                if (source == null)
                  Text(
                    tr('糖果'),
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: _v3Ui ? Colors.white : null,
                    ),
                  )
                else
                  Builder(
                    builder: (anchor) => Semantics(
                      button: true,
                      label: source.name,
                      child: FocusRing(
                        radius: 999,
                        child: Material(
                          color: dark
                              ? V3.circleButton
                              : colors.surfaceContainerLowest,
                          shape: StadiumBorder(
                            side: BorderSide(
                              color: dark
                                  ? V3.glassCardBorder
                                  : colors.outlineVariant,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            focusNode: _topSourceFocus,
                            focusColor: Colors.transparent,
                            onTap: () => _topAction(
                              () => pickSource(anchor, store),
                              restoreFocus: _topSourceFocus,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 230),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  12,
                                  10,
                                  12,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.public_rounded,
                                      size: 20,
                                      color: dark
                                          ? Colors.white
                                          : colors.onSurface,
                                    ),
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        source.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: dark
                                              ? Colors.white
                                              : colors.onSurface,
                                        ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                      color:
                                          (dark
                                                  ? Colors.white
                                                  : colors.onSurface)
                                              .withValues(alpha: 0.6),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                if (source != null) ...[
                  SourceFeatureGate(
                    store: store,
                    feature: SourceFeature.ranking,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        pill(
                          node: _topRankingFocus,
                          label: tr('排行榜'),
                          onTap: () => _topAction(
                            () => openPage(
                              context,
                              (_) => RankingsPage(store: store),
                            ),
                            restoreFocus: _topRankingFocus,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ),
                  ),
                  SourceFeatureGate(
                    store: store,
                    feature: SourceFeature.calendar,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        pill(
                          node: _topCalendarFocus,
                          label: tr('新剧日历'),
                          onTap: () => _topAction(
                            () => openPage(
                              context,
                              (_) => CalendarPage(store: store),
                            ),
                            restoreFocus: _topCalendarFocus,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ),
                  ),
                  BarButton(
                    size: 54,
                    icon: Icons.search_rounded,
                    tooltip: tr('搜索'),
                    focusNode: _topSearchFocus,
                    onPressed: () => _topAction(
                      () => openSearch(context, store, source),
                      restoreFocus: _topSearchFocus,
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

  void _openSearchShortcut() {
    final store = widget.store;
    if (!store.canBrowse || store.source.isEmpty) return;
    openSearch(context, store, SourceSite.byId(store.source));
  }
}

typedef _SideMetrics = ({
  double width,
  double inset,
  double top,
  double menuGap,
  double spacing,
  double itemHeight,
  double iconSize,
  double labelSize,
  EdgeInsets labelPadding,
});

_SideMetrics _sideMetrics({
  required bool desktop,
  required bool expanded,
  bool compact = false,
  bool television = false,
}) => television
    ? (
        // TV 侧栏对齐糖葫芦：164 宽强制展开、图标+文字
        // 横排，不写 sideBarExpanded 偏好、不挂 Ctrl 快捷键。
        width: 164,
        inset: 12,
        top: 16,
        menuGap: 12,
        spacing: 8,
        itemHeight: 56,
        iconSize: 24,
        labelSize: 16,
        labelPadding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
      )
    : desktop
    ? (
        width: expanded
            ? 208
            : compact
            ? 64
            : 68,
        inset: compact ? 8 : 10,
        top: 12,
        menuGap: 8,
        spacing: 4,
        itemHeight: 48,
        iconSize: 22,
        labelSize: 14,
        // 收起时图标在窄栏内居中：栏宽 68、内边距 10、图标 22。
        labelPadding: EdgeInsets.fromLTRB(expanded ? 15 : 13, 0, 14, 0),
      )
    : (
        // 平板侧栏一个图标宽：72 宽只放图标，
        // 选中白色胶囊 + 焦点细边辨认当前项。
        width: expanded
            ? 168
            : compact
            ? 64
            : 72,
        inset: compact ? 8 : 12,
        top: 8,
        menuGap: 12,
        spacing: 4,
        itemHeight: 52,
        iconSize: 22,
        labelSize: 14,
        // 图标态居中：栏宽 72、内边距 12、胶囊宽 48、图标 22，
        // 左填充 (48-22)/2=13。
        labelPadding: EdgeInsets.fromLTRB(expanded ? 14 : 13, 0, 12, 0),
      );

class _FreezeOffstage extends StatefulWidget {
  const _FreezeOffstage({required this.frozen, required this.child});
  final bool frozen;
  final Widget child;

  @override
  State<_FreezeOffstage> createState() => _FreezeOffstageState();
}

class _FreezeOffstageState extends State<_FreezeOffstage> {
  MediaQueryData? _mediaQuery;

  @override
  Widget build(BuildContext context) {
    final live = !widget.frozen || _mediaQuery == null;
    if (live) {
      _mediaQuery = MediaQuery.of(context);
    }
    return MediaQuery(
      data: _mediaQuery!,
      child: _FreezeLayoutOffstage(frozen: widget.frozen, child: widget.child),
    );
  }
}

class _FreezeLayoutOffstage extends SingleChildRenderObjectWidget {
  const _FreezeLayoutOffstage({required this.frozen, required super.child});
  final bool frozen;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFreezeLayoutOffstage(frozen);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFreezeLayoutOffstage renderObject,
  ) {
    renderObject.frozen = frozen;
  }
}

class _RenderFreezeLayoutOffstage extends RenderProxyBox {
  _RenderFreezeLayoutOffstage(this._frozen);
  bool _frozen;
  bool _hasLaidOutChild = false;

  set frozen(bool value) {
    if (_frozen == value) return;
    _frozen = value;
    if (!_frozen) markNeedsLayout();
  }

  @override
  void adoptChild(RenderObject child) {
    _hasLaidOutChild = false;
    super.adoptChild(child);
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final bounded = constraints.hasBoundedWidth && constraints.hasBoundedHeight;
    if (_frozen && _hasLaidOutChild && bounded) {
      size = constraints.biggest;
      return;
    }
    if (bounded) {
      size = constraints.biggest;
      child.layout(BoxConstraints.tight(size), parentUsesSize: false);
    } else {
      child.layout(constraints, parentUsesSize: true);
      size = child.size;
    }
    _hasLaidOutChild = true;
  }
}

class _TabFade extends StatelessWidget {
  const _TabFade({required this.selected, required this.child});
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: selected ? 1 : 0,
    duration: selected ? Motion.of(context, Motion.medium) : Duration.zero,
    curve: Motion.enter,
    child: child,
  );
}

class _SideBar extends StatefulWidget {
  const _SideBar({
    required this.tabFocus,
    required this.menuFocus,
    required this.calendarFocus,
    required this.settingsFocus,
    required this.store,
    required this.tabs,
    this.v3 = false,
    this.television = false,
    required this.selected,
    required this.expanded,
    required this.badged,
    required this.onSelect,
    required this.onCalendar,
    required this.onSettings,
    this.onToggle,
    this.recommendFocus,
    this.downloadsFocus,
    this.onRecommend,
    this.onDownloads,
    this.downloadBadge,
  });
  final List<FocusNode> tabFocus;
  final FocusNode menuFocus;
  final FocusNode calendarFocus;
  final FocusNode settingsFocus;
  final LocalStore store;
  final List<AppTab> tabs;
  final AppTab selected;
  final bool expanded;
  final Widget Function(AppTab tab, Widget icon) badged;
  final ValueChanged<AppTab> onSelect;
  final VoidCallback onCalendar;
  final VoidCallback onSettings;
  final VoidCallback? onToggle;

  /// V3 侧栏：暖黑底 + 选中白色胶囊黑字（短剧之家风格）。
  final bool v3;

  /// TV 侧栏对齐糖葫芦：164 展开、五项连续排列
  /// （发现/推荐/我的/下载/设置），无菜单钮/日历项/
  /// 顶底 Spacer；推荐/下载/设置是 push 动作项。
  final bool television;
  final FocusNode? recommendFocus;
  final FocusNode? downloadsFocus;
  final VoidCallback? onRecommend;
  final VoidCallback? onDownloads;

  /// TV 下载角标挂下载项图标（平板/手机挂「我的」tab）。
  final Widget Function(Widget icon)? downloadBadge;

  @override
  State<_SideBar> createState() => _SideBarState();
}

class _SideBarState extends State<_SideBar> {
  bool? _desktop;
  bool _roomy = false;

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final roomy = widget.onToggle != null;
    final animate = _desktop == desktop && _roomy == roomy;
    _desktop = desktop;
    _roomy = roomy;
    // TV 强制展开，不读/不写 sideBarExpanded 偏好。
    final expanded = widget.television || widget.expanded;
    final onToggle = widget.onToggle;
    final metrics = _sideMetrics(
      desktop: desktop,
      expanded: expanded,
      compact: !widget.television && MediaQuery.sizeOf(context).height < 540,
      television: widget.television,
    );
    Widget tabItem(int order, AppTab tab) => _SideItem(
      order: order,
      focusNode: widget.tabFocus[tab.index],
      v3: widget.v3,
      television: widget.television,
      tab: tab,
      selected: tab == widget.selected,
      expanded: expanded,
      metrics: metrics,
      badged: widget.badged,
      onTap: () => widget.onSelect(tab),
    );
    Widget action(
      int order, {
      Key? itemKey,
      FocusNode? node,
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      Widget Function(Widget icon)? badge,
    }) => _SideAction(
      order: order,
      itemKey: itemKey,
      focusNode: node,
      v3: widget.v3,
      icon: icon,
      label: label,
      expanded: expanded,
      metrics: metrics,
      badge: badge,
      onTap: onTap,
    );
    return Material(
      color: widget.v3
          ? V3.bgPrimary
          : Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        right: false,
        child: AnimatedContainer(
          key: const ValueKey('side-bar'),
          duration: animate
              ? Motion.of(context, expanded ? Motion.long : Motion.medium)
              : Duration.zero,
          curve: expanded ? Motion.enter : Motion.exit,
          width: metrics.width,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              metrics.inset,
              metrics.top,
              metrics.inset,
              12,
            ),
            child: FocusTraversalGroup(
              // 侧栏几何遍历同样同步落焦（策略内写死 focusSync）。
              policy: OrderedNearestTraversalPolicy(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: metrics.spacing,
                children: widget.television
                    ? [
                        if (widget.tabs.contains(AppTab.explore))
                          tabItem(1, AppTab.explore),
                        action(
                          2,
                          itemKey: const ValueKey('side-recommend'),
                          node: widget.recommendFocus,
                          icon: Icons.shuffle_rounded,
                          label: tr('推荐'),
                          onTap: widget.onRecommend ?? () {},
                        ),
                        tabItem(3, AppTab.mine),
                        action(
                          4,
                          itemKey: const ValueKey('side-downloads'),
                          node: widget.downloadsFocus,
                          icon: Icons.download_rounded,
                          label: tr('下载'),
                          badge: widget.downloadBadge,
                          onTap: widget.onDownloads ?? () {},
                        ),
                        action(
                          5,
                          itemKey: const ValueKey('side-settings'),
                          node: widget.settingsFocus,
                          icon: Icons.settings_outlined,
                          label: tr('设置'),
                          onTap: widget.onSettings,
                        ),
                      ]
                    : [
                        if (onToggle != null)
                          Padding(
                            padding: EdgeInsets.only(bottom: metrics.menuGap),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: SizedBox(
                                width: 56,
                                height: 48,
                                child: Center(
                                  child: FocusTraversalOrder(
                                    order: const NumericFocusOrder(0),
                                    child: BarButton(
                                      focusNode: widget.menuFocus,
                                      icon: Icons.menu_rounded,
                                      tooltip: expanded
                                          ? tr('收起侧栏（Ctrl+B）')
                                          : tr('展开侧栏（Ctrl+B）'),
                                      onPressed: onToggle,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        for (final (i, tab) in widget.tabs.indexed)
                          tabItem(1 + i, tab),
                        // 当前站源没有日期数据且无追剧/预约时隐藏日历入口。
                        SourceFeatureGate(
                          store: widget.store,
                          feature: SourceFeature.calendar,
                          child: action(
                            80,
                            node: widget.calendarFocus,
                            icon: Icons.calendar_month_rounded,
                            label: tr('新剧日历'),
                            onTap: widget.onCalendar,
                          ),
                        ),
                        const Spacer(),
                        action(
                          90,
                          itemKey: const ValueKey('side-settings'),
                          node: widget.settingsFocus,
                          icon: Icons.settings_outlined,
                          label: tr('设置'),
                          onTap: widget.onSettings,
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

class _SideAction extends StatelessWidget {
  const _SideAction({
    this.order = 0,
    this.itemKey,
    this.focusNode,
    required this.v3,
    required this.icon,
    required this.label,
    required this.expanded,
    required this.metrics,
    required this.onTap,
    this.badge,
  });
  final int order;
  final Key? itemKey;
  final FocusNode? focusNode;
  final bool v3;
  final IconData icon;
  final String label;
  final bool expanded;
  final _SideMetrics metrics;
  final VoidCallback onTap;

  /// 图标角标包装（TV 下载项的下载数角标）。
  final Widget Function(Widget icon)? badge;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = v3 ? V3.textTertiary : colors.onSurfaceVariant;
    final iconWidget = Icon(icon, color: color, size: metrics.iconSize);
    return FocusTraversalOrder(
      order: NumericFocusOrder(order.toDouble()),
      child: Semantics(
        button: true,
        label: label,
        child: FocusRing(
          radius: metrics.itemHeight / 2,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: itemKey,
              focusNode: focusNode,
              borderRadius: BorderRadius.circular(999),
              onTap: onTap,
              child: SizedBox(
                height: metrics.itemHeight,
                child: Padding(
                  padding: EdgeInsets.only(left: metrics.labelPadding.left),
                  child: Row(
                    children: [
                      badge?.call(iconWidget) ?? iconWidget,
                      const SizedBox(width: 12),
                      Expanded(
                        child: AnimatedOpacity(
                          opacity: expanded ? 1 : 0,
                          duration: Motion.of(context, Motion.short),
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: metrics.labelSize,
                              color: color,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    this.order = 0,
    this.focusNode,
    required this.tab,
    this.v3 = false,
    this.television = false,
    required this.selected,
    required this.expanded,
    required this.metrics,
    required this.badged,
    required this.onTap,
  });
  final int order;
  final FocusNode? focusNode;
  final AppTab tab;
  final bool selected;
  final bool expanded;
  final bool v3;

  /// TV 标签用「发现/我的」（与手机 V3 底栏同口径），
  /// 选中白色胶囊保留；平板/PC 保持 tab 原标签。
  final bool television;
  final _SideMetrics metrics;
  final Widget Function(AppTab tab, Widget icon) badged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = v3
        ? (selected ? V3.onPillWhite : V3.textTertiary)
        : selected
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;
    final label = television
        ? switch (tab) {
            AppTab.explore => tr('发现'),
            AppTab.mine => tr('我的'),
            _ => tab.label,
          }
        : tab.label;
    final iconData = television && tab == AppTab.explore
        ? (selected ? Icons.explore_rounded : Icons.explore_outlined)
        : (selected ? tab.selectedIcon : tab.icon);
    final icon = badged(
      tab,
      ToggleIconSwitcher(
        child: Icon(
          iconData,
          key: ValueKey(selected),
          color: color,
          size: metrics.iconSize,
        ),
      ),
    );
    final duration = Motion.of(context, Motion.medium);
    final item = AnimatedContainer(
      duration: duration,
      curve: Motion.standard,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: selected && v3
            ? V3.pillWhite
            : selected
            ? colors.secondaryContainer
            : Colors.transparent,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('nav-${tab.name}'),
          focusNode: focusNode,
          onTap: onTap,
          child: SizedBox(
            height: metrics.itemHeight,
            child: Padding(
              padding: EdgeInsets.only(left: metrics.labelPadding.left),
              child: Row(
                children: [
                  icon,
                  const SizedBox(width: 12),
                  Expanded(
                    child: ExcludeSemantics(
                      excluding: !expanded,
                      child: AnimatedOpacity(
                        opacity: expanded ? 1 : 0,
                        alwaysIncludeSemantics: true,
                        duration: Motion.of(context, Motion.short),
                        curve: expanded
                            ? const Interval(0.4, 1, curve: Motion.enter)
                            : Motion.exit,
                        child: AnimatedDefaultTextStyle(
                          duration: duration,
                          curve: Motion.standard,
                          style: theme.textTheme.titleSmall!.copyWith(
                            fontSize: metrics.labelSize,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w600,
                            color: color,
                          ),
                          child: Padding(
                            padding: EdgeInsets.only(
                              right: metrics.labelPadding.right,
                            ),
                            child: Text(
                              label,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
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
    return FocusTraversalOrder(
      order: NumericFocusOrder(order.toDouble()),
      child: Semantics(
        selected: selected,
        child: FocusRing(
          radius: metrics.itemHeight / 2,
          child: expanded ? item : Tooltip(message: label, child: item),
        ),
      ),
    );
  }
}

class _DownloadBadge extends StatelessWidget {
  const _DownloadBadge({required this.downloads, required this.child});
  final DownloadOverview downloads;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, child) {
      final count = downloads.active;
      return Badge(
        isLabelVisible: count > 0,
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count > 99 ? 100 : count),
          ),
        ),
        child: child,
      );
    },
    child: child,
  );
}

/// 手机端浮动胶囊导航：64 高、32 圆角、距底 12，选中态是白色药丸 + 反色文字。
/// 全站只保留这一种底部导航形态，读写逻辑仍走 AppShell 的 _tab / _tap。
///
/// 切换动画：选中胶囊不是原地淡入淡出，而是弹簧驱动滑到目标格——
/// 滑动中按速度横向拉伸、纵向压扁（破壳起泡的加速感），到站轻微
/// 过冲再回弹落定；图标/文字颜色随胶囊位置渐变，胶囊压到哪格哪格亮。
/// 两套主题（经典/V3）共用同一套滑动逻辑，只换胶囊颜色与内边距。
class FloatingTabBar extends StatefulWidget {
  const FloatingTabBar({
    super.key,
    required this.names,
    required this.labels,
    required this.icons,
    required this.selectedIcons,
    required this.selected,
    required this.onTap,
    this.v3 = false,
    this.onSearch,
  });

  /// V3 样式：悬浮深色胶囊栏 + 独立搜索圆钮（短剧之家风格）。
  final bool v3;

  /// V3 搜索圆钮动作（打开搜索页）；为空不显示圆钮。
  final VoidCallback? onSearch;
  final List<String> names;
  final List<String> labels;
  final List<Widget> icons;
  final List<Widget> selectedIcons;
  final int selected;
  final ValueChanged<int> onTap;

  @override
  State<FloatingTabBar> createState() => _FloatingTabBarState();
}

class _FloatingTabBarState extends State<FloatingTabBar>
    with SingleTickerProviderStateMixin {
  /// 胶囊位置，单位是「第几格」，可为小数（滑动中/过冲时越界）。
  late final AnimationController _pos = AnimationController.unbounded(
    vsync: this,
    value: widget.selected.toDouble(),
  );

  @override
  void didUpdateWidget(FloatingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) _slide();
  }

  void _slide() {
    final target = widget.selected.toDouble();
    if (Motion.reduced(context) || (target - _pos.value).abs() < 0.001) {
      _pos.stop();
      _pos.value = target;
      return;
    }
    // 欠阻尼弹簧：起步加速、到站过冲约 4% 再回弹，连点换向时
    // 带上当前速度，不会急停重来。stiffness 300 落定约 0.4 秒。
    _pos.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(
          mass: 1,
          stiffness: 300,
          ratio: 0.72,
        ),
        _pos.value,
        target,
        _pos.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  /// 某格被胶囊「压住」的程度 0..1（平滑阶梯），驱动颜色渐变。
  static double _focus(double pos, int index) {
    final f = (1 - (pos - index).abs()).clamp(0.0, 1.0);
    return f * f * (3 - 2 * f);
  }

  /// 胶囊轨道：底层滑动胶囊 + 上层等宽格子。
  /// [insetH]/[insetV] 是静止时胶囊距格子边缘的内边距。
  Widget _track({
    required Color capsuleColor,
    required ShapeBorder capsuleShape,
    required double insetH,
    required double insetV,
    required Widget Function(int index, double pos, double speed) item,
  }) {
    return SizedBox(
      height: 64,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final count = widget.labels.length;
          final slot = constraints.maxWidth / count;
          return AnimatedBuilder(
            animation: _pos,
            builder: (context, _) {
              final raw = _pos.value;
              // 首尾格过冲不许冲出栏外：位置钳住，多出的量转成
              // 撞墙挤压（更宽更扁），回弹感还在。
              final pos = raw.clamp(0.0, (count - 1).toDouble());
              final wall = (raw - pos).abs();
              // 速度归一化 0..1：滑一格峰值约 11 格/秒。
              final speed = (_pos.velocity.abs() / 13).clamp(0.0, 1.0);
              // 起泡拉伸：越快拉得越长、压得越扁；中心朝运动方向
              // 多探一点，像壳被顶破先冒头。静止时严格回到原尺寸。
              final stretch = (speed * 0.22 + wall * 0.45).clamp(0.0, 0.3);
              final width = slot - insetH * 2 + slot * stretch;
              final height =
                  (64 - insetV * 2) * (1 - speed * 0.09 - wall * 0.18);
              final direction = _pos.velocity.sign;
              var left =
                  slot * (pos + 0.5) +
                  direction * slot * stretch * 0.22 -
                  width / 2;
              final maxLeft = constraints.maxWidth - width - 2;
              left = maxLeft <= 2 ? 2 : left.clamp(2.0, maxLeft);
              return Stack(
                children: [
                  Positioned(
                    left: left,
                    top: (64 - height) / 2,
                    width: width,
                    height: height,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: capsuleColor,
                        shape: capsuleShape,
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var index = 0; index < count; index++)
                        Expanded(child: item(index, pos, speed)),
                    ],
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.v3) return _v3Bar(context);
    final skin = appSkinOf(context);
    final colors = Theme.of(context).colorScheme;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16 + viewPadding.left,
        6,
        16 + viewPadding.right,
        12 + viewPadding.bottom,
      ),
      // 经典底栏毛玻璃：半透明面 + 细描边 + 真背景模糊（单处）。
      child: GlassSurface(
        radius: 32,
        color: skin.card.withValues(
          alpha: Theme.of(context).brightness == Brightness.dark ? 0.72 : 0.62,
        ),
        borderColor: skin.border,
        child: _track(
          capsuleColor: colors.primaryContainer.withValues(alpha: 0.65),
          capsuleShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
          ),
          insetH: 6,
          insetV: 6,
          item: (index, pos, speed) => _item(context, skin, index, pos, speed),
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context,
    AppSkin skin,
    int index,
    double pos,
    double speed,
  ) {
    final active = index == widget.selected;
    final focus = _focus(pos, index);
    final colors = Theme.of(context).colorScheme;
    final iconColor = Color.lerp(
      skin.tertiaryText,
      colors.onPrimaryContainer,
      focus,
    )!;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(26),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('nav-${widget.names[index]}'),
        onTap: () => widget.onTap(index),
        splashColor: colors.primaryContainer.withValues(alpha: 0.35),
        child: Center(
          child: Transform.scale(
            // 胶囊压到时图标轻轻鼓一下，速度越快鼓得越明显。
            scale: 1 + 0.08 * focus * speed,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconTheme(
                  data: IconThemeData(size: 22, color: iconColor),
                  child: focus > 0.5
                      ? widget.selectedIcons[index]
                      : widget.icons[index],
                ),
                // 标签随胶囊滑入展开，不在点按瞬间把图标顶偏。
                AnimatedSize(
                  duration: Motion.of(context, Motion.medium),
                  curve: Motion.enter,
                  child: active
                      ? Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text(
                            widget.labels[index],
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.2,
                              color: Color.lerp(
                                skin.tertiaryText,
                                skin.background,
                                focus,
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _v3Bar(BuildContext context) {
    final viewPadding = MediaQuery.viewPaddingOf(context);
    return Padding(
      // 虚拟键/挖孔安全区：底栏不压系统手势条，横屏不压刘海侧。
      padding: EdgeInsets.fromLTRB(
        14 + viewPadding.left,
        6,
        14 + viewPadding.right,
        10 + viewPadding.bottom,
      ),
      child: Row(
        children: [
          Expanded(
            child: V3Glass(
              radius: 999,
              color: const Color(0xE61E1713),
              borderColor: V3.glassCardBorder,
              child: _track(
                // 参考图：选中白字压满高灰胶囊（上下各留 5）。
                capsuleColor: Colors.white.withValues(alpha: 0.20),
                capsuleShape: const SquircleBorder(radius: V3.radiusChip),
                insetH: 4,
                insetV: 5,
                item: _v3Item,
              ),
            ),
          ),
          if (widget.onSearch != null) ...[
            const SizedBox(width: 10),
            GlassBackdrop(
              radius: 32,
              child: Material(
                color: const Color(0xD11E1713),
                shape: const CircleBorder(
                  side: BorderSide(color: V3.glassCardBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('nav-search'),
                  onTap: widget.onSearch,
                  splashColor: Colors.transparent,
                  highlightColor: Colors.white.withValues(alpha: 0.06),
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: Tooltip(
                      message: tr('搜索'),
                      child: const Icon(
                        Icons.search_rounded,
                        size: 27,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _v3Item(int index, double pos, double speed) {
    final focus = _focus(pos, index);
    // 参考图：未选中图标/字为浅灰，选中白字；滑动中随胶囊渐变。
    final color = Color.lerp(const Color(0xFFB9B1A8), Colors.white, focus)!;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('nav-${widget.names[index]}'),
        onTap: () => widget.onTap(index),
        splashColor: Colors.transparent,
        highlightColor: Colors.white.withValues(alpha: 0.05),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Transform.scale(
              scale: 1 + 0.08 * focus * speed,
              child: IconTheme(
                data: IconThemeData(size: 25, color: color),
                child: focus > 0.5
                    ? widget.selectedIcons[index]
                    : widget.icons[index],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              widget.labels[index],
              maxLines: 1,
              style: TextStyle(
                fontSize: 12,
                height: 1.1,
                fontWeight: FontWeight.lerp(
                  FontWeight.w500,
                  FontWeight.w700,
                  focus,
                ),
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
