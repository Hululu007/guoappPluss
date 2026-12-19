import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../tmdb.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../detail/detail_page.dart';
import '../explore/explore_hero.dart';
import '../explore/explore_page.dart';
import '../explore/source_actions.dart';
import '../history/history_page.dart';
import '../modules/modules_page.dart';
import '../calendar/calendar_page.dart';
import '../calendar/source_features.dart';
import '../ranking/ranking_page.dart';
import '../shell/app_shell.dart';
import '../swipe/swipe_feed_page.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/status_view.dart';
import '../widgets/tab_swipe.dart';
import 'focus_memory.dart';
import 'squircle.dart';
import 'v3_header.dart';
import 'v3_tokens.dart';

/// 首页焦点记忆 scope 与显示标题分离：固定排用固定 id，
/// 板块用 home:section:<站源>:<分类>，同名板块/换站源/切语言
/// 都不串记忆池，返回不落错卡。

/// V3 首页（短剧之家风格，Jordan 定版）：暖黑底 #17120F。
///
/// 全幅 Hero 贴顶（站源胶囊 + 刷一刷/排行榜圆形钮
/// 叠在封面上，搜索在底栏独立圆钮，
/// 居中大标题 + 题材·集数 + 简介两行 + 白色指示器，点按进详情）→
/// 热门剧 → 分类板块 → 分类胶囊 → 为你推荐 → 继续观看 → 追剧速递；
/// 板块标题粗体带 >，海报卡圆角 16。
/// 电视端左侧导航在 shell，Hero 同样居中、板块横版卡、焦点白描边放大。
/// 小玻璃件一律无实时模糊，只用半透明底，滚动与转场不掉帧。
class V3Home extends StatefulWidget {
  const V3Home({super.key, required this.store});
  final LocalStore store;

  @override
  State<V3Home> createState() => V3HomeState();
}

class V3HomeState extends State<V3Home> {
  late final ExploreFeed _explore = ExploreFeed(
    AppScope.of(context).repository,
    widget.store,
  );
  final _scroll = ScrollController();
  // TV/平板遥控显式焦点链（Jordan 口述）：顶栏→分类→立即播放。
  final _headerSource = FocusNode(debugLabel: 'home-source');
  final _headerSearch = FocusNode(debugLabel: 'home-search');
  final _headerHide = FocusNode(debugLabel: 'home-hide');
  final _headerSwipe = FocusNode(debugLabel: 'home-swipe');
  final _headerRanking = FocusNode(debugLabel: 'home-ranking');
  final _heroPlay = FocusNode(debugLabel: 'home-hero-play');
  final _gridFirstFocus = FocusNode(debugLabel: 'home-grid-first');
  final _heroFavorite = FocusNode(debugLabel: 'home-hero-favorite');
  final _categoryFocus = <String, FocusNode>{};
  FocusNode _categoryNode(String id) => _categoryFocus.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'home-category-$id'),
  );
  String? _lastCategoryId;
  final _railTitleFocus = <String, FocusNode>{};
  final _railActionFocus = <String, FocusNode>{};
  FocusNode _railTitleNode(String scope) => _railTitleFocus.putIfAbsent(
    scope,
    () => FocusNode(debugLabel: 'home-rail-title-$scope'),
  );
  FocusNode _railActionNode(String scope) => _railActionFocus.putIfAbsent(
    scope,
    () => FocusNode(debugLabel: 'home-rail-action-$scope'),
  );

  /// 本帧可见板块的焦点分区（build 时按视觉顺序登记）：
  /// 分类下键依次进继续观看/热门/漫剧/真人/AI/为你推荐等板块，
  /// 不再靠几何遍历在 Hero、顶栏、侧栏之间乱跳。
  List<_RailFocusGroup> _focusRails = const [];
  // 板块锚点：落焦按锚点 RenderBox 精确算 offset，不盲滚撞目标。
  final _railAnchors = <String, GlobalKey>{};
  GlobalKey _railAnchor(String scope) =>
      _railAnchors.putIfAbsent(scope, () => GlobalKey());
  // 板块落焦代际：新按键作废旧的滚动重试链，不并发抢焦。
  int _railFocusGen = 0;
  final _pager = PageController();
  CatalogCategory? _rankTab;
  DramaFeed? _rankFeed;

  /// TMDB 每周趋势（填了 key 才有；空=降级现有榜单，不显示假数据）。
  final _tmdbService = TmdbService();
  List<TmdbTrend> _tmdbTrends = const [];
  String? _tmdbKeyLoaded;

  /// 分类板块的 feed 与待加载队列：首屏后分批串行加载，不抢首屏请求。
  /// 遥控形态（TV/平板）例外立即加载：板块晚到会插到已聚焦的
  /// 推荐排上方，分类下键先落推荐、卡片下键无下一板块，
  /// 逐排链当场断掉（口述清单用例实证）。
  final _sectionFeeds = <String, DramaFeed>{};
  final _sectionQueue = <CatalogCategory>[];
  String? _sectionSourceId;
  bool _sectionPumping = false;
  bool _sectionImmediate = false;
  int _sectionEpoch = 0;

  bool get _sectionsPending =>
      _sectionQueue.isNotEmpty ||
      _sectionFeeds.values.any((feed) => feed.loading);

  /// Hero 轮播时钟：按住海报暂停、松手恢复（见 [HeroCarouselClock]）。
  late final _heroClock = HeroCarouselClock(
    interval: _heroInterval,
    onAdvance: _advanceHero,
  );
  int _heroIndex = 0;
  int _heroCount = 0;
  int _recommendOffset = 0;
  int _recommendFillAt = -1;
  int _heroFocusCount = 0;

  /// TV 背景联动：焦点停在哪张卡，页面背景就渐变成哪部剧的剧照
  /// （ArcaneTV Backdrop 思路）；只重建背景层，不重建整页。
  final _backdrop = ValueNotifier<Drama?>(null);
  Timer? _backdropTimer;

  /// 最近聚焦的行（焦点记忆还焦用）。
  String? _lastRailScope;

  /// build 时记录的可见状态：切到其他 tab、详情页盖住首页时
  /// 暂停轮播，回来再继续，不在后台空转换页。
  bool _heroTabActive = true;
  bool _heroForeground = true;
  double _screenHeight = 0;

  /// 海报停留 5 秒一换（与原版主题一致）：够看清标题简介，
  /// 又不至于久等；手动滑动/点圆点后重新计时满 5 秒。
  static const _heroInterval = Duration(seconds: 5);

  @override
  void initState() {
    super.initState();
    _scheduleHero();
    // 糖葫芦单栅格滚到底自动续拉下一页，不让栅格只有首屏。
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final position = _scroll.position;
      if (position.pixels < position.maxScrollExtent - 600) return;
      final feed = _explore.feed;
      if (feed != null && feed.canLoadMore && !feed.loading) {
        unawaited(feed.loadMore());
      }
    });
  }

  void _scheduleHero([Duration delay = _heroInterval]) =>
      _heroClock.schedule(delay);

  @override
  void dispose() {
    _sectionEpoch++;
    _sectionQueue.clear();
    _heroClock.dispose();
    _backdropTimer?.cancel();
    _backdrop.dispose();
    for (final node in [
      _headerSource,
      _headerSearch,
      _headerHide,
      _headerSwipe,
      _headerRanking,
      _heroPlay,
      _heroFavorite,
      _gridFirstFocus,
      ..._categoryFocus.values,
      ..._railTitleFocus.values,
      ..._railActionFocus.values,
    ]) {
      node.dispose();
    }
    _pager.dispose();
    _scroll.dispose();
    _explore.dispose();
    super.dispose();
  }

  /// 底栏重复点「首页」：回到顶部。
  void reselect() {
    if (_scroll.hasClients) {
      _scroll.animateTo(0, duration: V3.long, curve: V3.ease);
    }
  }

  /// 返回键回到首页时刷新。
  void refresh() => _refreshAll();

  /// 壳层顶功能区下键进内容：落分类胶囊（上次停留的
  /// 分类），无分类时落栅格第一张图；都没有返回 false
  /// 交壳层兜底，不停在顶栏装死。
  bool focusCategoryEntry() {
    final entry = _categoryEntry;
    if (entry != null) {
      revealFocus(entry);
      return true;
    }
    if (focusNodeAttached(_gridFirstFocus)) {
      revealFocus(_gridFirstFocus);
      return true;
    }
    return false;
  }

  Future<void> _refreshAll() async {
    unawaited(_loadTmdb(widget.store.tmdbApiKey, force: true));
    for (final feed in _sectionFeeds.values) {
      if (!feed.loading) unawaited(feed.reload(force: true));
    }
    await _explore.refresh();
  }

  /// key 变化/下拉刷新时拉趋势；无 key 清空板块，失败/空成功
  /// 保留旧趋势整排不消失（与刷新保留旧数据同口径）。
  Future<void> _loadTmdb(String key, {bool force = false}) async {
    _tmdbKeyLoaded = key;
    if (key.isEmpty) {
      if (mounted && _tmdbTrends.isNotEmpty) {
        setState(() => _tmdbTrends = const []);
      }
      return;
    }
    try {
      final trends = await _tmdbService.trendingWeek(key, force: force);
      if (!mounted || _tmdbKeyLoaded != key) return;
      if (trends.isNotEmpty || _tmdbTrends.isEmpty) {
        setState(() => _tmdbTrends = trends);
      }
    } catch (_) {
      // 失败保留旧趋势，不整排消失。
      return;
    }
  }

  String? _tmdbScoreOf(Drama drama) =>
      TmdbService.matchedScore(_tmdbTrends, drama.title);

  void _advanceHero() {
    if (!mounted) return;
    // 不可见（其他 tab/被详情盖住/已滚过海报）或遥控焦点停在
    // Hero 按钮上时不换页，稍后再查；焦点在时勤查一点，
    // 焦点移开后尽快恢复轮播。
    final scrolledPast =
        _scroll.hasClients &&
        _screenHeight > 0 &&
        _scroll.offset > _screenHeight * 0.25;
    if (_heroCount <= 1 ||
        !_pager.hasClients ||
        !_heroTabActive ||
        !_heroForeground ||
        scrolledPast) {
      _scheduleHero();
      return;
    }
    // 焦点停在 Hero 立即播放/收藏时绝不换页：焦点节点只挂
    // 当前页，换页即被摘下，焦点丢失自救回侧栏首页
    // （Jordan 反馈海报刷新焦点回首页）。计数可能因节点
    // 迁移错位，直接看 primaryFocus 更可靠。
    final primary = FocusManager.instance.primaryFocus;
    if (_heroFocusCount > 0 ||
        primary == _heroPlay ||
        primary == _heroFavorite) {
      _scheduleHero(const Duration(seconds: 1));
      return;
    }
    final next = (_heroIndex + 1) % _heroCount;
    _pager.animateToPage(next, duration: V3.long, curve: V3.ease);
    // onPageChanged 会重新计时；兜底再排一次防动画被打断后停转。
    _scheduleHero();
  }

  void _open(Drama drama, {bool autoplay = false}) {
    _heroFocusCount = 0;
    final scope = _lastRailScope;
    final future = openPage(
      context,
      (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
    );
    // 焦点记忆：从详情返回后还焦到打开它的那张卡，不回首页顶部。
    if (scope != null &&
        AppScope.formFactorOf(context) == FormFactor.television) {
      unawaited(
        future.then((_) {
          if (!mounted) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) TvFocusMemory.restore(scope);
          });
        }),
      );
    }
  }

  /// 卡片获焦：记焦点记忆（行+条目），TV 端防抖联动背景剧照。
  void _cardFocused(String scope, Drama drama) {
    _lastRailScope = scope;
    TvFocusMemory.record(scope, drama.id);
    if (AppScope.formFactorOf(context) != FormFactor.television) return;
    if (_backdrop.value?.id == drama.id) return;
    _backdropTimer?.cancel();
    _backdropTimer = Timer(const Duration(milliseconds: 140), () {
      if (mounted) _backdrop.value = drama;
    });
  }

  void _toggleFavorite(Drama drama) {
    unawaited(
      widget.store.toggleFavorite(drama).catchError((Object failure) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$failure')));
        }
      }),
    );
  }

  void _heroFocusChanged(bool focused) {
    _heroFocusCount = math.max(0, _heroFocusCount + (focused ? 1 : -1));
  }

  void _ensureRank(ExploreFeed explore) {
    final rank = explore.tabs.where((tab) => tab.id.startsWith('app:rank:'));
    final tab = rank.firstOrNull;
    if (tab == null) {
      _rankTab = null;
      _rankFeed = null;
      return;
    }
    if (_rankTab?.id != tab.id) {
      _rankTab = tab;
      _rankFeed = explore.feedOf(tab);
    }
  }

  /// 首页分类入口：全部 + 榜单 + 题材（推荐已在首页呈现）。
  List<CatalogCategory> get _categoryTabs {
    // 糖葫芦式遥控首页：分类胶囊含「推荐」在内原地切换栅格；
    // 手机/窗口首页已有推荐板块，胶囊不重复推荐。
    final form = AppScope.formFactorOf(context);
    if (form == FormFactor.pad || form == FormFactor.television) {
      return _explore.tabs;
    }
    return _explore.tabs.where((tab) => tab.id != recommendTab.id).toList();
  }

  /// 分类板块：热门（无榜单时）→ 漫剧 → 真人剧 → AI 剧等大分类，
  /// 只显示站源实际存在的；大分类不足时用靠前的题材分类补齐到 3 个。
  List<_HomeSection> _homeSections({required bool hasRank}) {
    final tabs = _explore.tabs;
    final used = <String>{recommendTab.id, CatalogCategory.all.id};
    if (_rankTab != null) used.add(_rankTab!.id);
    String norm(String name) => name.replaceAll(' ', '');
    CatalogCategory? pick(bool Function(CatalogCategory tab) test) {
      for (final tab in tabs) {
        if (used.contains(tab.id) || tab.id.startsWith('app:rank:')) continue;
        if (test(tab)) {
          used.add(tab.id);
          return tab;
        }
      }
      return null;
    }

    final sections = <_HomeSection>[];
    if (!hasRank) {
      final hot = pick(
        (tab) => tab.name.contains('热门') || tab.name.contains('热播'),
      );
      if (hot != null) {
        sections.add(_HomeSection(hot, tr('热门剧'), isHot: true));
      }
    }
    for (final name in const ['漫剧', '真人剧', 'AI剧', 'AI漫剧', 'AI短剧', '短剧']) {
      if (sections.length >= 4) break;
      final tab = pick((tab) => norm(tab.name) == name);
      if (tab != null) sections.add(_HomeSection(tab, tab.name));
    }
    while (sections.length < 3) {
      final tab = pick((_) => true);
      if (tab == null) break;
      sections.add(_HomeSection(tab, _categoryLabel(tab)));
    }
    return sections;
  }

  /// 板块懒加载：首屏渲染后延迟启动，逐个串行拉取（等上一个结束
  /// 或超时 5 秒再下一个），避免多个分类请求同时挤占首屏带宽。
  /// 失败/为空的普通板块在 build 里不渲染；热门剧留空态+重试。
  void _scheduleSections(
    String sourceId,
    List<_HomeSection> sections, {
    bool immediate = false,
  }) {
    if (immediate) _sectionImmediate = true;
    if (_sectionSourceId != sourceId) {
      _sectionSourceId = sourceId;
      _sectionEpoch++;
      _sectionFeeds.clear();
      _sectionQueue.clear();
    }
    for (final section in sections) {
      final tab = section.tab;
      if (_sectionFeeds.containsKey(tab.id)) continue;
      if (_sectionQueue.any((queued) => queued.id == tab.id)) continue;
      _sectionQueue.add(tab);
    }
    if (_sectionQueue.isNotEmpty && !_sectionPumping) {
      unawaited(_pumpSections(_sectionEpoch));
    }
  }

  Future<void> _pumpSections(int epoch) async {
    _sectionPumping = true;
    // 遥控形态不走 600ms 首屏让路 + 板块间 250ms：板块必须
    // 在用户方向键到达前登记进焦点分区，否则晚插到推荐排
    // 上方逐排链断裂。手机/PC 保持原延迟不抢首屏。
    final immediate = _sectionImmediate;
    try {
      if (!immediate) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
      while (mounted && epoch == _sectionEpoch && _sectionQueue.isNotEmpty) {
        final tab = _sectionQueue.removeAt(0);
        if (_sectionFeeds.containsKey(tab.id)) continue;
        final feed = _explore.feedOf(tab);
        _sectionFeeds[tab.id] = feed;
        var waited = Duration.zero;
        final poll = Duration(milliseconds: immediate ? 50 : 200);
        while (mounted &&
            epoch == _sectionEpoch &&
            feed.loading &&
            waited < const Duration(seconds: 5)) {
          await Future<void>.delayed(poll);
          waited += poll;
        }
        if (!immediate) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
    } finally {
      _sectionPumping = false;
      if (mounted && _sectionQueue.isNotEmpty) {
        unawaited(_pumpSections(_sectionEpoch));
      }
    }
  }

  void _openCategory(CatalogCategory tab) {
    final node = _categoryNode(tab.id);
    final future = openPage(
      context,
      (_) => ExplorePage(store: widget.store, initialTabId: tab.id),
    );
    // 分类页返回后焦点回分类列原位置，不回首页顶部乱落。
    unawaited(
      future.then((_) {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && focusNodeAttached(node)) node.requestFocus();
        });
      }),
    );
  }

  void _focusNode(FocusNode? node) {
    if (focusNodeAttached(node)) revealFocus(node!);
  }

  FocusNode? get _categoryEntry {
    final tabs = _categoryTabs;
    if (tabs.isEmpty) return null;
    final last = _lastCategoryId;
    final tab = tabs.where((tab) => tab.id == last).firstOrNull ?? tabs.first;
    final node = _categoryFocus[tab.id];
    return focusNodeAttached(node) ? node : null;
  }

  /// 进某板块的卡片行：优先上次停留的卡，其次当前已构建的
  /// 第一张可见卡（横滑带懒构建，屏外首卡节点不在树上，
  /// 硬 requestFocus 会落空像焦点消失）。
  bool _focusRailCard(_RailFocusGroup group) {
    final remembered = TvFocusMemory.recall(group.scope);
    FocusNode? firstBuilt;
    for (final id in group.itemIds) {
      final node = TvFocusMemory.nodeFor(group.scope, id);
      if (!focusNodeAttached(node)) continue;
      firstBuilt ??= node;
      if (id == remembered) {
        revealFocus(node);
        return true;
      }
    }
    if (firstBuilt != null) {
      revealFocus(firstBuilt);
      return true;
    }
    return false;
  }

  /// 从上方/下方进板块：先落板块标题（可 OK 进分类/榜单/
  /// 历史），无标题焦点的板块（TMDB）直接落卡片；空板块
  /// 落重试钮。标题再按下才进卡片行，顺序可预测。
  bool _focusRailEntry(_RailFocusGroup group) {
    // 下行进板块先落标题，再下才进卡片行，卡片上键回标题、
    // 标题上键回上一板块卡片，逐排顺序可预测（口述清单/
    // 验收表口径）；无标题板块直接落卡片，空板块落重试。
    // 标题/卡片都是懒构建节点，在树判定必须用 attached：
    // detach 不清 context，只看 context 会把已回收的标题
    // 当已构建 reveal 落空、还吞掉 _focusRailAt 的滚动重试。
    if (focusNodeAttached(group.titleNode)) {
      revealFocus(group.titleNode!);
      return true;
    }
    if (_focusRailCard(group)) return true;
    if (focusNodeAttached(group.actionNode)) {
      revealFocus(group.actionNode!);
      return true;
    }
    return false;
  }

  /// 按锚点精确滚动到板块顶部：锚点已构建时用视口
  /// getOffsetToReveal 算 offset 一次 jumpTo，不盲滚 0.7 屏
  /// ×4 跳过板块；锚点未构建（超出 cacheExtent）时才按屏
  /// 步进逼近，每步复查锚点，构建出来立刻精确对齐。
  bool _scrollToRail(_RailFocusGroup group, {required bool down}) {
    final anchorContext = group.anchor.currentContext;
    if (anchorContext != null && _scroll.hasClients) {
      final box = anchorContext.findRenderObject();
      if (box is RenderBox && box.attached) {
        final viewport = RenderAbstractViewport.of(box);
        final target = viewport
            .getOffsetToReveal(box, 0)
            .offset
            .clamp(0.0, _scroll.position.maxScrollExtent);
        if ((target - _scroll.position.pixels).abs() > 1) {
          _scroll.jumpTo(target);
        }
        return true;
      }
    }
    if (!_scroll.hasClients) return false;
    final position = _scroll.position;
    final step = position.viewportDimension * 0.9 * (down ? 1 : -1);
    final target = (position.pixels + step).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return false;
    _scroll.jumpTo(target);
    return true;
  }

  bool _focusRailAt(int index, {int attempt = 0, int? generation}) {
    if (index < 0 || index >= _focusRails.length) return false;
    final gen = generation ?? ++_railFocusGen;
    if (gen != _railFocusGen) return true;
    final group = _focusRails[index];
    if (_focusRailEntry(group)) return true;
    if (attempt >= 6) {
      traceFocus('rail-miss ${group.scope}');
      return false;
    }
    if (!_scrollToRail(group, down: true)) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusRailAt(index, attempt: attempt + 1, generation: gen);
    });
    return true;
  }

  /// 卡片下键时下一板块还没登记（分类板块网络慢、晚于推荐
  /// 排到达）：等它登记进 _focusRails 再落其标题，不把下键
  /// 吞成没反应。新方向键递增 _railFocusGen 作废等待，
  /// 焦点已被用户移走/页面被盖住也放弃，不事后抢焦。
  void _waitNextRail(
    int index,
    FocusNode from, {
    int attempt = 0,
    required int generation,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _railFocusGen ||
          pageRouteCovered(context)) {
        return;
      }
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode && primary != from) {
        return;
      }
      if (index < _focusRails.length) {
        _focusRailAt(index, generation: generation);
        return;
      }
      if (attempt < 180) {
        _waitNextRail(
          index,
          from,
          attempt: attempt + 1,
          generation: generation,
        );
      } else {
        traceFocus('rail-wait-miss $index');
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 回到上一分区：上一板块的卡片行（不是它的标题，
  /// 否则上键要在标题与卡片间多走一步且容易绕圈），
  /// 第一板块上方回分类行。
  bool _focusAboveRail(int index, {int attempt = 0, int? generation}) {
    final gen = generation ?? ++_railFocusGen;
    if (gen != _railFocusGen) return true;
    for (var i = index - 1; i >= 0; i--) {
      if (_focusRailCard(_focusRails[i])) return true;
      if (_focusRailEntry(_focusRails[i])) return true;
    }
    if (index > 0 && attempt < 6) {
      if (_scrollToRail(_focusRails[index - 1], down: false)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _focusAboveRail(index, attempt: attempt + 1, generation: gen);
          }
        });
        return true;
      }
    }
    final category = _categoryEntry;
    if (category != null) {
      revealFocus(category);
      return true;
    }
    if (focusNodeAttached(_heroPlay)) {
      revealFocus(_heroPlay);
      return true;
    }
    return false;
  }

  /// TV/平板首页显式焦点链（Jordan 口述 + 板块下行）：
  /// 顶栏/顶功能区 → Hero 立即播放/收藏 → 分类行 →
  /// 继续观看 → 热门剧 → 漫剧/真人/AI 等分类板块 →
  /// 为你推荐 → 追剧速递，逐排下行、上键原路返回；
  /// 行内左右走，左边缘回侧栏发现钮（平板/TV 同口径）。
  KeyEventResult _onRemoteKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    final up = key == LogicalKeyboardKey.arrowUp;
    final left = key == LogicalKeyboardKey.arrowLeft;
    final right = key == LogicalKeyboardKey.arrowRight;
    if (!down && !up && !left && !right) return KeyEventResult.ignored;
    // 连按时 primaryFocus 还没更新到上一键落点，认意图目标。
    final primary = intendedFocusNode() ?? FocusManager.instance.primaryFocus;
    // 弹窗/输入框抢键边界：焦点在弹窗路由或文本框里时
    // 页面段表让位，不吃方向键。
    final primaryContext = primary?.context;
    if (pageRouteCovered(context) ||
        (primaryContext != null && focusedTextField() != null)) {
      return KeyEventResult.ignored;
    }
    // 新方向键作废上一条板块滚动/等待重试链，不事后抢焦；
    // 本键新起的链在 _focusRailAt/_focusAboveRail 里再递增。
    _railFocusGen++;
    // 冷启动/返回后焦点悬空（null 或只剩 scope）：第一下
    // 方向键先落本页首个落点，不让遥控像没反应。
    if (primary == null || primary is FocusScopeNode) {
      if (focusNodeAttached(_headerSource)) {
        revealFocus(_headerSource);
      } else if (focusNodeAttached(_heroPlay)) {
        revealFocus(_heroPlay);
      } else if (_categoryEntry case final category?) {
        revealFocus(category);
      } else {
        _focusRailAt(0);
      }
      return KeyEventResult.handled;
    }
    // 长按连发走 immediate 滚动，不叠动画（见行内左右）。
    final repeat = event is KeyRepeatEvent;

    void exitLeft() {
      // 平板/TV 左边缘都回侧栏发现钮（TV 壳层已是左侧栏，
      // 不再停住装死）。
      AppShellState.of(context)?.focusSideHome();
    }

    final header = [
      _headerSource,
      _headerSearch,
      _headerHide,
      _headerSwipe,
      _headerRanking,
    ].where(focusNodeAttached).toList();
    // 节点与分类成对登记：部分胶囊未构建被过滤时，
    // 下标不能再回查 _categoryTabs 造成错位串号。
    final categoryPairs = [
      for (final tab in _categoryTabs)
        if (focusNodeAttached(_categoryFocus[tab.id]))
          (tab, _categoryFocus[tab.id]!),
    ];
    final categories = [for (final pair in categoryPairs) pair.$2];
    final headerAt = header.indexOf(primary);
    if (headerAt >= 0) {
      if (down) {
        // 糖葫芦首页：顶栏功能下键到分类胶囊，再下进栅格。
        if (categories.isNotEmpty) {
          revealFocus(_categoryEntry ?? categories.first);
        } else if (focusNodeAttached(_gridFirstFocus)) {
          revealFocus(_gridFirstFocus);
        }
      } else if (right) {
        if (headerAt + 1 < header.length) {
          revealFocus(header[headerAt + 1]);
        } else {
          // 顶栏右端续到追剧日历（侧栏日历钮）。
          AppShellState.of(context)?.focusSideCalendar();
        }
      } else if (left) {
        if (headerAt > 0) {
          revealFocus(header[headerAt - 1]);
        } else {
          exitLeft();
        }
      }
      return KeyEventResult.handled;
    }
    if (primary == _heroPlay || primary == _heroFavorite) {
      if (right && primary == _heroPlay) _focusNode(_heroFavorite);
      if (left && primary == _heroFavorite) _focusNode(_heroPlay);
      if (left && primary == _heroPlay) exitLeft();
      if (down) {
        final category = _categoryEntry;
        if (category != null) {
          revealFocus(category);
        } else {
          _focusRailAt(0);
        }
      }
      if (up) {
        if (focusNodeAttached(_headerSource)) {
          revealFocus(_headerSource);
        } else {
          // 电视形态 Hero 上方是壳层顶功能区（站源首钮）。
          AppShellState.of(context)?.focusTopFunctional();
        }
      }
      return KeyEventResult.handled;
    }
    final categoryAt = categories.indexOf(primary);
    if (categoryAt >= 0) {
      _lastCategoryId = categoryPairs[categoryAt].$1.id;
      // 胶囊左右移动即原地切换栅格分类（糖葫芦口径），
      // 不再 OK 跳分类页；目标分类在移动后选中。
      if ((right && categoryAt + 1 < categories.length) ||
          (left && categoryAt > 0)) {
        final target = categoryPairs[categoryAt + (right ? 1 : -1)].$1;
        _lastCategoryId = target.id;
        _explore.select(target.id);
      }
      if (right && categoryAt + 1 < categories.length) {
        revealFocus(categories[categoryAt + 1]);
      } else if (left) {
        if (categoryAt > 0) {
          revealFocus(categories[categoryAt - 1]);
        } else {
          exitLeft();
        }
      } else if (up) {
        if (focusNodeAttached(_headerSource)) {
          revealFocus(_headerSource);
        } else {
          // TV 分类胶囊上键回壳层顶功能区（站源首钮）。
          AppShellState.of(context)?.focusTopFunctional();
        }
      } else if (down) {
        // 分类胶囊下键进单栅格第一张图。
        if (focusNodeAttached(_gridFirstFocus)) {
          revealFocus(_gridFirstFocus);
        }
      }
      return KeyEventResult.handled;
    }
    for (var i = 0; i < _focusRails.length; i++) {
      final group = _focusRails[i];
      if (primary == group.titleNode || primary == group.actionNode) {
        final onTitle = primary == group.titleNode;
        if (down) {
          if (!_focusRailCard(group)) _focusRailAt(i + 1);
        } else if (up) {
          _focusAboveRail(i);
        } else if (right) {
          if (onTitle) _focusNode(group.actionNode);
        } else if (left) {
          if (!onTitle && focusNodeAttached(group.titleNode)) {
            revealFocus(group.titleNode!);
          } else {
            exitLeft();
          }
        }
        return KeyEventResult.handled;
      }
      final cardAt = group.itemIds.indexWhere(
        (id) => TvFocusMemory.nodeFor(group.scope, id) == primary,
      );
      if (cardAt < 0) continue;
      if (right || left) {
        // 行内左右只走相邻一张；目标未构建（懒横滑屏外）时
        // 先把本行滚一卡宽再落焦，不能跳过它落到更远的卡，
        // 更不能送到别的分区。长按连发 immediate 不叠动画。
        final targetAt = cardAt + (right ? 1 : -1);
        if (targetAt < 0) {
          exitLeft();
        } else if (targetAt < group.itemIds.length) {
          final node = TvFocusMemory.nodeFor(
            group.scope,
            group.itemIds[targetAt],
          );
          if (focusNodeAttached(node)) {
            revealFocus(node);
          } else {
            ensureFocus(
              node,
              scrollIntoView: () {
                final scrollable = primary.context == null
                    ? null
                    : Scrollable.maybeOf(primary.context!);
                final position = scrollable?.position;
                if (position == null || position.axis != Axis.horizontal) {
                  return;
                }
                final target = (position.pixels + (right ? 320 : -320)).clamp(
                  position.minScrollExtent,
                  position.maxScrollExtent,
                );
                if (repeat) {
                  position.jumpTo(target);
                } else {
                  unawaited(
                    position.animateTo(
                      target,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                    ),
                  );
                }
              },
            );
          }
        }
        // 行尾右键停住，不跨区。
      } else if (down) {
        if (i + 1 < _focusRails.length) {
          _focusRailAt(i + 1);
        } else if (_sectionsPending) {
          // 下一板块还没登记（晚到板块插到推荐排上方）：
          // 等它登记再落标题，不吞下键。
          _waitNextRail(i + 1, primary, generation: _railFocusGen);
        }
      } else if (up) {
        // 卡上键回本板块标题：标题在屏外未构建时先按锚点
        // 滚回再落焦（ensureFocus），不能直接 revealFocus
        // 落空或跳过标题去上一板块；实在落不上回上一分区，
        // 不让焦点掉到路由 scope。
        if (group.titleNode != null) {
          ensureFocus(
            group.titleNode!,
            scrollIntoView: () => _scrollToRail(group, down: false),
            fallback: () => _focusAboveRail(i),
          );
        } else {
          _focusAboveRail(i);
        }
      }
      return KeyEventResult.handled;
    }
    // 焦点落在段表没登记的节点（新控件/记忆串号）时不能
    // 被显式段吞键层困死上下左右全不动：先几何移动一格，
    // 移不动就回本页首落点（站源钮/分类行）。
    final direction = down
        ? TraversalDirection.down
        : up
        ? TraversalDirection.up
        : left
        ? TraversalDirection.left
        : TraversalDirection.right;
    if (primary.focusInDirection(direction)) {
      return KeyEventResult.handled;
    }
    if (focusNodeAttached(_headerSource)) {
      revealFocus(_headerSource);
    } else if (_categoryEntry case final category?) {
      revealFocus(category);
    } else {
      _focusRailAt(0);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    _heroTabActive = TickerMode.of(context);
    _heroForeground = ShellForeground.of(context);
    _screenHeight = MediaQuery.sizeOf(context).height;
    final form = AppScope.formFactorOf(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    // 参考图手机左右边距约 16（令牌 pageInset 手机档 24 偏大，见汇报令牌建议）。
    // 宽屏内容限宽约 1680 居中：超宽屏边距随之增大，板块/卡片不被拉散。
    final inset = form == FormFactor.phone
        ? 16.0
        : V3.pageInset(form) +
              (form == FormFactor.window || form == FormFactor.pad
                  ? math.max(0.0, (screenWidth - 1680) / 2)
                  : 0.0);
    final cardWidth = switch (form) {
      // 手机按屏宽算：一屏约 3 张露边可滑（inset 两侧 + 2 个间距）。
      FormFactor.phone =>
        ((MediaQuery.sizeOf(context).width - inset * 2 - 11 * 2) / 3.25).clamp(
          98.0,
          110.0,
        ),
      // 平板/窗口卡宽随屏宽收放，窄窗口不挤、宽屏不稀。
      FormFactor.pad => (screenWidth / 7.2).clamp(132.0, 152.0),
      FormFactor.television => 300.0,
      FormFactor.window => (screenWidth / 9.6).clamp(138.0, 164.0),
    };
    return ListenableBuilder(
      listenable: Listenable.merge([_explore, widget.store]),
      builder: (context, _) {
        final source = _explore.source;
        if (source == null) {
          return Scaffold(
            backgroundColor: V3.bgPrimary,
            body: StatusView(
              title: tr('还没有站源'),
              message: !widget.store.transformed
                  ? tr('站源暂不可用，请稍后重试')
                  : SourceSite.values.isEmpty
                  ? tr('先添加一个站源模块，再回来发现好剧')
                  : tr('站源都关掉了，在 模块 › 仓库与接口 或 模块 › 已安装 开启一个再回来'),
              icon: Icons.extension_outlined,
              action: widget.store.profile.admin ? tr('管理站源') : null,
              autofocus: true,
              onAction: widget.store.profile.admin
                  ? () => openPage(
                      context,
                      (_) => ModulesPage(store: widget.store),
                    )
                  : null,
            ),
          );
        }
        if (_tmdbKeyLoaded != widget.store.tmdbApiKey) {
          final key = widget.store.tmdbApiKey;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _tmdbKeyLoaded != key) {
              unawaited(_loadTmdb(key));
            }
          });
        }
        _ensureRank(_explore);
        final recommendTab = _explore.tabs.contains(recommendTabConst)
            ? recommendTabConst
            : _explore.tabs.firstOrNull;
        final feed = recommendTab == null
            ? null
            : _explore.feedOf(recommendTab);
        final favorites = _unique(widget.store.favorites).take(12).toList();
        final historySeen = <String>{};
        final history = [
          for (final entry in widget.store.history)
            if (historySeen.add(entry.drama.id)) entry,
        ].take(12).toList();
        final rankItems = _unique(
          _rankFeed?.items ?? const <Drama>[],
        ).take(12).toList();
        final sections = _homeSections(hasRank: _rankTab != null);
        _scheduleSections(
          source.id,
          sections,
          immediate: form == FormFactor.pad || form == FormFactor.television,
        );
        // 同一剧在榜单与多个板块重复出现时 Hero 只留一页，
        // 轮播不重复翻同一张封面（推荐 feed 同样去重）。
        final heroSeen = <String>{};
        bool heroFresh(Drama drama) =>
            drama.cover.isNotEmpty &&
            heroSeen.add('${drama.source}|${drama.id}');
        var hero = (feed?.items ?? const <Drama>[])
            .where(heroFresh)
            .take(ExploreFeed.featuredCount)
            .toList();
        final heroFromFeed = hero.isNotEmpty;
        if (hero.isEmpty) {
          // 推荐为空/失败但分类板块已有内容（如贝乐虎 home 只给
          // 分类）：用同站榜单/板块条目兜底 Hero，不让上半屏
          // 空白转圈，下方板块却已经出内容。
          hero =
              [
                    ...rankItems,
                    for (final section in sections)
                      ...(_sectionFeeds[section.tab.id]?.items ??
                          const <Drama>[]),
                  ]
                  .where(
                    (drama) => drama.source == source.id && heroFresh(drama),
                  )
                  .take(ExploreFeed.featuredCount)
                  .toList();
        }
        // 板块/榜单还在路上时 Hero 空着是「加载中」不是「没有剧」，
        // 不先闪一帧空状态+重试再被兜底内容顶掉。
        final heroPending =
            _sectionQueue.isNotEmpty ||
            (_rankFeed?.loading ?? false) ||
            sections.any(
              (section) => _sectionFeeds[section.tab.id]?.loading ?? false,
            );
        _heroCount = hero.length;
        if (_heroIndex >= hero.length) _heroIndex = 0;
        final heroIds = hero.map((drama) => drama.id).toSet();
        var recommendAll = (feed?.items ?? const <Drama>[])
            .where((drama) => !heroIds.contains(drama.id))
            .toList();
        // 首屏 feed 常只有 6 条、Hero 占 5 条，推荐只剩 1 张：
        // 不够一排就补拉下一页（cumulative feed 会返回全量）。
        if (feed != null &&
            recommendAll.length < 12 &&
            feed.canLoadMore &&
            _recommendFillAt != feed.items.length) {
          _recommendFillAt = feed.items.length;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && feed.canLoadMore) unawaited(feed.loadMore());
          });
        }
        // 拉不到更多时用 Hero 条目补齐，避免推荐排大片空白。
        // 兜底 Hero 来自板块时不补，避免与板块整排重复。
        if (heroFromFeed &&
            recommendAll.length < 6 &&
            feed != null &&
            !feed.loading &&
            !feed.canLoadMore) {
          recommendAll = [
            ...recommendAll,
            ...hero.where((drama) => !recommendAll.contains(drama)),
          ];
        }
        final recommend = _rotated(
          recommendAll,
          _recommendOffset,
        ).take(12).toList();

        final remote = form == FormFactor.pad || form == FormFactor.television;
        // 焦点分区按视觉顺序登记，与下方 slivers 一一对应：
        // 平板继续观看在热门前，电视继续观看在推荐后。
        _RailFocusGroup railGroup(
          String scope,
          List<Drama> items, {
          bool title = true,
          bool action = false,
        }) => _RailFocusGroup(
          anchor: _railAnchor(scope),
          scope: scope,
          itemIds: [for (final drama in items) drama.id],
          titleNode: remote && title ? _railTitleNode(scope) : null,
          actionNode: remote && action ? _railActionNode(scope) : null,
        );
        final continueGroup = railGroup('home:continue', [
          for (final entry in history) entry.drama,
        ]);
        final sectionGroups = <_RailFocusGroup>[];
        for (final section in sections) {
          final items = _unique(
            _sectionFeeds[section.tab.id]?.items ?? const <Drama>[],
          ).take(12).toList();
          if (items.isNotEmpty) {
            sectionGroups.add(
              railGroup('home:section:${source.id}:${section.tab.id}', items),
            );
          } else if (section.isHot &&
              (_sectionFeeds[section.tab.id] == null ||
                  _sectionFeeds[section.tab.id]!.loading ||
                  _sectionFeeds[section.tab.id]!.error.isNotEmpty)) {
            sectionGroups.add(
              railGroup(
                'home:section:${source.id}:${section.tab.id}',
                const [],
                action: true,
              ),
            );
          }
        }
        _focusRails = [
          if (form != FormFactor.television && history.isNotEmpty)
            continueGroup,
          if (!remote && rankItems.isNotEmpty && _rankTab != null)
            railGroup('home:rank:${_rankTab!.id}', rankItems),
          ...sectionGroups,
          if (!remote && recommend.isNotEmpty)
            railGroup(
              'home:recommend:${source.id}',
              recommend,
              action: recommendAll.length > recommend.length,
            ),
          if (form == FormFactor.television && history.isNotEmpty)
            continueGroup,
          if (!remote && _tmdbTrends.isNotEmpty)
            railGroup('home:tmdb', [
              for (final trend in _tmdbTrends) trend.toDrama(),
            ], title: false),
          if (favorites.isNotEmpty) railGroup('home:favorites', favorites),
        ];

        final homeScaffold = Scaffold(
          backgroundColor: V3.bgPrimary,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (form == FormFactor.television)
                _FocusBackdrop(backdrop: _backdrop),
              RefreshIndicator(
                color: Colors.white,
                backgroundColor: V3.bgCard,
                onRefresh: _refreshAll,
                child: CustomScrollView(
                  controller: _scroll,
                  // TV/平板预构建全部板块：锚点与焦点节点都在树上，
                  // 下键按锚点精确落焦，不靠盲滚撞未构建板块。
                  cacheExtent: remote ? 4000 : null,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    // 糖葫芦式遥控首页：无 Hero、无横滑带，
                    // 顶栏功能 → 分类胶囊 → 单栅格。平板顶栏
                    // 是悬浮 overlay，先留出其高度；电视顶栏
                    // 在壳层，不占首页。
                    if (remote && form == FormFactor.pad)
                      const SliverToBoxAdapter(child: SizedBox(height: 76)),
                    if (!remote)
                      SliverToBoxAdapter(
                        child: Padding(
                          // 整幅 Hero 贴顶：手机/平板/窗口顶部叠站源与
                          // 圆形图标组，电视端分类行在 Hero 上方。
                          padding: EdgeInsets.only(
                            top: form == FormFactor.television ? 14 : 0,
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: switch (form) {
                                FormFactor.television =>
                                  MediaQuery.sizeOf(context).height / 3,
                                FormFactor.window =>
                                  (MediaQuery.sizeOf(context).height * 0.58)
                                      .clamp(440.0, 640.0),
                                _ => double.infinity,
                              },
                            ),
                            child: _HeroCard(
                              form: form,
                              items: hero,
                              loading: (feed?.loading ?? false) || heroPending,
                              error: feed?.error ?? '',
                              onRetry: feed == null
                                  ? null
                                  : () => unawaited(feed.reload(force: true)),
                              pager: _pager,
                              index: _heroIndex,
                              inset: inset,
                              isFavorite: (drama) =>
                                  widget.store.isFavorite(drama.id),
                              onPageChanged: (i) {
                                // 换页前焦点在 Hero 按钮上时，换页后
                                // 节点迁到新页、焦点可能掉回 scope，
                                // 下一帧抢回同一按钮，不回侧栏首页。
                                final heroNode =
                                    FocusManager.instance.primaryFocus ==
                                        _heroPlay
                                    ? _heroPlay
                                    : FocusManager.instance.primaryFocus ==
                                          _heroFavorite
                                    ? _heroFavorite
                                    : null;
                                setState(() => _heroIndex = i);
                                if (heroNode != null) {
                                  WidgetsBinding.instance.addPostFrameCallback((
                                    _,
                                  ) {
                                    final now =
                                        FocusManager.instance.primaryFocus;
                                    if (mounted &&
                                        (now == null ||
                                            now is FocusScopeNode) &&
                                        focusNodeAttached(heroNode)) {
                                      heroNode.requestFocus();
                                    }
                                  });
                                }
                                // 自动/手动换页后都停留满 5 秒再换。
                                _scheduleHero();
                                if (form == FormFactor.television &&
                                    i < hero.length) {
                                  _backdrop.value = hero[i];
                                }
                              },
                              // 手动滑动先停表；换页成功由
                              // onPageChanged 重新计时，没换页
                              // （滑回去）则 8 秒后恢复轮播。
                              onUserDrag: () =>
                                  _scheduleHero(const Duration(seconds: 8)),
                              // 按住海报暂停轮播，松手重新计满 5 秒。
                              onPressChanged: (pressed) => pressed
                                  ? _heroClock.press()
                                  : _heroClock.release(),
                              onPlay: (drama) => _open(drama, autoplay: true),
                              onDetail: _open,
                              onToggleFavorite: _toggleFavorite,
                              onFocusChanged: _heroFocusChanged,
                              playFocusNode: remote ? _heroPlay : null,
                              favoriteFocusNode: remote ? _heroFavorite : null,
                              tmdbScoreOf: _tmdbScoreOf,
                            ),
                          ),
                        ),
                      ),
                    // 分类胶囊紧跟 Hero 首屏可见，不再沉到板块下方。
                    if (form != FormFactor.television &&
                        _categoryTabs.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 14, 0, 0),
                          child: _CategoryRow(
                            tabs: _categoryTabs,
                            inset: inset,
                            nodeOf: remote ? _categoryNode : null,
                            onTap: remote
                                ? (tab) {
                                    _lastCategoryId = tab.id;
                                    _explore.select(tab.id);
                                  }
                                : _openCategory,
                            selectedId: remote ? _explore.tab.id : null,
                          ),
                        ),
                      ),
                    if (form == FormFactor.television &&
                        _categoryTabs.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 18, 0, 0),
                          child: _CategoryRow(
                            tabs: _categoryTabs,
                            inset: inset,
                            television: true,
                            nodeOf: _categoryNode,
                            selectedId: _explore.tab.id,
                            onTap: (tab) {
                              _lastCategoryId = tab.id;
                              _explore.select(tab.id);
                            },
                          ),
                        ),
                      ),
                    if (remote)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(inset, 16, inset, 40),
                        sliver:
                            (_explore.feed?.items ?? const <Drama>[]).isEmpty
                            ? SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 80),
                                  child: Center(
                                    child: (_explore.feed?.loading ?? false)
                                        ? const CircularProgressIndicator(
                                            color: Colors.white,
                                          )
                                        : Text(
                                            tr('这里还没有剧'),
                                            style: const TextStyle(
                                              color: Colors.white70,
                                            ),
                                          ),
                                  ),
                                ),
                              )
                            : DramaSliverGrid(
                                items: _unique(
                                  _explore.feed?.items ?? const <Drama>[],
                                ),
                                firstFocusNode: _gridFirstFocus,
                                onOpen: _open,
                                // 快速追剧六键可达：卡下键进胶囊
                                // OK 切换，长按/菜单键同路径；
                                // 首页已随 store 重建，标签即时更新。
                                onMore: (drama) =>
                                    quickFollow(context, widget.store, drama),
                                followedOf: (drama) =>
                                    widget.store.isFavorite(drama.id),
                                onUpEdge: () {
                                  final entry = _categoryEntry;
                                  if (entry != null) revealFocus(entry);
                                },
                                onLeftEdge: () =>
                                    AppShellState.of(context)?.focusSideHome(),
                              ),
                      ),
                    if (!remote &&
                        form != FormFactor.television &&
                        history.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:continue'),
                          padding: EdgeInsets.fromLTRB(inset, 18, 0, 0),
                          child: _ContinueRail(
                            entries: history,
                            width: cardWidth,
                            inset: inset,
                            onTitleTap: () => openPage(
                              context,
                              (_) => HistoryPage(store: widget.store),
                            ),
                            onOpen: (entry) =>
                                _open(entry.drama, autoplay: true),
                            note: widget.store.historyAutoSwitchNote,
                            titleFocusNode: remote
                                ? _railTitleNode('home:continue')
                                : null,
                            remoteFocus: remote,
                            onCardFocus: (drama) =>
                                _cardFocused('home:continue', drama),
                          ),
                        ),
                      ),
                    // TV 单栅格下方板块六键不可达，不渲染（热门走顶栏排行榜）。
                    if (!remote && rankItems.isNotEmpty && _rankTab != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:rank:${_rankTab!.id}'),
                          padding: EdgeInsets.fromLTRB(inset, 18, 0, 0),
                          child: _Rail(
                            title: tr('热门剧'),
                            scope: 'home:rank:${_rankTab!.id}',
                            onTitleTap: () => openPage(
                              context,
                              (_) => RankingsPage(store: widget.store),
                            ),
                            items: rankItems,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            titleFocusNode: remote
                                ? _railTitleNode('home:rank:${_rankTab!.id}')
                                : null,
                            remoteFocus: remote,
                            onCardFocus: (drama) => _cardFocused(
                              'home:rank:${_rankTab!.id}',
                              drama,
                            ),
                            onOpen: _open,
                            scoreOf: _tmdbScoreOf,
                          ),
                        ),
                      ),
                    if (!remote)
                      for (final section in sections)
                        // 热门剧板块：加载中留骨架、失败留重试；
                        // 加载完确实没数据就整排隐藏，不留空白板块。
                        if (section.isHot &&
                            (_sectionFeeds[section.tab.id]?.items ??
                                    const <Drama>[])
                                .isEmpty &&
                            (_sectionFeeds[section.tab.id] == null ||
                                _sectionFeeds[section.tab.id]!.loading ||
                                _sectionFeeds[section.tab.id]!
                                    .error
                                    .isNotEmpty))
                          SliverToBoxAdapter(
                            child: Padding(
                              key: _railAnchor(
                                'home:section:${source.id}:${section.tab.id}',
                              ),
                              padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                              child: _EmptyRail(
                                title: section.title,
                                inset: inset,
                                television: form == FormFactor.television,
                                titleFocusNode: remote
                                    ? _railTitleNode(
                                        'home:section:${source.id}:${section.tab.id}',
                                      )
                                    : null,
                                retryFocusNode: remote
                                    ? _railActionNode(
                                        'home:section:${source.id}:${section.tab.id}',
                                      )
                                    : null,
                                loading:
                                    _sectionFeeds[section.tab.id] == null ||
                                    _sectionFeeds[section.tab.id]!.loading,
                                error:
                                    _sectionFeeds[section.tab.id]?.error ?? '',
                                onTitleTap: () => openPage(
                                  context,
                                  (_) => ExplorePage(
                                    store: widget.store,
                                    initialTabId: section.tab.id,
                                  ),
                                ),
                                onRetry: () {
                                  final feed = _explore.feedOf(section.tab);
                                  _sectionFeeds[section.tab.id] = feed;
                                  unawaited(feed.reload(force: true));
                                },
                              ),
                            ),
                          )
                        else if ((_sectionFeeds[section.tab.id]?.items ??
                                const <Drama>[])
                            .isNotEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              key: _railAnchor(
                                'home:section:${source.id}:${section.tab.id}',
                              ),
                              padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                              child: _Rail(
                                title: section.title,
                                scope:
                                    'home:section:${source.id}:${section.tab.id}',
                                onTitleTap: () => openPage(
                                  context,
                                  (_) => ExplorePage(
                                    store: widget.store,
                                    initialTabId: section.tab.id,
                                  ),
                                ),
                                items: _unique(
                                  _sectionFeeds[section.tab.id]!.items,
                                ).take(12).toList(),
                                width: cardWidth,
                                inset: inset,
                                landscape: form == FormFactor.television,
                                titleFocusNode: remote
                                    ? _railTitleNode(
                                        'home:section:${source.id}:${section.tab.id}',
                                      )
                                    : null,
                                remoteFocus: remote,
                                onCardFocus: (drama) => _cardFocused(
                                  'home:section:${source.id}:${section.tab.id}',
                                  drama,
                                ),
                                onOpen: _open,
                                scoreOf: _tmdbScoreOf,
                              ),
                            ),
                          ),
                    if (!remote && recommend.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:recommend:${source.id}'),
                          padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                          child: _Rail(
                            title: tr('为你推荐'),
                            scope: 'home:recommend:${source.id}',
                            onTitleTap: () => openPage(
                              context,
                              (_) => ExplorePage(
                                store: widget.store,
                                initialTabId: recommendTabConst.id,
                              ),
                            ),
                            actionLabel: tr('换一换'),
                            actionIcon: Icons.refresh_rounded,
                            onAction: recommendAll.length > recommend.length
                                ? () => setState(
                                    () => _recommendOffset =
                                        (_recommendOffset + 6) %
                                        recommendAll.length,
                                  )
                                : null,
                            items: recommend,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            titleFocusNode: remote
                                ? _railTitleNode('home:recommend:${source.id}')
                                : null,
                            actionFocusNode:
                                remote && recommendAll.length > recommend.length
                                ? _railActionNode('home:recommend:${source.id}')
                                : null,
                            remoteFocus: remote,
                            onCardFocus: (drama) => _cardFocused(
                              'home:recommend:${source.id}',
                              drama,
                            ),
                            onOpen: _open,
                            scoreOf: _tmdbScoreOf,
                          ),
                        ),
                      ),
                    if (!remote &&
                        form == FormFactor.television &&
                        history.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:continue'),
                          padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                          child: _ContinueRail(
                            entries: history,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            onTitleTap: () => openPage(
                              context,
                              (_) => HistoryPage(store: widget.store),
                            ),
                            onOpen: (entry) =>
                                _open(entry.drama, autoplay: true),
                            note: widget.store.historyAutoSwitchNote,
                            titleFocusNode: remote
                                ? _railTitleNode('home:continue')
                                : null,
                            remoteFocus: remote,
                            onCardFocus: (drama) =>
                                _cardFocused('home:continue', drama),
                          ),
                        ),
                      ),
                    if (!remote && _tmdbTrends.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:tmdb'),
                          padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                          child: _Rail(
                            title: tr('TMDB 每周趋势'),
                            scope: 'home:tmdb',
                            items: [
                              for (final trend in _tmdbTrends) trend.toDrama(),
                            ],
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            remoteFocus: remote,
                            onCardFocus: (drama) =>
                                _cardFocused('home:tmdb', drama),
                            scoreOf: (drama) =>
                                drama.score.isEmpty ? null : drama.score,
                            // 趋势不是站源内容：点开去当前站源搜片名。
                            onOpen: (drama) => openSearch(
                              context,
                              widget.store,
                              source,
                              query: drama.title,
                            ),
                          ),
                        ),
                      ),
                    if (!remote && favorites.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          key: _railAnchor('home:favorites'),
                          padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                          child: _Rail(
                            title: tr('追剧速递'),
                            scope: 'home:favorites',
                            // 只保留标题 > 进追剧 tab，右侧不再重复放「全部」。
                            onTitleTap: () => AppShellState.of(
                              context,
                            )?.selectTab(AppTab.follow),
                            items: favorites,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            titleFocusNode: remote
                                ? _railTitleNode('home:favorites')
                                : null,
                            remoteFocus: remote,
                            onCardFocus: (drama) =>
                                _cardFocused('home:favorites', drama),
                            onOpen: _open,
                            scoreOf: _tmdbScoreOf,
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        // 悬浮底栏高 64 + 上下 padding 20，再加安全区与间距，
                        // 最后一排卡片副标题不被底栏遮住。
                        height: form == FormFactor.phone
                            ? 64 + 10 + ShellTabBar.bottomInsetOf(context) + 36
                            : form == FormFactor.television
                            ? 48
                            : 40,
                      ),
                    ),
                  ],
                ),
              ),
              // 顶栏控件锁定位置：叠在滚动区外固定，
              // 不随 Hero/内容滚动移位或消失；TV 顶部
              // 导航已含站源/搜索等，不再重复叠顶栏。
              if (form != FormFactor.television)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Stack(
                    children: [
                      // 顶部渐变保证滑到亮色封面时控件
                      // 仍可读，首屏与 Hero 顶渐变叠加。
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  V3.bgPrimary.withValues(alpha: 0.5),
                                  V3.bgPrimary.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: V3SourceHeader(
                            inset: form == FormFactor.phone ? 16 : inset,
                            showSearch: false,
                            wideSearch:
                                form == FormFactor.window ||
                                form == FormFactor.pad,
                            sourceFocusNode: form == FormFactor.pad
                                ? _headerSource
                                : null,
                            searchFocusNode: form == FormFactor.pad
                                ? _headerSearch
                                : null,
                            onSearch: () =>
                                openSearch(context, widget.store, source),
                            sourceName: source.name,
                            onSwitchSource: (anchor) =>
                                pickSource(anchor, widget.store),
                            // 顶部圆形图标组逐个接真实功能：
                            // 刷一刷=上下滑随机看、排行榜常驻。
                            actions: [
                              // 模糊封面钮不能只在发现页有：
                              // V3 首页封面同样会被模糊，首页
                              // 必须能当场恢复（与原版顶栏一致）。
                              // 极窄屏六钮挤不下时让位，发现页仍有。
                              if (widget.store.blurCoversButton &&
                                  MediaQuery.sizeOf(context).width >= 360)
                                if (CoverBlurScope.of(context)
                                    case final blur?) ...[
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
                                ],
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
                                    seed: [...hero, ...recommendAll],
                                  ),
                                ),
                              ),
                              // 排行榜/日历入口随站源能力显隐：
                              // 当前站源没有榜单/日期数据就隐藏，
                              // 不留点进去空白的入口。
                              SourceFeatureGate(
                                store: widget.store,
                                feature: SourceFeature.ranking,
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
                              // 有侧栏（平板/PC）时日历只留侧栏
                              // 一处，首页顶栏不再重复；手机/TV
                              // 无侧栏，保留顶栏入口。
                              if (form == FormFactor.phone ||
                                  form == FormFactor.television)
                                SourceFeatureGate(
                                  store: widget.store,
                                  feature: SourceFeature.calendar,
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
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
        if (!remote) return homeScaffold;
        // 显式段标记：段内方向键只走上表，几何回退已拆，
        // 表外缝隙停住不乱跳（弹窗路由除外，见 focus_ring）。
        return ExplicitFocusScope(
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onRemoteKey,
            child: homeScaffold,
          ),
        );
      },
    );
  }

  List<Drama> _unique(List<Drama> items) {
    final seen = <String>{};
    return [
      for (final drama in items)
        if (seen.add(drama.id)) drama,
    ];
  }

  List<Drama> _rotated(List<Drama> items, int offset) {
    if (items.isEmpty || offset % items.length == 0) return items;
    final at = offset % items.length;
    return [...items.sublist(at), ...items.sublist(0, at)];
  }
}

/// TV 焦点联动背景：焦点卡剧照全幅铺底 + 渐变压暗，
/// 切换时交叉淡入。只监听 backdrop notifier，不拖整页重建；
/// 解码宽度封顶，低端盒子不爆内存。
class _FocusBackdrop extends StatelessWidget {
  const _FocusBackdrop({required this.backdrop});
  final ValueNotifier<Drama?> backdrop;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Drama?>(
    valueListenable: backdrop,
    builder: (context, drama, _) => AnimatedSwitcher(
      duration: V3.backdropFade,
      switchInCurve: V3.ease,
      switchOutCurve: V3.ease,
      child: drama == null || drama.cover.isEmpty
          ? const SizedBox.expand(key: ValueKey('backdrop-empty'))
          : Stack(
              key: ValueKey('backdrop-${drama.id}'),
              fit: StackFit.expand,
              children: [
                CoverImage(
                  drama: drama,
                  repository: AppScope.of(context).repository,
                  placeholder: const ColoredBox(color: V3.bgPrimary),
                  alignment: const Alignment(0, -0.45),
                  decodeWidth: 960,
                ),
                ColoredBox(
                  color: V3.bgPrimary.withValues(alpha: V3.backdropScrimAlpha),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x6617120F), V3.bgPrimary],
                      stops: [0.3, 1],
                    ),
                  ),
                ),
              ],
            ),
    ),
  );
}

/// 首页分类板块：一个分类 tab + 板块标题。
class _HomeSection {
  const _HomeSection(this.tab, this.title, {this.isHot = false});
  final CatalogCategory tab;
  final String title;

  /// 热门剧是首页固定板块：为空/失败时显示空态+重试，
  /// 不整排消失（其余分类板块为空仍隐藏，避免空排占屏）。
  final bool isHot;
}

/// 首页板块焦点分区：标题/动作钮 + 卡片行，方向键按分区走。
class _RailFocusGroup {
  const _RailFocusGroup({
    required this.anchor,
    required this.scope,
    required this.itemIds,
    this.titleNode,
    this.actionNode,
  });
  final GlobalKey anchor;
  final String scope;
  final List<String> itemIds;
  final FocusNode? titleNode;
  final FocusNode? actionNode;
}

/// 推荐 tab 常量别名，避免与局部变量重名。
const recommendTabConst = recommendTab;

/// 分类名本地化：「全部」走语言表，其余为站源原名。
String _categoryLabel(CatalogCategory tab) =>
    tab.id == CatalogCategory.all.id ? tr(tab.name) : tab.name;

/// 分类入口行：全部/榜单/题材 chips 横滑，点击进发现页对应分类。
class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.tabs,
    required this.inset,
    required this.onTap,
    this.television = false,
    this.nodeOf,
    this.selectedId,
  });
  final String? selectedId;
  final List<CatalogCategory> tabs;
  final double inset;
  final void Function(CatalogCategory tab) onTap;
  final bool television;
  final FocusNode Function(String id)? nodeOf;

  @override
  Widget build(BuildContext context) {
    // TV 分类胶囊对齐糖葫芦：高 64、行高 72、圆角 14、
    // 字 18、横内距 24。只在本行 television 分支局部
    // 覆盖，不改全局 chip token（十余处共用，手机/平板/
    // 窗口与经典主题 category_tabs 不受影响）。
    final rowHeight = television ? 72.0 : V3.chipRowHeight;
    final chipHeight = television ? 64.0 : V3.chipHeight;
    final radius = television ? 14.0 : V3.radiusChip;
    return SizedBox(
      height: rowHeight,
      // 全量构建（分类约二十个）：懒 ListView 会让屏外胶囊
      // 没有焦点节点，遥控右走落空像焦点消失；全建后
      // requestFocus + ensureVisible 把目标滚入。
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: television ? Clip.none : Clip.hardEdge,
        padding: EdgeInsets.only(right: inset),
        child: Row(
          children: [
            for (var i = 0; i < tabs.length; i++) ...[
              if (i > 0)
                SizedBox(width: television ? V3.chipGapTv : V3.chipGap),
              V3Pressable(
                focusNode: nodeOf?.call(tabs[i].id),
                onTap: () => onTap(tabs[i]),
                focusRadius: radius,
                child: Center(
                  // 深色玻璃胶囊：叠在 Hero 封面或暖黑底上都可读。
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tabs[i].id == selectedId
                          ? V3.pillWhite
                          : V3.circleButton,
                      borderRadius: BorderRadius.circular(
                        television ? 14 : 999,
                      ),
                      border: Border.all(color: V3.glassCardBorder),
                    ),
                    child: Container(
                      height: chipHeight,
                      alignment: Alignment.center,
                      padding: EdgeInsets.symmetric(
                        horizontal: television ? 24 : V3.chipPaddingH,
                      ),
                      child: Text(
                        _categoryLabel(tabs[i]),
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: television ? 18 : V3.fontChip,
                          fontWeight: FontWeight.w600,
                          color: tabs[i].id == selectedId
                              ? V3.onPillWhite
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Hero 长标题平衡断行：Flutter 贪心排版会把第一行塞满，
/// 14 字标题常剩单字孤行。按字宽估算（汉字 1、ASCII 约 0.55）
/// 在总宽中点附近手动断行，两行长度接近；断点避开标点行首，
/// 优先落在逗号/冒号之后。短标题原样返回。
String _balancedHeroTitle(String title, {int threshold = 11}) {
  final runes = title.runes.toList();
  if (runes.length <= threshold) return title;
  double unit(int r) => r < 0x1100 ? 0.55 : 1.0;
  final total = runes.fold<double>(0, (sum, r) => sum + unit(r));
  const noStart = '，。！？、：；）》】」』…·,.!?:;)';
  const preferAfter = '，、：；,;:';
  var best = -1;
  var bestScore = double.infinity;
  var acc = 0.0;
  for (var i = 0; i < runes.length - 1; i++) {
    acc += unit(runes[i]);
    final next = String.fromCharCode(runes[i + 1]);
    if (noStart.contains(next)) continue;
    // 两侧至少各留约 3 个汉字宽，避免断出短行。
    if (acc < 3 || total - acc < 3) continue;
    var score = (acc - total / 2).abs();
    if (preferAfter.contains(String.fromCharCode(runes[i]))) score -= 1.2;
    if (score < bestScore) {
      bestScore = score;
      best = i + 1;
    }
  }
  if (best <= 0) return title;
  return '${String.fromCharCodes(runes.take(best))}\n'
      '${String.fromCharCodes(runes.skip(best))}';
}

/// Hero 轮播：非电视端为内嵌圆角卡，电视端为全幅大图。
class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.form,
    required this.items,
    this.loading = false,
    this.error = '',
    this.onRetry,
    required this.pager,
    required this.index,
    required this.inset,
    required this.isFavorite,
    required this.onPageChanged,
    required this.onUserDrag,
    required this.onPressChanged,
    required this.onPlay,
    required this.onDetail,
    required this.onToggleFavorite,
    required this.onFocusChanged,
    this.tmdbScoreOf,
    this.playFocusNode,
    this.favoriteFocusNode,
  });
  final FormFactor form;
  final List<Drama> items;

  /// 推荐 feed 状态：加载中才转圈；加载完仍为空/失败显示
  /// 空状态+重试，不无限转圈占上半屏。
  final bool loading;
  final String error;
  final VoidCallback? onRetry;
  final PageController pager;
  final int index;
  final double inset;
  final bool Function(Drama drama) isFavorite;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onUserDrag;

  /// 手指按下/松开海报：按下暂停轮播，松手恢复。
  final ValueChanged<bool> onPressChanged;
  final void Function(Drama drama) onPlay;
  final void Function(Drama drama) onDetail;
  final void Function(Drama drama) onToggleFavorite;
  final ValueChanged<bool> onFocusChanged;
  final FocusNode? playFocusNode;
  final FocusNode? favoriteFocusNode;

  /// 按片名匹配到的 TMDB 评分（无匹配返回 null，元信息不显示）。
  final String? Function(Drama drama)? tmdbScoreOf;

  @override
  Widget build(BuildContext context) {
    final television = form == FormFactor.television;
    // 整幅 Hero：手机约六成屏高（竖版封面裁切焦点上移保脸），
    // 平板略矮，窗口固定高，电视 56% 屏高全幅。
    final card = ClipRRect(
      borderRadius: BorderRadius.zero,
      child: items.isEmpty
          ? DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [V3.ambientWarm, V3.bgSecondary],
                ),
              ),
              child: loading
                  ? const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    )
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(28, 72, 28, 28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              error.isEmpty
                                  ? Icons.movie_filter_outlined
                                  : Icons.cloud_off_rounded,
                              size: 44,
                              color: Colors.white.withValues(alpha: 0.72),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              error.isEmpty ? tr('这里还没有剧') : tr('暂时无法加载'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              error.isEmpty ? tr('换一个分类看看') : error,
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.45,
                                color: Colors.white.withValues(alpha: 0.78),
                              ),
                            ),
                            if (onRetry != null) ...[
                              const SizedBox(height: 20),
                              // 空态落点：重试钮挂 Hero 节点，
                              // 顶栏下键能落到它，遥控可达。
                              FilledButton(
                                focusNode: playFocusNode,
                                onPressed: onRetry,
                                child: Text(tr('重试')),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
            )
          : Stack(
              fit: StackFit.expand,
              children: [
                NotificationListener<ScrollStartNotification>(
                  onNotification: (notification) {
                    if (notification.dragDetails != null) onUserDrag();
                    return false;
                  },
                  child: PageViewEdgeGuard(
                    child: PageView.builder(
                      controller: pager,
                      itemCount: items.length,
                      onPageChanged: onPageChanged,
                      itemBuilder: (context, i) => ExcludeFocus(
                        // 电视端只让当前页按钮进焦点序，左右键不会跳到屏外页。
                        excluding: i != index,
                        child: _HeroPage(
                          drama: items[i],
                          television: television,
                          inset: inset,
                          favorite: isFavorite(items[i]),
                          // 不 autofocus：Hero 数据晚到会把冷启动
                          // 首焦从顶栏偷走；顶栏下键显式链到这里。
                          autofocusPlay: false,
                          onPlay: () => onPlay(items[i]),
                          onDetail: () => onDetail(items[i]),
                          onToggleFavorite: () => onToggleFavorite(items[i]),
                          onFocusChanged: onFocusChanged,
                          playFocusNode: i == index ? playFocusNode : null,
                          favoriteFocusNode: i == index
                              ? favoriteFocusNode
                              : null,
                          tmdbScore: tmdbScoreOf?.call(items[i]),
                        ),
                      ),
                    ),
                  ),
                ),
                if (items.length > 1)
                  Positioned(
                    // 宽屏 Hero 左文右图，指示器跟文案左对齐；其余居中。
                    left: form == FormFactor.window ? inset : 0,
                    right: form == FormFactor.window ? null : 0,
                    bottom: television ? 16 : 13,
                    child: Row(
                      mainAxisSize: form == FormFactor.window
                          ? MainAxisSize.min
                          : MainAxisSize.max,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => pager.animateToPage(
                              i,
                              duration: V3.long,
                              curve: V3.ease,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4.5,
                                vertical: 6,
                              ),
                              child: AnimatedContainer(
                                duration: V3.medium,
                                curve: V3.ease,
                                width: i == index ? 16 : 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: i == index
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.38),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
    // 按住暂停轮播、松手恢复；Listener 只旁听指针，
    // 不挡 PageView 滑动与按钮点击。
    final pressable = Listener(
      onPointerDown: (_) => onPressChanged(true),
      onPointerUp: (_) => onPressChanged(false),
      onPointerCancel: (_) => onPressChanged(false),
      child: card,
    );
    final screenHeight = MediaQuery.sizeOf(context).height;
    return switch (form) {
      FormFactor.phone => SizedBox(
        height: (screenHeight * 0.62).clamp(460.0, 600.0),
        child: pressable,
      ),
      // TV/平板 Hero 高度占屏高三分之一（Jordan 2026-12-18
      // 定版）：原 52%/56% 把分类与板块挤到首屏外。
      FormFactor.pad => SizedBox(height: screenHeight / 3, child: pressable),
      FormFactor.television => SizedBox(
        height: screenHeight / 3,
        child: pressable,
      ),
      FormFactor.window => SizedBox(
        height: (screenHeight * 0.58).clamp(440.0, 640.0),
        child: pressable,
      ),
    };
  }
}

class _HeroPage extends StatelessWidget {
  const _HeroPage({
    required this.drama,
    required this.onPlay,
    required this.onDetail,
    this.television = false,
    this.inset = 18,
    this.favorite = false,
    this.autofocusPlay = false,
    this.onToggleFavorite,
    this.onFocusChanged,
    this.tmdbScore,
    this.playFocusNode,
    this.favoriteFocusNode,
  });
  final Drama drama;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final bool television;
  final double inset;
  final bool favorite;
  final bool autofocusPlay;
  final VoidCallback? onToggleFavorite;
  final ValueChanged<bool>? onFocusChanged;
  final FocusNode? playFocusNode;
  final FocusNode? favoriteFocusNode;

  /// TMDB 评分（趋势匹配命中才有），进 Hero 元信息行。
  final String? tmdbScore;

  @override
  Widget build(BuildContext context) {
    if (television) return _televisionPage(context);
    // 宽屏（PC/平板横屏）右图左文，窄屏保持手机居中版式。
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= 840
          ? _widePage(context, constraints.maxWidth)
          : _cardPage(context),
    );
  }

  /// 宽屏 Hero（参考短剧之家 PC 版，合理化而非照搬）：
  /// 右侧约 46% 清晰竖版封面、左侧封面模糊氛围压暗，
  /// 标题/题材胶囊/简介/立即播放+收藏左对齐，封面不变形。
  Widget _widePage(BuildContext context, double width) {
    final titleSize = width >= 1280 ? 40.0 : 34.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        CoverBackdrop(
          drama: drama,
          sigma: 36,
          opacity: 0.6,
          overlay: const LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [Color(0xE617120F), Color(0x9917120F), Color(0x3317120F)],
            stops: [0, 0.55, 1],
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: width * 0.46,
          child: CoverImage(
            drama: drama,
            repository: AppScope.of(context).repository,
            placeholder: const ColoredBox(color: V3.bgSecondary),
            alignment: const Alignment(0, -0.35),
            decodeWidth: 1080,
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [V3.bgPrimary, Color(0x0017120F)],
              stops: [0.42, 0.72],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x4017120F),
                Color(0x0017120F),
                Color(0x6617120F),
                V3.bgPrimary,
              ],
              stops: [0, 0.3, 0.78, 1],
            ),
          ),
        ),
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onDetail,
              canRequestFocus: false,
              excludeFromSemantics: true,
              splashColor: Colors.transparent,
              highlightColor: Colors.white.withValues(alpha: 0.03),
            ),
          ),
        ),
        Positioned(
          left: inset,
          bottom: 56,
          width: math.min(width * 0.52, 620),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _balancedHeroTitle(drama.title, threshold: 15),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: drama.title.length > 22
                      ? titleSize - 10
                      : drama.title.length > 16
                      ? titleSize - 6
                      : titleSize,
                  height: 1.15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  color: Colors.white,
                  shadows: const [
                    Shadow(color: Color(0x99000000), blurRadius: 18),
                  ],
                ),
              ),
              if (_meta.isNotEmpty) ...[
                const SizedBox(height: 12),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: V3.circleButton,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: V3.glassCardBorder),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    child: Text(
                      _meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  drama.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: Colors.white.withValues(alpha: 0.88),
                    shadows: const [
                      Shadow(color: Color(0x80000000), blurRadius: 12),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _GradientPill(
                    icon: Icons.play_arrow_rounded,
                    label: tr('立即播放'),
                    onTap: onPlay,
                    height: V3.buttonHeight,
                    fontSize: V3.fontButton,
                    iconSize: 20,
                    focusNode: playFocusNode,
                    onFocusChanged: onFocusChanged,
                    focusRadius: V3.radiusButton,
                    revealOnly: true,
                  ),
                  const SizedBox(width: 12),
                  _GlassPill(
                    icon: favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    label: favorite ? tr('已收藏') : tr('加入收藏'),
                    onTap: onToggleFavorite,
                    focusNode: favoriteFocusNode,
                    onFocusChanged: onFocusChanged,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _televisionPage(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final decodeWidth = (size.width * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(720, 1600);
    final titleSize = size.height < 650 ? 32.0 : 40.0;
    final meta = _televisionMeta;
    return Stack(
      fit: StackFit.expand,
      children: [
        CoverImage(
          drama: drama,
          repository: AppScope.of(context).repository,
          placeholder: const ColoredBox(color: V3.bgSecondary),
          // 竖版封面裁进全幅横图时焦点上移，保住人脸不被切。
          alignment: const Alignment(0, -0.45),
          decodeWidth: decodeWidth,
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x4017120F),
                Color(0x0017120F),
                Color(0x9917120F),
                V3.bgPrimary,
              ],
              stops: [0, 0.35, 0.72, 1],
            ),
          ),
        ),
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onDetail,
              // 背景只响应鼠标点击，不进遥控焦点序。
              canRequestFocus: false,
              excludeFromSemantics: true,
              splashColor: Colors.transparent,
              highlightColor: Colors.white.withValues(alpha: 0.03),
            ),
          ),
        ),
        Positioned(
          left: inset,
          right: inset,
          bottom: size.height < 650 ? 22 : 32,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (meta.isNotEmpty)
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                    color: Colors.white.withValues(alpha: 0.85),
                    shadows: const [
                      Shadow(color: Color(0x80000000), blurRadius: 12),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                _balancedHeroTitle(drama.title, threshold: 18),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: drama.title.length > 18 ? titleSize - 8 : titleSize,
                  height: 1.12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                  color: Colors.white,
                  shadows: const [
                    Shadow(color: Color(0x99000000), blurRadius: 18),
                  ],
                ),
              ),
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Text(
                    drama.description,
                    maxLines: size.height < 650 ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.35,
                      color: Colors.white.withValues(alpha: 0.88),
                      shadows: const [
                        Shadow(color: Color(0x80000000), blurRadius: 12),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _GradientPill(
                    icon: Icons.play_arrow_rounded,
                    label: tr('立即播放'),
                    onTap: onPlay,
                    height: V3.buttonHeight,
                    fontSize: V3.fontButton,
                    iconSize: 20,
                    autofocus: autofocusPlay,
                    focusNode: playFocusNode,
                    onFocusChanged: onFocusChanged,
                    focusRadius: V3.radiusButton,
                    revealOnly: true,
                  ),
                  const SizedBox(width: 14),
                  _GlassPill(
                    icon: favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    label: favorite ? tr('已收藏') : tr('加入收藏'),
                    onTap: onToggleFavorite,
                    focusNode: favoriteFocusNode,
                    onFocusChanged: onFocusChanged,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String get _televisionMeta {
    final year = drama.onlineDate.length >= 4
        ? drama.onlineDate.substring(0, 4)
        : '';
    final parts = <String>[
      if (drama.category.isNotEmpty) drama.category,
      ...drama.displayTags.where((tag) => tag != drama.category).take(3),
      if (tmdbScore case final score?) 'TMDB $score',
      if (drama.score.isNotEmpty) '★ ${drama.score}',
      if (year.isNotEmpty && int.tryParse(year) != null) year,
      if (drama.heat.isNotEmpty)
        drama.heat
      else if (drama.views.isNotEmpty)
        drama.views,
      if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
      if (drama.releaseStatus == 'finished' ||
          drama.releaseStatus == 'completed' ||
          drama.releaseStatus == 'ongoing')
        drama.releaseLabel,
    ];
    return parts.take(7).join('  ·  ');
  }

  /// 手机/平板/窗口整幅 Hero（参考图）：居中大标题 → 题材·集数粗体 →
  /// 简介两行 → 白色指示器（在 _HeroCard）；无播放/收藏按钮行，
  /// 点按封面进详情（收藏在详情页）。
  Widget _cardPage(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      CoverImage(
        drama: drama,
        repository: AppScope.of(context).repository,
        placeholder: const ColoredBox(color: V3.bgSecondary),
        // 竖版封面裁进整幅图时焦点上移，保住人脸不被切。
        alignment: const Alignment(0, -0.45),
        decodeWidth: 900,
      ),
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x5917120F),
              Color(0x0017120F),
              Color(0xA617120F),
              V3.bgPrimary,
            ],
            stops: [0, 0.34, 0.7, 1],
          ),
        ),
      ),
      Positioned.fill(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onDetail,
            splashColor: Colors.transparent,
            highlightColor: Colors.white.withValues(alpha: 0.03),
          ),
        ),
      ),
      Positioned(
        left: 28,
        right: 28,
        bottom: 42,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              // 平衡断行根治孤字：14 字标题两行各约 7 字，
              // 再配合降一档字号（24/21/19），不再单字收尾。
              _balancedHeroTitle(drama.title),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: drama.title.length > 22
                    ? 19
                    : drama.title.length > 16
                    ? 21
                    : drama.title.length > 11
                    ? 24
                    : 29,
                height: 1.18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: Colors.white,
                shadows: const [
                  Shadow(color: Color(0x99000000), blurRadius: 18),
                ],
              ),
            ),
            if (_meta.isNotEmpty) ...[
              const SizedBox(height: 7),
              Text(
                _meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                  color: Colors.white,
                  shadows: [Shadow(color: Color(0x80000000), blurRadius: 12)],
                ),
              ),
            ],
            if (drama.description.isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  drama.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.45,
                    color: Colors.white.withValues(alpha: 0.92),
                    shadows: const [
                      Shadow(color: Color(0x80000000), blurRadius: 12),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ],
  );

  /// 题材 · 集数（参考图「年代 · 130 集」）；评分命中时附在题材后。
  String get _meta => [
    if (drama.category.isNotEmpty)
      drama.category
    else if (drama.displayTags.isNotEmpty)
      drama.displayTags.first,
    if (tmdbScore case final score?)
      'TMDB $score'
    else if (drama.score.isNotEmpty)
      '★ ${drama.score}',
    if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
  ].join('  ·  ');
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({
    required this.title,
    required this.inset,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.onTitleTap,
    this.television = false,
    this.titleFocusNode,
    this.actionFocusNode,
  });
  final String title;
  final double inset;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final FocusNode? titleFocusNode;
  final FocusNode? actionFocusNode;

  /// 分类板块：标题带 > 箭头，点标题进发现页对应分类。
  final VoidCallback? onTitleTap;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final titleText = Text(
      title,
      style: TextStyle(
        fontSize: television ? V3.fontRailTitleTv : V3.fontRailTitle,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: V3.textPrimary,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(right: inset),
      child: Row(
        children: [
          if (onTitleTap != null)
            V3Pressable(
              focusNode: titleFocusNode,
              onTap: onTitleTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    titleText,
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: television ? 26 : 20,
                      color: V3.textTertiary,
                    ),
                  ],
                ),
              ),
            )
          else
            titleText,
          const Spacer(),
          if (onAction != null && actionLabel != null)
            V3Pressable(
              focusNode: actionFocusNode,
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      actionLabel!,
                      style: television
                          ? const TextStyle(
                              fontSize: 14,
                              color: V3.textTertiary,
                            )
                          : V3.caption(context),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      actionIcon ?? Icons.chevron_right_rounded,
                      size: television ? 19 : 16,
                      color: V3.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 热门剧空态：标题照常（可点进分类），下方一行说明+重试，
/// 加载中转小圈。板块不消失，用户知道是没内容/加载失败。
class _EmptyRail extends StatelessWidget {
  const _EmptyRail({
    required this.title,
    required this.inset,
    required this.loading,
    required this.error,
    required this.onRetry,
    this.onTitleTap,
    this.television = false,
    this.titleFocusNode,
    this.retryFocusNode,
  });
  final String title;
  final double inset;
  final FocusNode? titleFocusNode;
  final FocusNode? retryFocusNode;
  final bool loading;
  final String error;
  final VoidCallback onRetry;
  final VoidCallback? onTitleTap;
  final bool television;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _RailHeader(
        title: title,
        inset: inset,
        onTitleTap: onTitleTap,
        television: television,
        titleFocusNode: titleFocusNode,
      ),
      Padding(
        padding: EdgeInsets.only(right: inset, top: 10),
        child: Row(
          children: [
            if (loading) ...[
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                loading
                    ? tr('正在加载热门剧…')
                    : error.isNotEmpty
                    ? tr('热门剧加载失败，点重试再试一次')
                    : tr('这个站源暂时没有热门剧，换个站源或稍后再试'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: television ? 16 : 14,
                  color: V3.textTertiary,
                ),
              ),
            ),
            if (!loading)
              V3Pressable(
                focusNode: retryFocusNode,
                onTap: onRetry,
                focusRadius: 999,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: V3.circleButton,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: V3.glassCardBorder),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    child: Text(
                      tr('重试'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ],
  );
}

/// 海报横滑带；卡片点击进详情。
/// 电视端 [landscape] 时改 16:9 横版卡，其余形态保持竖版海报卡。
class _Rail extends StatefulWidget {
  const _Rail({
    required this.title,
    required this.scope,
    required this.items,
    required this.width,
    required this.inset,
    required this.onOpen,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.onTitleTap,
    this.scoreOf,
    this.landscape = false,
    this.onCardFocus,
    this.titleFocusNode,
    this.actionFocusNode,
    this.remoteFocus = false,
  });
  final String title;

  /// 焦点记忆 scope（与标题分离，见文件头说明）。
  final String scope;
  final List<Drama> items;
  final double width;
  final double inset;
  final void Function(Drama drama) onOpen;
  final void Function(Drama drama)? onCardFocus;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final VoidCallback? onTitleTap;

  /// TMDB 评分徽章来源（按片名匹配趋势，命中才显示）。
  final String? Function(Drama drama)? scoreOf;
  final bool landscape;
  final FocusNode? titleFocusNode;
  final FocusNode? actionFocusNode;

  /// TV/平板遥控：卡片挂焦点记忆节点，方向键按分区走；
  /// 手机/PC 不挂，触摸鼠标行为不变。
  final bool remoteFocus;

  @override
  State<_Rail> createState() => _RailState();
}

class _RailState extends State<_Rail> {
  late final _scroll = ScrollController(
    initialScrollOffset: TvFocusMemory.offsetOf(widget.scope),
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(
      () => TvFocusMemory.recordOffset(widget.scope, _scroll.offset),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final items = widget.items;
    final width = widget.width;
    final inset = widget.inset;
    final landscape = widget.landscape;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: title,
          inset: inset,
          actionLabel: widget.actionLabel,
          actionIcon: widget.actionIcon,
          onAction: widget.onAction,
          onTitleTap: widget.onTitleTap,
          television: landscape,
          titleFocusNode: widget.titleFocusNode,
          actionFocusNode: widget.actionFocusNode,
        ),
        const SizedBox(height: V3.railGap),
        SizedBox(
          height: landscape ? width * 9 / 16 : width * 1.5 + 66,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            // 电视焦点放大与光晕不被横滑视口裁掉。
            clipBehavior: landscape ? Clip.none : Clip.hardEdge,
            padding: EdgeInsets.only(right: inset),
            itemCount: items.length,
            separatorBuilder: (_, _) =>
                SizedBox(width: landscape ? V3.cardGapTv : V3.cardGap),
            itemBuilder: (context, i) => landscape
                ? _LandscapeCard(
                    drama: items[i],
                    width: width,
                    tmdbScore: widget.scoreOf?.call(items[i]),
                    onTap: () => widget.onOpen(items[i]),
                    focusNode: TvFocusMemory.nodeFor(widget.scope, items[i].id),
                    onFocusChanged: (focused) {
                      if (focused) widget.onCardFocus?.call(items[i]);
                    },
                  )
                : _PosterCard(
                    drama: items[i],
                    width: width,
                    tmdbScore: widget.scoreOf?.call(items[i]),
                    onTap: () => widget.onOpen(items[i]),
                    focusNode: widget.remoteFocus
                        ? TvFocusMemory.nodeFor(widget.scope, items[i].id)
                        : null,
                    onFocusChanged: (focused) {
                      if (focused) widget.onCardFocus?.call(items[i]);
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

/// 继续观看横滑带（全端）：数据来自 store.history，点击按进度续播，
/// 卡片带进度条与「看到第N集」。电视横版卡，其余竖版海报卡。
class _ContinueRail extends StatefulWidget {
  const _ContinueRail({
    required this.entries,
    required this.width,
    required this.inset,
    required this.onOpen,
    this.onTitleTap,
    this.landscape = false,
    this.onCardFocus,
    this.note,
    this.titleFocusNode,
    this.remoteFocus = false,
  });
  final List<WatchEntry> entries;

  /// 自动换源标注（当前模块无记录时），与历史页同文案。
  final String? note;
  final VoidCallback? onTitleTap;
  final double width;
  final double inset;
  final void Function(WatchEntry entry) onOpen;
  final bool landscape;
  final void Function(Drama drama)? onCardFocus;
  final FocusNode? titleFocusNode;
  final bool remoteFocus;

  @override
  State<_ContinueRail> createState() => _ContinueRailState();
}

class _ContinueRailState extends State<_ContinueRail> {
  late final _scroll = ScrollController(
    initialScrollOffset: TvFocusMemory.offsetOf('home:continue'),
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(
      () => TvFocusMemory.recordOffset('home:continue', _scroll.offset),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    final width = widget.width;
    final inset = widget.inset;
    final landscape = widget.landscape;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _RailHeader(
          title: tr('继续观看'),
          inset: inset,
          onTitleTap: widget.onTitleTap,
          television: landscape,
          titleFocusNode: widget.titleFocusNode,
        ),
        if (widget.note case final note?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              spacing: 5,
              children: [
                const Icon(
                  Icons.swap_horiz_rounded,
                  size: 15,
                  color: V3.textTertiary,
                ),
                Flexible(
                  child: Text(
                    note,
                    style: const TextStyle(
                      fontSize: 13,
                      color: V3.textTertiary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: V3.railGap),
        SizedBox(
          height: landscape ? width * 9 / 16 : width * 1.5 + 66,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            clipBehavior: landscape ? Clip.none : Clip.hardEdge,
            padding: EdgeInsets.only(right: inset),
            itemCount: entries.length,
            separatorBuilder: (_, _) =>
                SizedBox(width: landscape ? V3.cardGapTv : V3.cardGap),
            itemBuilder: (context, i) {
              final entry = entries[i];
              final total = entry.drama.displayEpisodes;
              final progress = total > 0
                  ? entry.episode / total
                  : entry.duration > 0
                  ? entry.position / entry.duration
                  : 0.0;
              final subtitle =
                  total > 0 && entry.episode >= total && entry.finished
                  ? tr('已看完')
                  : total > 0
                  ? tr('看到第 {0} 集 · {1}', [
                      entry.episode,
                      entry.drama.episodeLabel,
                    ])
                  : tr('看到第 {0} 集', [entry.episode]);
              return landscape
                  ? _LandscapeCard(
                      drama: entry.drama,
                      width: width,
                      subtitle: subtitle,
                      progress: progress.clamp(0.0, 1.0),
                      onTap: () => widget.onOpen(entry),
                      focusNode: TvFocusMemory.nodeFor(
                        'home:continue',
                        entry.drama.id,
                      ),
                      onFocusChanged: (focused) {
                        if (focused) widget.onCardFocus?.call(entry.drama);
                      },
                    )
                  : _PosterCard(
                      drama: entry.drama,
                      width: width,
                      subtitle: subtitle,
                      progress: progress.clamp(0.0, 1.0),
                      onTap: () => widget.onOpen(entry),
                      focusNode: widget.remoteFocus
                          ? TvFocusMemory.nodeFor(
                              'home:continue',
                              entry.drama.id,
                            )
                          : null,
                      onFocusChanged: (focused) {
                        if (focused) widget.onCardFocus?.call(entry.drama);
                      },
                    );
            },
          ),
        ),
      ],
    );
  }
}

/// 电视端 16:9 横版卡：封面铺满，标题与副信息压在底部渐变上；
/// 继续观看时另带播放角标与底部进度条。
class _LandscapeCard extends StatelessWidget {
  const _LandscapeCard({
    required this.drama,
    required this.width,
    required this.onTap,
    this.subtitle,
    this.progress,
    this.focusNode,
    this.onFocusChanged,
    this.tmdbScore,
  });
  final Drama drama;
  final double width;
  final VoidCallback onTap;
  final String? subtitle;
  final double? progress;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  /// TMDB 评分徽章（命中趋势才有，优先于站源评分显示）。
  final String? tmdbScore;

  String get _sub {
    if (subtitle case final subtitle?) return subtitle;
    if (drama.description.isNotEmpty) return drama.description;
    return [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) => V3Pressable(
    onTap: onTap,
    focusRadius: V3.radiusPoster,
    focusNode: focusNode,
    onFocusChanged: onFocusChanged,
    child: SizedBox(
      width: width,
      height: width * 9 / 16,
      child: SquircleClip(
        radius: V3.radiusPoster,
        child: Stack(
          fit: StackFit.expand,
          children: [
            DramaCover(
              drama: drama,
              radius: V3.radiusPoster,
              details: false,
              exploreBlur: true,
              decodeWidth: 640,
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color(0xD917120F)],
                  stops: [0.38, 1],
                ),
              ),
            ),
            if (progress != null)
              Positioned(
                right: 10,
                top: 10,
                child: V3Glass(
                  radius: 999,
                  color: V3.circleButton,
                  blur: 0,
                  child: const Padding(
                    padding: EdgeInsets.all(7),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      size: 18,
                      color: Colors.white,
                    ),
                  ),
                ),
              )
            else if (tmdbScore != null || drama.score.isNotEmpty)
              Positioned(
                right: 10,
                top: 10,
                child: V3Glass(
                  radius: 999,
                  color: V3.circleButton,
                  blur: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (tmdbScore == null) ...[
                          const Icon(
                            Icons.star_rounded,
                            size: 13,
                            color: V3.rating,
                          ),
                          const SizedBox(width: 3),
                        ],
                        Text(
                          tmdbScore != null ? 'TMDB $tmdbScore' : drama.score,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 14,
              right: 14,
              bottom: progress != null ? 14 : 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    drama.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      shadows: [
                        Shadow(color: Color(0x80000000), blurRadius: 10),
                      ],
                    ),
                  ),
                  if (_sub.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      _sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (progress case final progress?)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  color: Colors.white,
                  backgroundColor: Colors.white.withValues(alpha: 0.24),
                  stopIndicatorColor: Colors.transparent,
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.drama,
    required this.width,
    required this.onTap,
    this.subtitle,
    this.progress,
    this.tmdbScore,
    this.focusNode,
    this.onFocusChanged,
  });
  final Drama drama;
  final double width;
  final VoidCallback onTap;
  final String? subtitle;
  final double? progress;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  /// TMDB 评分徽章（命中趋势才有，优先于站源评分显示）。
  final String? tmdbScore;

  String get _sub {
    if (subtitle case final subtitle?) return subtitle;
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
    ].join(' · ');
    return meta.isNotEmpty ? meta : drama.description;
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    // 整卡可点（含标题/副标题），此前只有封面能点，点字没反应。
    child: V3Pressable(
      onTap: onTap,
      focusNode: focusNode,
      onFocusChanged: onFocusChanged,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: width,
            height: width * 1.5,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  width: width,
                  height: width * 1.5,
                  child: DramaCover(
                    drama: drama,
                    radius: V3.radiusPoster,
                    details: false,
                    exploreBlur: true,
                  ),
                ),
                if (progress != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 3.5,
                      color: Colors.white,
                      backgroundColor: Colors.white.withValues(alpha: 0.24),
                      stopIndicatorColor: Colors.transparent,
                    ),
                  ),
                if (tmdbScore != null || drama.score.isNotEmpty)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: V3Glass(
                      radius: 999,
                      color: V3.circleButton,
                      blur: 0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (tmdbScore == null) ...[
                              const Icon(
                                Icons.star_rounded,
                                size: 12,
                                color: V3.rating,
                              ),
                              const SizedBox(width: 3),
                            ],
                            Text(
                              tmdbScore != null
                                  ? 'TMDB $tmdbScore'
                                  : drama.score,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: V3.coverCaptionGap),
          Padding(
            padding: EdgeInsets.zero,
            child: Text(
              drama.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: V3.fontCardTitle,
                fontWeight: FontWeight.w600,
                height: V3.cardTitleLineHeight,
                color: V3.textPrimary,
              ),
            ),
          ),
          if (_sub.isNotEmpty) ...[
            const SizedBox(height: V3.cardTitleSubGap),
            Padding(
              padding: EdgeInsets.zero,
              child: Text(
                _sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: V3.fontCardSub,
                  height: V3.cardSubLineHeight,
                  color: V3.textTertiary,
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _GradientPill extends StatelessWidget {
  const _GradientPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.height = V3.buttonHeight,
    this.fontSize = V3.fontButton,
    this.iconSize = 20,
    this.autofocus = false,
    this.onFocusChanged,
    this.focusRadius = 18,
    this.revealOnly = false,
    this.focusNode,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double height;
  final double fontSize;
  final double iconSize;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChanged;
  final double focusRadius;
  final bool revealOnly;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => V3Pressable(
    focusNode: focusNode,
    onTap: onTap,
    focusRadius: focusRadius,
    autofocus: autofocus,
    onFocusChanged: onFocusChanged,
    revealOnly: revealOnly,
    child: DecoratedBox(
      decoration: const ShapeDecoration(
        color: V3.pillWhite,
        shape: SquircleBorder(radius: V3.radiusButton),
      ),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: V3.buttonPaddingH),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: iconSize, color: V3.onPillWhite),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                  color: V3.onPillWhite,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 电视 Hero 次按钮：玻璃胶囊（加入收藏）。
class _GlassPill extends StatelessWidget {
  const _GlassPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.onFocusChanged,
    this.focusNode,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onFocusChanged;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => V3Pressable(
    onTap: onTap,
    focusNode: focusNode,
    focusRadius: V3.radiusButton,
    onFocusChanged: onFocusChanged,
    revealOnly: true,
    child: V3Glass(
      radius: V3.radiusButton,
      color: V3.circleButton,
      borderColor: V3.glassCardBorder,
      blur: 0,
      child: SizedBox(
        height: V3.buttonHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: V3.buttonPaddingH),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: Colors.white),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  fontSize: V3.fontButton,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
