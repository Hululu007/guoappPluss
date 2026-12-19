import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../reserve/taste_profile.dart';
import '../../source_catalog.dart';
import '../../swipe_feed.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/mini_player.dart';
import '../player/player_tap_gesture.dart';
import '../player/playback_handle.dart';
import '../player/player_video.dart';
import '../shell/app_shell.dart';
import '../v3/v3_chips.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/tab_swipe.dart';

/// 刷一刷分类：推荐 / 真人 / AI剧 / 漫剧，各自独立池（条目、位置、分页互不串）。
/// 口径见 swipe_feed.dart：AI 生成不塞漫剧/真人，漫剧只动画、真人只真人拍摄。
extension on SwipePoolKind {
  String get label => switch (this) {
    SwipePoolKind.recommend => '推荐',
    SwipePoolKind.live => '真人',
    SwipePoolKind.ai => 'AI剧',
    SwipePoolKind.comic => '漫剧',
  };
}

bool _categoryMatches(SwipePoolKind tab, String rawCategory) =>
    swipeCategoryMatches(tab, rawCategory);

int _categoryRank(SwipePoolKind tab, String rawCategory) =>
    swipeCategoryRank(tab, rawCategory);

/// 站源真实分类的一条分页游标；一个分类池最多并行拉 3 个命中分类。
class _CategoryFeed {
  _CategoryFeed(this.category);
  final CatalogCategory category;
  int page = 0;
  bool hasMore = true;
}

/// 一个分类的独立池：条目、刷到第几条、分页游标、失败计数都各自保存，
/// 切走再切回不重拉、不丢位置。
class _SwipePool {
  _SwipePool(this.tab, [List<Drama> seed = const []])
    : items = [...seed],
      page = tab == SwipePoolKind.recommend ? 1 : 0;
  final SwipePoolKind tab;
  final List<Drama> items;
  int index = 0;

  /// 已发起首拉（推荐池有 seed 时直接算已开始）。
  bool started = false;

  /// 首拉进行中（空态转圈）。
  bool loading = false;
  bool refilling = false;
  int failStreak = 0;

  /// 推荐池目录页 / 兜底池目录页游标与续批状态。
  int page;
  bool hasMore = true;

  /// 真人/AI剧/漫剧池的数据模式：null=尚未解析站源分类；
  /// 非空=站源真实分类分页；空=站源无此分类，走 drama.category 过滤兜底。
  List<_CategoryFeed>? feeds;

  bool get exhausted {
    final feeds = this.feeds;
    if (feeds != null && feeds.isNotEmpty) {
      return feeds.every((feed) => !feed.hasMore);
    }
    return !hasMore;
  }
}

/// 刷一刷：抖音式上下滑随机看。顶栏推荐/真人/AI剧/漫剧四分类独立池，
/// 一条一条全屏预览播放（不写历史、不连播下一集），
/// 不合适上滑换下一条，合适点「看全集」进详情播全集。
class SwipeFeedPage extends StatefulWidget {
  const SwipeFeedPage({super.key, required this.store, this.seed = const []});
  final LocalStore store;

  /// 首页已加载的推荐/Hero 条目，打开即刷，不用等网络。只进推荐池。
  final List<Drama> seed;

  @override
  State<SwipeFeedPage> createState() => _SwipeFeedPageState();
}

class _SwipeFeedPageState extends State<SwipeFeedPage>
    with WidgetsBindingObserver {
  final _random = Random();

  /// 推荐池口味画像：只读历史/追剧题材加权随机，刷一刷不写历史。
  late final TasteProfile _taste = TasteProfile.build(
    favorites: widget.store.favoritesAll,
    history: widget.store.historyAll,
  );

  double _tasteScore(Drama drama) =>
      _taste.isHardAvoid(drama) ? -3 : _taste.score(drama);

  final _details = <String, Future<DramaDetail>>{};
  late final Map<SwipePoolKind, _SwipePool> _pools = {
    SwipePoolKind.recommend: _SwipePool(
      SwipePoolKind.recommend,
      weightedDramas(widget.seed, _random, _tasteScore),
    )..started = widget.seed.isNotEmpty,
    SwipePoolKind.live: _SwipePool(SwipePoolKind.live),
    SwipePoolKind.ai: _SwipePool(SwipePoolKind.ai),
    SwipePoolKind.comic: _SwipePool(SwipePoolKind.comic),
  };
  SwipePoolKind _tab = SwipePoolKind.recommend;
  PageController _pager = PageController();
  final _feedFocus = FocusNode();
  // 六键可达动作区：看全集/追剧（旧版只有触摸，TV 够不着）。
  final _fullFocus = FocusNode();
  final _favoriteFocus = FocusNode();
  final _tabFocus = {for (final tab in SwipePoolKind.values) tab: FocusNode()};
  Future<List<CatalogCategory>>? _categoriesFuture;
  bool _categoriesFailed = false;
  PlaybackHandle? _handle;
  SwipePoolKind? _handleTab;
  int _handleIndex = -1;
  bool _started = false;
  bool _loadingDetail = false;
  String? _error;
  Timer? _skipTimer;
  Object? _skipFor;
  bool _covered = false;

  /// 刷一刷菜单（顶栏/信息/右侧栏/进度）显隐：与各播放面
  /// 同口径，单击只显/隐菜单不暂停，暂停走中心按钮/遥控
  /// OK；菜单呼出后几秒自动藏，暂停/加载/报错时常显。
  bool _chrome = true;
  Timer? _chromeTimer;

  AppRepository get _repository => AppScope.of(context).repository;
  _SwipePool get _pool => _pools[_tab]!;
  Drama? get _current {
    final pool = _pool;
    return pool.index >= 0 && pool.index < pool.items.length
        ? pool.items[pool.index]
        : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_storeChanged);
    _scheduleChromeHide();
  }

  /// 当前条会话（句柄与当前池/位置对上才算）。
  PlaybackSession? get _currentSession =>
      _handleTab == _tab && _handleIndex == _pool.index
      ? _handle?.session
      : null;

  /// 菜单常显状态：暂停/加载/报错/卡住/还没会话时单击不藏，
  /// 继续播放入口与救急按钮不能消失。
  bool get _chromePinned {
    final session = _currentSession;
    return _loadingDetail ||
        _error != null ||
        session == null ||
        session.paused ||
        session.stalled ||
        !session.ready;
  }

  bool get _chromeShown => _chrome || _chromePinned;

  void _scheduleChromeHide() {
    _chromeTimer?.cancel();
    _chromeTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      // 常显状态或遥控焦点停在分类胶囊上时不藏（焦点不能
      // 落在看不见的控件上），稍后再查。
      if (_chromePinned ||
          _tabFocus.values.any((node) => node.hasPrimaryFocus)) {
        _scheduleChromeHide();
        return;
      }
      setState(() => _chrome = false);
    });
  }

  void _revealChrome() {
    if (!mounted) return;
    if (!_chrome) setState(() => _chrome = true);
    _scheduleChromeHide();
  }

  /// 单击只显/隐菜单、画面不暂停（所有播放面同口径）。
  void _tapChrome() {
    if (_chromeShown && !_chromePinned) {
      _chromeTimer?.cancel();
      setState(() => _chrome = false);
    } else {
      _revealChrome();
    }
  }

  /// 中心按钮/遥控 OK 暂停/继续：暂停呼出菜单常显，
  /// 继续后菜单按计时自动藏。
  void _togglePause() {
    final session = _currentSession;
    if (session == null) return;
    session.togglePlayback();
    if (session.paused) {
      _revealChrome();
    } else {
      _scheduleChromeHide();
    }
  }

  /// 菜单层包装：藏起时淡出且不接点按（点按落到画面显隐）。
  Widget _chromeLayer(Widget child) {
    final shown = _chromeShown;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: child,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // 底部小条停靠的会话先停掉，不能与刷一刷双出声。
    AppScope.of(context).backgroundPlayback?.stop();
    final pool = _pool;
    if (pool.items.isEmpty) {
      unawaited(_loadPool(pool));
    } else {
      unawaited(_start(pool.index));
      unawaited(_refill(pool));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_storeChanged);
    _skipTimer?.cancel();
    _chromeTimer?.cancel();
    _handle?.dispose();
    _pager.dispose();
    _feedFocus.dispose();
    _fullFocus.dispose();
    _favoriteFocus.dispose();
    for (final node in _tabFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _storeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _handle?.session.setForeground(playerVisible(state) && !_covered);
  }

  /// 切换分类：换池不串池，各池位置/分页保留；切回已有条目的池直接续播，
  /// 首次切到的分类池才发起首拉。
  void _switchTab(SwipePoolKind tab) {
    if (tab == _tab) {
      _feedFocus.requestFocus();
      return;
    }
    final capsuleFocused = _tabFocus.values.any((node) => node.hasPrimaryFocus);
    _skipTimer?.cancel();
    _skipFor = null;
    _handle?.dispose();
    _handle = null;
    _handleTab = null;
    _handleIndex = -1;
    final oldPager = _pager;
    setState(() {
      _tab = tab;
      _error = null;
      _loadingDetail = false;
      _chrome = true;
      // 新控制器直接落在该池记住的位置，不闪第一条。
      _pager = PageController(initialPage: _pool.index);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => oldPager.dispose());
    final pool = _pool;
    if (!pool.started) {
      unawaited(_loadPool(pool));
    } else if (pool.items.isNotEmpty) {
      unawaited(_start(pool.index));
      if (pool.items.length - pool.index <= 4) unawaited(_refill(pool));
    }
    _scheduleChromeHide();
    // 遥控停在胶囊上切换时焦点留在胶囊，可继续左右选分类；
    // 点按/左右键切换时焦点回喂流区，上下键继续刷。
    if (!capsuleFocused) _feedFocus.requestFocus();
  }

  /// 横向滑切预览：左滑进下一个分类、右滑回上一个；
  /// 到首/末分类只给边界反馈，不循环跳回另一头。
  TabSwipePreview _swipePreview(int delta) {
    final next = _tab.index + delta;
    if (next < 0 || next >= SwipePoolKind.values.length) {
      return TabSwipePreview(
        tr(delta > 0 ? '已是最后一个分类' : '已是第一个分类'),
        canSwitch: false,
      );
    }
    return TabSwipePreview(tr(SwipePoolKind.values[next].label));
  }

  void _swipeToTab(int delta) {
    final next = _tab.index + delta;
    if (next >= 0 && next < SwipePoolKind.values.length) {
      _switchTab(SwipePoolKind.values[next]);
    }
  }

  /// 某池首拉：推荐池拉推荐/目录；真人/AI剧/漫剧先解析站源真实分类，
  /// 拉到够刷（≥6 条）或确认拉不到为止，拉不到给空态+重试，
  /// 不拿推荐池冒充分类池。
  Future<void> _loadPool(_SwipePool pool) async {
    if (pool.loading) return;
    pool.started = true;
    pool.loading = true;
    if (mounted) setState(() {});
    try {
      if (pool.tab == SwipePoolKind.recommend) {
        await _refill(pool, initial: true);
      } else {
        await _resolveFeeds(pool);
        var attempts = 0;
        while (pool.items.length < 6 && !pool.exhausted && attempts < 4) {
          attempts++;
          final before = pool.items.length;
          await _refill(pool, initial: attempts == 1);
          // 真实分类一页没新增就别空转；兜底过滤一页没命中还要继续翻页找。
          if (pool.items.length == before &&
              (pool.feeds?.isNotEmpty ?? false)) {
            break;
          }
        }
      }
    } finally {
      pool.loading = false;
      if (mounted) setState(() {});
    }
    if (mounted &&
        _tab == pool.tab &&
        pool.items.isNotEmpty &&
        _handle == null) {
      unawaited(_start(pool.index));
    }
  }

  /// 空态重试：重置该池游标后重拉；分类解析曾失败的重新解析。
  void _retryPool(_SwipePool pool) {
    pool.hasMore = true;
    final feeds = pool.feeds;
    if (feeds != null && feeds.isNotEmpty) {
      for (final feed in feeds) {
        feed.page = 0;
        feed.hasMore = true;
      }
    } else if (_categoriesFailed) {
      pool.feeds = null;
    } else {
      pool.page = pool.tab == SwipePoolKind.recommend ? 1 : 0;
    }
    unawaited(_loadPool(pool));
  }

  /// 解析站源真实分类：名称命中该池口径的分类（最多 3 个）作为数据源；
  /// 一个都没有（或分类接口失败）则 feeds 为空，走过滤兜底。
  Future<void> _resolveFeeds(_SwipePool pool) async {
    if (pool.feeds != null) return;
    final source = widget.store.source;
    var categories = const <CatalogCategory>[];
    if (source.isNotEmpty) {
      try {
        categories = await (_categoriesFuture ??= _repository.categories(
          source,
        ));
        _categoriesFailed = false;
      } catch (_) {
        _categoriesFailed = true;
        _categoriesFuture = null;
      }
    }
    final seenNames = <String>{};
    final matched =
        categories
            .where(
              (category) =>
                  category.id.isNotEmpty &&
                  _categoryMatches(pool.tab, category.name) &&
                  seenNames.add(categoryName(category.name)),
            )
            .toList()
          ..sort(
            (a, b) => _categoryRank(
              pool.tab,
              a.name,
            ).compareTo(_categoryRank(pool.tab, b.name)),
          );
    pool.feeds = [
      for (final category in matched.take(3)) _CategoryFeed(category),
    ];
  }

  /// 池快刷完时续一批，按池的数据模式拉取；拉不到新内容就整池重洗继续刷。
  Future<void> _refill(_SwipePool pool, {bool initial = false}) async {
    if (pool.refilling) return;
    if (!initial && pool.exhausted) {
      _maybeReshuffle(pool);
      return;
    }
    pool.refilling = true;
    try {
      final source = widget.store.source;
      if (source.isEmpty) {
        pool.hasMore = false;
        return;
      }
      final feeds = pool.feeds;
      if (pool.tab == SwipePoolKind.recommend) {
        await _refillRecommend(pool, source, initial: initial);
      } else if (feeds != null && feeds.isNotEmpty) {
        await _refillCategory(pool, source, feeds);
      } else {
        await _refillFallback(pool, source);
      }
      _randomizeTail(pool);
      _maybeReshuffle(pool);
    } catch (_) {
      // 拉取失败标记耗尽，避免反复打站源；池尾靠重洗续刷，空池靠重试。
      pool.hasMore = false;
      _maybeReshuffle(pool);
    } finally {
      pool.refilling = false;
      if (mounted) setState(() {});
    }
  }

  /// 推荐池：有推荐的站源拉推荐下一批，否则翻目录下一页。
  Future<void> _refillRecommend(
    _SwipePool pool,
    String source, {
    required bool initial,
  }) async {
    final site = SourceSite.byId(source);
    final CatalogPage page;
    if (site.recommends) {
      page = await _repository.recommendations(
        source,
        SourceCatalog.recommendGenre,
        more: !initial,
      );
    } else {
      page = await _repository.catalog(source, page: initial ? 1 : ++pool.page);
    }
    pool.hasMore = page.hasMore;
    appendWeighted(pool.items, page.items, _random, _tasteScore);
  }

  /// 四池都随机刷：未刷尾部整段重洗混批，不按排行榜/目录
  /// 顺序往下；推荐池按历史题材加权随机，其余池纯随机。
  /// 当前条与下一条（已预取）不动；还没开播的池整池重洗。
  void _randomizeTail(_SwipePool pool) {
    final keepThrough = pool.index == 0 && _handleTab != pool.tab
        ? -1
        : pool.index + 1;
    if (pool.tab == SwipePoolKind.recommend) {
      reorderPoolTailWeighted(pool.items, keepThrough, _random, _tasteScore);
    } else {
      shufflePoolTail(pool.items, keepThrough, _random);
    }
  }

  /// 真人/AI剧/漫剧池（站源真实分类）：命中的分类各翻一页并行拉取；
  /// 条目分类明确指向别类时丢弃（如漫剧分类里混入的AI剧），
  /// 题材名不带类型信号时信任站源分类本身。
  Future<void> _refillCategory(
    _SwipePool pool,
    String source,
    List<_CategoryFeed> feeds,
  ) async {
    await Future.wait([
      for (final feed in feeds.where((feed) => feed.hasMore))
        () async {
          try {
            final page = await _repository.catalog(
              source,
              category: feed.category.id,
              page: feed.page + 1,
            );
            feed.page++;
            feed.hasMore = page.hasMore;
            appendShuffled(
              pool.items,
              page.items.where(
                (drama) => swipeItemBelongs(pool.tab, drama.category),
              ),
              _random,
            );
          } catch (_) {
            feed.hasMore = false;
          }
        }(),
    ]);
  }

  /// 真人/AI剧/漫剧池兜底（站源无此分类）：先收割推荐池里分类对得上的，
  /// 再拉推荐/目录下一批按 drama.category 关键词过滤；
  /// 只收分类命中的条目，绝不整池冒充。
  Future<void> _refillFallback(_SwipePool pool, String source) async {
    appendShuffled(
      pool.items,
      _pools[SwipePoolKind.recommend]!.items.where(
        (drama) => _categoryMatches(pool.tab, drama.category),
      ),
      _random,
    );
    final site = SourceSite.byId(source);
    final CatalogPage page;
    if (site.recommends) {
      page = await _repository.recommendations(
        source,
        SourceCatalog.recommendGenre,
        more: true,
      );
    } else {
      page = await _repository.catalog(source, page: ++pool.page);
    }
    pool.hasMore = page.hasMore;
    appendShuffled(
      pool.items,
      page.items.where((drama) => _categoryMatches(pool.tab, drama.category)),
      _random,
    );
  }

  /// 已刷到池尾且拉不到新内容时整池重洗接上，刷一刷不断流。
  void _maybeReshuffle(_SwipePool pool) {
    if (pool.exhausted &&
        pool.items.isNotEmpty &&
        pool.index >= pool.items.length - 1) {
      reshufflePool(pool.items, _random);
    }
  }

  Future<DramaDetail> _detailOf(Drama drama) {
    final key = '${drama.source}:${drama.id}';
    final cached = _details.remove(key);
    if (cached != null) return _details[key] = cached;
    final future = _repository.detail(drama);
    _details[key] = future;
    // 详情缓存 LRU 封顶 20：长刷不累积每条分集表占内存。
    while (_details.length > 20) {
      _details.remove(_details.keys.first);
    }
    return future;
  }

  Future<void> _start(int index) async {
    final tab = _tab;
    final pool = _pool;
    _skipTimer?.cancel();
    _skipFor = null;
    final old = _handle;
    _handle = null;
    _handleTab = null;
    _handleIndex = -1;
    old?.dispose();
    if (index < 0 || index >= pool.items.length) return;
    final drama = pool.items[index];
    setState(() {
      _loadingDetail = true;
      _error = null;
    });
    bool stale() => !mounted || tab != _tab || index != pool.index;
    final DramaDetail detail;
    try {
      detail = await _detailOf(drama);
    } catch (error) {
      _details.remove('${drama.source}:${drama.id}');
      if (stale()) return;
      setState(() {
        _loadingDetail = false;
        _error = '$error';
      });
      _scheduleSkip(pool);
      return;
    }
    if (stale()) return;
    if (detail.episodes.isEmpty) {
      setState(() {
        _loadingDetail = false;
        _error = tr('这部剧暂时没有可播放的集数');
      });
      _scheduleSkip(pool);
      return;
    }
    // 有观看进度从进度处预览（不写历史，不覆盖原进度），
    // 看完过/没看过从第一集开始。
    final watch = widget.store.watched(drama.id);
    var startIndex = 0;
    var position = 0.0;
    if (watch != null && !watch.finished) {
      final found = detail.episodes.indexWhere(
        (episode) => episode.number == watch.episode,
      );
      if (found >= 0) {
        startIndex = found;
        position = watch.position;
      }
    }
    final handle = PlaybackHandle(
      repository: _repository,
      store: widget.store,
      detail: detail,
      index: startIndex,
      position: position,
      preopen: false,
      preview: true,
    );
    handle.session.onPreviewEnded = () {
      if (mounted && tab == _tab && index == pool.index && !_covered) {
        unawaited(_advance());
      }
    };
    handle.session.addListener(() => _sessionChanged(pool, handle));
    setState(() {
      _handle = handle;
      _handleTab = tab;
      _handleIndex = index;
      _loadingDetail = false;
    });
    // 预取本池下一条详情，滑过去不用等解析。
    if (index + 1 < pool.items.length) {
      final next = pool.items[index + 1];
      unawaited(
        _detailOf(next).catchError((Object _) {
          _details.remove('${next.source}:${next.id}');
          return detail;
        }),
      );
    }
  }

  void _sessionChanged(_SwipePool pool, PlaybackHandle handle) {
    if (!mounted || !identical(_handle, handle)) return;
    final session = handle.session;
    if (session.error != null) {
      _scheduleSkip(pool);
    } else if (session.ready) {
      pool.failStreak = 0;
    }
    setState(() {});
  }

  /// 播不了的条目自动跳过，别让用户卡在黑屏上手动刷；
  /// 连失败太多就停下报错，避免整池快速空转。
  void _scheduleSkip(_SwipePool pool) {
    final token = _handle ?? _current;
    if (token == null || identical(_skipFor, token)) return;
    _skipFor = token;
    if (++pool.failStreak > 5) return;
    final tab = _tab;
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_covered && tab == _tab) unawaited(_advance());
    });
  }

  Future<void> _advance() async {
    final tab = _tab;
    final pool = _pool;
    if (pool.index + 1 >= pool.items.length) {
      await _refill(pool);
      if (mounted && tab == _tab && pool.index + 1 >= pool.items.length) {
        // 拉不到新内容：整池重洗接上，刷一刷不断流。
        reshufflePool(pool.items, _random);
        setState(() {});
      }
    }
    if (!mounted || tab != _tab || pool.index + 1 >= pool.items.length) {
      return;
    }
    await _pager.animateToPage(
      pool.index + 1,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _onPageChanged(SwipePoolKind tab, int index) {
    if (tab != _tab) return;
    final pool = _pool;
    // 换一条先呼出菜单看清标题/入口，再按计时自动藏。
    setState(() {
      pool.index = index;
      _chrome = true;
    });
    _scheduleChromeHide();
    unawaited(_start(index));
    if (pool.items.length - index <= 4) unawaited(_refill(pool));
  }

  Future<void> _openFull() async {
    final drama = _current;
    // 「看全集」连点不能叠开两个详情页。
    if (drama == null || _covered) return;
    final session = _handle?.session;
    final wasPlaying = session != null && !session.paused;
    _covered = true;
    session?.setPlaying(false);
    try {
      await openPage<void>(
        context,
        (_) => DetailPage(
          store: widget.store,
          drama: drama,
          autoplay: true,
          initialEpisode: session?.episode.number,
        ),
      );
    } finally {
      _covered = false;
    }
    if (!mounted) return;
    // 详情里播了别的并停靠时不续播预览，避免双出声。
    final dockedActive =
        AppScope.of(context).backgroundPlayback?.active ?? false;
    if (wasPlaying && !dockedActive && identical(_handle?.session, session)) {
      session.setPlaying(true);
    }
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

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 遥控操作先呼出菜单（与 TV 播放页方向键呼出同口径），
    // 焦点与入口不能在藏起的菜单里盲操。
    _revealChrome();
    // 焦点在动作区（看全集/追剧）：左右互移、左边缘回喂流、
    // 上键去分类胶囊、下键下一条、确认激活该钮（放行按钮）。
    if (_fullFocus.hasPrimaryFocus || _favoriteFocus.hasPrimaryFocus) {
      switch (key) {
        case LogicalKeyboardKey.arrowRight:
          if (_fullFocus.hasPrimaryFocus) _favoriteFocus.requestFocus();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowLeft:
          if (_favoriteFocus.hasPrimaryFocus) {
            _fullFocus.requestFocus();
          } else {
            _feedFocus.requestFocus();
          }
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowUp:
          _tabFocus[_tab]!.requestFocus();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowDown:
          _feedFocus.requestFocus();
          unawaited(_advance());
          return KeyEventResult.handled;
        default:
          return KeyEventResult.ignored;
      }
    }
    // 焦点停在分类胶囊上：左右选分类、确认切换、下键回喂流区。
    final focusedTab = SwipePoolKind.values
        .where((tab) => _tabFocus[tab]!.hasPrimaryFocus)
        .firstOrNull;
    if (focusedTab != null) {
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
        case LogicalKeyboardKey.arrowRight:
          final next =
              focusedTab.index + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
          if (next >= 0 && next < SwipePoolKind.values.length) {
            _tabFocus[SwipePoolKind.values[next]]!.requestFocus();
          }
          return KeyEventResult.handled;
        case LogicalKeyboardKey.arrowDown:
          _feedFocus.requestFocus();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.numpadEnter:
        case LogicalKeyboardKey.select:
        case LogicalKeyboardKey.gameButtonA:
        case LogicalKeyboardKey.space:
          _switchTab(focusedTab);
          return KeyEventResult.handled;
        default:
          return KeyEventResult.handled;
      }
    }
    switch (key) {
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.pageDown:
        unawaited(_advance());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.pageUp:
        if (_pool.index > 0) {
          unawaited(
            _pager.animateToPage(
              _pool.index - 1,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
            ),
          );
        } else {
          // 已在第一条：上键把焦点送到当前分类胶囊，遥控可达分类切换。
          _tabFocus[_tab]!.requestFocus();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        // 六键闭环：右键进动作区（看全集→追剧），分类切换
        // 走上键到胶囊后左右+确认，不再左右直切分类。
        if (_current != null) _fullFocus.requestFocus();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        final next = _tab.index - 1;
        if (next >= 0) _switchTab(SwipePoolKind.values[next]);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
        final pool = _pool;
        if (pool.items.isEmpty && !pool.loading) {
          _retryPool(pool);
        } else {
          // 遥控 OK/空格暂停/继续（TV 口径），单击只显隐菜单。
          _togglePause();
        }
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _feedFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        // 横向阈值拖拽切推荐/真人/AI剧/漫剧：不嵌套横向 PageView，
        // 竖向 PageView 上下刷视频靠竞技场分流不受影响；
        // 左边缘 24dp 不触发，不撞系统返回手势。详情打开时禁用。
        child: HorizontalTabSwipe(
          enabled: !_covered,
          feedbackTop: 76,
          preview: _swipePreview,
          onSwipe: _swipeToTab,
          child: _pool.items.isEmpty ? _empty() : _feed(),
        ),
      ),
    );
  }

  Widget _empty() {
    final pool = _pool;
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: pool.loading
              ? const CircularProgressIndicator(color: Colors.white)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr(switch (_tab) {
                        SwipePoolKind.recommend => '暂时没有可刷的剧',
                        SwipePoolKind.live => '当前站源暂时没有真人剧可刷',
                        SwipePoolKind.comic => '当前站源暂时没有漫剧可刷',
                        SwipePoolKind.ai => '当前站源暂时没有AI剧可刷',
                      }),
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => _retryPool(pool),
                      child: Text(tr('重试')),
                    ),
                  ],
                ),
        ),
        _topBar(),
      ],
    );
  }

  Widget _feed() {
    final pool = _pool;
    return Stack(
      fit: StackFit.expand,
      children: [
        PageView.builder(
          key: ValueKey(_tab),
          controller: _pager,
          scrollDirection: Axis.vertical,
          itemCount: pool.items.length,
          onPageChanged: (index) => _onPageChanged(_tab, index),
          itemBuilder: (context, index) => _page(pool.items[index], index),
        ),
        _topBar(),
      ],
    );
  }

  Widget _topBar() {
    final television = AppScope.of(context).television;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: _chromeLayer(
        SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 640;
              return Row(
                children: [
                  _circleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: tr('返回'),
                    onTap: () => Navigator.pop(context),
                  ),
                  if (wide) ...[
                    const SizedBox(width: 10),
                    Text(
                      tr('刷一刷'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                          shadows: [
                            Shadow(color: Colors.black54, blurRadius: 8),
                          ],
                      ),
                    ),
                  ],
                  const Spacer(),
                  for (final tab in SwipePoolKind.values) ...[
                    _tabCapsule(tab, television: television),
                      if (tab != SwipePoolKind.values.last)
                        const SizedBox(width: 8),
                  ],
                  const Spacer(),
                  if (wide)
                    Text(
                      tr('上下滑换一条'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                          shadows: [
                            Shadow(color: Colors.black54, blurRadius: 8),
                          ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
      ),
    );
  }

  /// 分类胶囊：选中白底黑字；遥控焦点停留时白描边+放大（V3Chip 口径）。
  Widget _tabCapsule(SwipePoolKind tab, {required bool television}) {
    final node = _tabFocus[tab]!;
    // 焦点节点交给 V3Chip 本体：再叠一层 Focus 的话真实
    // 焦点落在内层节点，_onKey 按 _tabFocus 判左右移动
    // 就架空了。确认键由 V3Chip 触发 _switchTab，方向键
    // 不消费、冒泡回喂流区的 _onKey。
    return ListenableBuilder(
      listenable: node,
      builder: (context, _) => V3Chip(
        label: tr(tab.label),
        selected: _tab == tab,
        focused: focusVisible(node.hasPrimaryFocus),
        television: television,
        focusNode: node,
        onTap: () => _switchTab(tab),
      ),
    );
  }

  Widget _page(Drama drama, int index) {
    final current = index == _pool.index;
    final handle = current && _handleTab == _tab && _handleIndex == index
        ? _handle
        : null;
    final session = handle?.session;
    // 单击只显/隐菜单（顶栏/信息/右侧栏/进度）、画面不暂停，
    // 与所有播放面同口径；暂停/继续走菜单呼出时的中心按钮
    // 或遥控 OK/空格。无双击动作，单击立即生效不加延迟。
    return PlayerTapGestureDetector(
      enabled: current,
      doubleTapEnabled: false,
      onSingleTap: _tapChrome,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 封面只作未起播占位：视频层自带黑底，起播后再垫封面
          // 就是画面里多一层重复图，白耗解码。
          if (handle == null)
            CoverImage(
              drama: drama,
              repository: _repository,
              placeholder: const ColoredBox(color: V3.bgPrimary),
              decodeWidth: 720,
            )
          else
            PlayerVideo(handle: handle, player: handle.session.player),
          _chromeLayer(
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black38,
                  Colors.transparent,
                  Colors.transparent,
                  Colors.black87,
                ],
                stops: [0, 0.25, 0.55, 1],
              ),
            ),
          ),
          ),
          if (current && (_loadingDetail || (session?.loading ?? false)))
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          // 中心按钮随菜单出现（暂停/继续入口，与竖屏/横屏
          // 同口径）：菜单藏起时不遮画面，暂停时菜单常显。
          if (current &&
              session != null &&
              _chromeShown &&
              session.ready &&
              !session.loading)
            Center(
              child: PlayerCenterPlayButton(
                key: const ValueKey('center-play'),
                paused: session.paused,
                size: 84,
                onPressed: _togglePause,
              ),
            ),
          if (current && (_error != null || session?.error != null))
            _errorOverlay(session?.error ?? _error!),
          if (current) _info(drama, session?.episode.number),
          if (current) _rail(drama),
          if (current && session != null) _progress(session.player),
        ],
      ),
    );
  }

  Widget _errorOverlay(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  onPressed: () {
                    _pool.failStreak = 0;
                    final drama = _current;
                    if (drama != null) {
                      _details.remove('${drama.source}:${drama.id}');
                    }
                    unawaited(_start(_pool.index));
                  },
                  child: Text(tr('重试')),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: () => unawaited(_advance()),
                  child: Text(tr('下一条')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _info(Drama drama, int? episodeNumber) {
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
      if (episodeNumber != null) tr('第 {0} 集', [episodeNumber]),
      if (drama.score.isNotEmpty) drama.score,
    ].join(' · ');
    return Positioned(
      left: 16,
      right: 84,
      bottom: 0,
      child: _chromeLayer(
        SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 10)],
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  meta,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  drama.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              FilledButton.icon(
                focusNode: _fullFocus,
                onPressed: () => unawaited(_openFull()),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(tr('看全集')),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  shape: const StadiumBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _rail(Drama drama) {
    final favorite = widget.store.isFavorite(drama.id);
    return Positioned(
      right: 12,
      bottom: 96,
      child: _chromeLayer(
        Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _railButton(
            focusNode: _favoriteFocus,
            icon: favorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            label: tr('追剧'),
            color: favorite ? const Color(0xFFFF4D6D) : Colors.white,
            onTap: () => _toggleFavorite(drama),
          ),
          const SizedBox(height: 18),
          _railButton(
            icon: Icons.keyboard_arrow_down_rounded,
            label: tr('下一条'),
            onTap: () => unawaited(_advance()),
          ),
        ],
      ),
      ),
    );
  }

  Widget _railButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color color = Colors.white,
    FocusNode? focusNode,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _circleButton(icon: icon, tooltip: label, onTap: onTap, color: color, focusNode: focusNode),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
          ),
        ),
      ],
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color color = Colors.white,
    FocusNode? focusNode,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black38,
        shape: const CircleBorder(),
        child: InkWell(
          focusNode: focusNode,
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, color: color, size: 22),
          ),
        ),
      ),
    );
  }

  Widget _progress(Player player) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: _chromeLayer(
        StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, snapshot) {
          final duration = player.state.duration;
          final position = snapshot.data ?? Duration.zero;
          final value = duration.inMilliseconds > 0
              ? (position.inMilliseconds / duration.inMilliseconds).clamp(
                  0.0,
                  1.0,
                )
              : 0.0;
          return LinearProgressIndicator(
            value: value,
            minHeight: 2.5,
            backgroundColor: Colors.white24,
            valueColor: const AlwaysStoppedAnimation(Colors.white),
          );
        },
      ),
      ),
    );
  }
}
