import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../explore/explore_page.dart';
import '../explore/source_actions.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';
import '../xiaozhi/xiaozhi_panel.dart';
import 'focus_memory.dart';
import 'squircle.dart';
import 'v3_chips.dart';
import 'v3_header.dart';
import 'v3_tokens.dart';

/// V3 首页（深色柔美风 · 紫蓝渐变，借鉴 ArcaneTV 的 TV 布局思路）。
///
/// 近黑深灰底 #111318；站源胶囊 + 搜索/小智 → 分类胶囊 → 整幅 Hero（渐变遮罩、
/// 大标题、播放/片单）→ 继续观看（带进度）→ 热门剧（大数字排名）→
/// 为你推荐 → 漫剧 / 真人剧等分类板块 → 追剧速递。
/// 电视端左侧图标导航在 shell，首页 Hero 全幅、板块横版卡、焦点放大描边。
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
  final _pager = PageController();
  CatalogCategory? _rankTab;
  DramaFeed? _rankFeed;

  /// 分类板块的 feed 与待加载队列：首屏后分批串行加载，不抢首屏请求。
  final _sectionFeeds = <String, DramaFeed>{};
  final _sectionQueue = <CatalogCategory>[];
  String? _sectionSourceId;
  bool _sectionPumping = false;
  int _sectionEpoch = 0;
  Timer? _heroTimer;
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
  DateTime _heroHoldUntil = DateTime.fromMillisecondsSinceEpoch(0);

  static const _heroInterval = Duration(milliseconds: 5500);

  @override
  void initState() {
    super.initState();
    _heroTimer = Timer.periodic(_heroInterval, (_) => _advanceHero());
  }

  @override
  void dispose() {
    _sectionEpoch++;
    _sectionQueue.clear();
    _heroTimer?.cancel();
    _backdropTimer?.cancel();
    _backdrop.dispose();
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

  Future<void> _refreshAll() async {
    for (final feed in _sectionFeeds.values) {
      if (!feed.loading) unawaited(feed.reload(force: true));
    }
    await _explore.refresh();
  }

  void _advanceHero() {
    if (!mounted || _heroCount <= 1 || !_pager.hasClients) return;
    // 遥控焦点停在 Hero 按钮上时暂停轮播，避免焦点被换页带到屏外。
    if (_heroFocusCount > 0) return;
    if (DateTime.now().isBefore(_heroHoldUntil)) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final next = (_heroIndex + 1) % _heroCount;
    _pager.animateToPage(next, duration: V3.long, curve: V3.ease);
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
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$failure')));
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
  List<CatalogCategory> get _categoryTabs =>
      _explore.tabs.where((tab) => tab.id != recommendTab.id).toList();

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
      if (hot != null) sections.add(_HomeSection(hot, tr('热门剧')));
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
  /// 失败/为空的板块在 build 里直接不渲染，不报错。
  void _scheduleSections(String sourceId, List<_HomeSection> sections) {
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
    try {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      while (mounted && epoch == _sectionEpoch && _sectionQueue.isNotEmpty) {
        final tab = _sectionQueue.removeAt(0);
        if (_sectionFeeds.containsKey(tab.id)) continue;
        final feed = _explore.feedOf(tab);
        _sectionFeeds[tab.id] = feed;
        var waited = Duration.zero;
        while (mounted &&
            epoch == _sectionEpoch &&
            feed.loading &&
            waited < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          waited += const Duration(milliseconds: 200);
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      _sectionPumping = false;
      if (mounted && _sectionQueue.isNotEmpty) {
        unawaited(_pumpSections(_sectionEpoch));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final inset = V3.pageInset(form);
    final cardWidth = switch (form) {
      // 手机按屏宽算：一屏约 3 张露边可滑（inset 两侧 + 2 个间距）。
      FormFactor.phone =>
        ((MediaQuery.sizeOf(context).width - inset * 2 - 14 * 2) / 3.2).clamp(
          100.0,
          124.0,
        ),
      FormFactor.pad => 148.0,
      FormFactor.television => 300.0,
      FormFactor.window => 168.0,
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
              message: SourceSite.values.isEmpty
                  ? tr('先添加一个站源模块，再回来发现好剧')
                  : tr('站源都关掉了，在模块页开启一个再回来'),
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
        _ensureRank(_explore);
        final recommendTab = _explore.tabs.contains(recommendTabConst)
            ? recommendTabConst
            : _explore.tabs.firstOrNull;
        final feed = recommendTab == null
            ? null
            : _explore.feedOf(recommendTab);
        final hero = (feed?.items ?? const <Drama>[])
            .where((drama) => drama.cover.isNotEmpty)
            .take(ExploreFeed.featuredCount)
            .toList();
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
        if (recommendAll.length < 6 &&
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
        final favorites = widget.store.favorites.take(12).toList();
        final history = widget.store.history.take(12).toList();
        final rankItems = (_rankFeed?.items ?? const <Drama>[])
            .take(12)
            .toList();
        final sections = _homeSections(hasRank: _rankTab != null);
        _scheduleSections(source.id, sections);

        return Scaffold(
          backgroundColor: V3.bgPrimary,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (form == FormFactor.television)
                _FocusBackdrop(backdrop: _backdrop),
              RefreshIndicator(
                color: V3.accentSolid,
                backgroundColor: V3.bgSecondary,
                onRefresh: _refreshAll,
                child: CustomScrollView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (form != FormFactor.television)
                      SliverToBoxAdapter(
                        child: SafeArea(
                          bottom: false,
                          child: V3SourceHeader(
                            inset: inset,
                            onSearch: () =>
                                openSearch(context, widget.store, source),
                            sourceName: source.name,
                            onSwitchSource: (anchor) =>
                                pickSource(anchor, widget.store),
                            onXiaozhi: () =>
                                showXiaozhiPanel(context, store: widget.store),
                          ),
                        ),
                      ),
                    if (_categoryTabs.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 16, 0, 0),
                          child: _CategoryRow(
                            tabs: _categoryTabs,
                            inset: inset,
                            television: form == FormFactor.television,
                            onTap: (tab) => openPage(
                              context,
                              (_) => ExplorePage(
                                store: widget.store,
                                initialTabId: tab.id,
                              ),
                            ),
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: Padding(
                        // 整幅 Hero：贴边沉浸首屏，底部渐隐融入底色。
                        padding: EdgeInsets.only(
                          top: form == FormFactor.television ? 14 : 16,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: switch (form) {
                              FormFactor.television =>
                                MediaQuery.sizeOf(context).height * 0.56,
                              FormFactor.window => 480,
                              _ => double.infinity,
                            },
                          ),
                          child: _HeroCard(
                            form: form,
                            items: hero,
                            pager: _pager,
                            index: _heroIndex,
                            inset: inset,
                            isFavorite: (drama) =>
                                widget.store.isFavorite(drama.id),
                            onPageChanged: (i) {
                              setState(() => _heroIndex = i);
                              if (form == FormFactor.television &&
                                  i < hero.length) {
                                _backdrop.value = hero[i];
                              }
                            },
                            onUserDrag: () => _heroHoldUntil = DateTime.now()
                                .add(const Duration(seconds: 9)),
                            onPlay: (drama) => _open(drama, autoplay: true),
                            onDetail: _open,
                            onToggleFavorite: _toggleFavorite,
                            onFocusChanged: _heroFocusChanged,
                          ),
                        ),
                      ),
                    ),
                    if (history.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 24, 0, 0),
                          child: _ContinueRail(
                            entries: history,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            onOpen: (entry) =>
                                _open(entry.drama, autoplay: true),
                            onCardFocus: (drama) =>
                                _cardFocused(tr('继续观看'), drama),
                          ),
                        ),
                      ),
                    if (rankItems.isNotEmpty && _rankTab != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 26, 0, 0),
                          child: _Rail(
                            title: tr('今日热门'),
                            onTitleTap: () => openPage(
                              context,
                              (_) => ExplorePage(
                                store: widget.store,
                                initialTabId: _rankTab!.id,
                              ),
                            ),
                            items: rankItems,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            onCardFocus: (drama) =>
                                _cardFocused(tr('今日热门'), drama),
                            rankOf: (drama) =>
                                _explore.rankIn(_rankTab!, drama),
                            bigRank: form != FormFactor.television,
                            onOpen: _open,
                          ),
                        ),
                      ),
                    if (recommend.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 26, 0, 0),
                          child: _Rail(
                            title: tr('为你推荐'),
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
                            onCardFocus: (drama) =>
                                _cardFocused(tr('为你推荐'), drama),
                            onOpen: _open,
                          ),
                        ),
                      ),
                    for (final section in sections)
                      if ((_sectionFeeds[section.tab.id]?.items ??
                              const <Drama>[])
                          .isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(inset, 26, 0, 0),
                            child: _Rail(
                              title: section.title,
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
                              onCardFocus: (drama) =>
                                  _cardFocused(section.title, drama),
                              onOpen: _open,
                            ),
                          ),
                        ),
                    if (favorites.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(inset, 26, 0, 0),
                          child: _Rail(
                            title: tr('追剧速递'),
                            actionLabel: tr('全部'),
                            onAction: () => openPage(
                              context,
                              (_) => ExplorePage(store: widget.store),
                            ),
                            items: favorites,
                            width: cardWidth,
                            inset: inset,
                            landscape: form == FormFactor.television,
                            onCardFocus: (drama) =>
                                _cardFocused(tr('追剧速递'), drama),
                            onOpen: _open,
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        // 悬浮底栏高 68 + 上下 padding 20，再加安全区与间距，
                        // 最后一排卡片副标题不被底栏遮住。
                        height: form == FormFactor.phone
                            ? 88 + 28 + MediaQuery.viewPaddingOf(context).bottom
                            : form == FormFactor.television
                            ? 48
                            : 40,
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
                      colors: [Color(0x66111318), V3.bgPrimary],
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
  const _HomeSection(this.tab, this.title);
  final CatalogCategory tab;
  final String title;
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
  });
  final List<CatalogCategory> tabs;
  final double inset;
  final void Function(CatalogCategory tab) onTap;
  final bool television;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: television ? 42 : 38,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      // 电视焦点放大与光晕不被横滑视口裁掉。
      clipBehavior: television ? Clip.none : Clip.hardEdge,
      padding: EdgeInsets.only(right: inset),
      itemCount: tabs.length,
      separatorBuilder: (_, _) => SizedBox(width: television ? 12 : 9),
      itemBuilder: (context, i) {
        final tab = tabs[i];
        return V3Pressable(
          onTap: () => onTap(tab),
          focusRadius: V3.radiusChip,
          child: Center(
            child: V3Chip(
              label: _categoryLabel(tab),
              selected: false,
              television: television,
              showCheck: false,
            ),
          ),
        );
      },
    ),
  );
}

/// Hero 轮播：非电视端为内嵌圆角卡，电视端为全幅大图。
class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.form,
    required this.items,
    required this.pager,
    required this.index,
    required this.inset,
    required this.isFavorite,
    required this.onPageChanged,
    required this.onUserDrag,
    required this.onPlay,
    required this.onDetail,
    required this.onToggleFavorite,
    required this.onFocusChanged,
  });
  final FormFactor form;
  final List<Drama> items;
  final PageController pager;
  final int index;
  final double inset;
  final bool Function(Drama drama) isFavorite;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onUserDrag;
  final void Function(Drama drama) onPlay;
  final void Function(Drama drama) onDetail;
  final void Function(Drama drama) onToggleFavorite;
  final ValueChanged<bool> onFocusChanged;

  @override
  Widget build(BuildContext context) {
    final television = form == FormFactor.television;
    // 整幅 Hero：手机约六成屏高（竖版封面裁切焦点上移保脸），
    // 平板略矮，窗口固定高，电视 56% 屏高全幅。
    final card = ClipRRect(
      borderRadius: BorderRadius.zero,
      child: items.isEmpty
          ? const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF241B3D), V3.bgSecondary],
                ),
              ),
              child: Center(
                child: CircularProgressIndicator(color: V3.accentSolid),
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
                  child: PageView.builder(
                    controller: pager,
                    itemCount: items.length,
                    onPageChanged: onPageChanged,
                    itemBuilder: (context, i) => ExcludeFocus(
                      // 电视端只让当前页按钮进焦点序，左右键不会跳到屏外页。
                      excluding: television && i != index,
                      child: _HeroPage(
                        drama: items[i],
                        television: television,
                        inset: inset,
                        favorite: isFavorite(items[i]),
                        autofocusPlay:
                            television &&
                            i == index &&
                            ShellForeground.of(context),
                        onPlay: () => onPlay(items[i]),
                        onDetail: () => onDetail(items[i]),
                        onToggleFavorite: () => onToggleFavorite(items[i]),
                        onFocusChanged: onFocusChanged,
                      ),
                    ),
                  ),
                ),
                if (items.length > 1)
                  Positioned(
                    left: television ? inset : 0,
                    right: television ? null : 0,
                    bottom: television ? 16 : 10,
                    child: Row(
                      mainAxisSize: television
                          ? MainAxisSize.min
                          : MainAxisSize.max,
                      mainAxisAlignment: television
                          ? MainAxisAlignment.start
                          : MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          AnimatedContainer(
                            duration: V3.medium,
                            curve: V3.ease,
                            width: i == index ? 22 : 7,
                            height: 3,
                            decoration: BoxDecoration(
                              gradient: i == index ? V3.accentGradient : null,
                              color: i == index
                                  ? null
                                  : Colors.white.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          if (i != items.length - 1) const SizedBox(width: 5),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
    final screenHeight = MediaQuery.sizeOf(context).height;
    return switch (form) {
      FormFactor.phone => SizedBox(
        height: (screenHeight * 0.58).clamp(420.0, 560.0),
        child: card,
      ),
      FormFactor.pad => SizedBox(
        height: (screenHeight * 0.52).clamp(420.0, 600.0),
        child: card,
      ),
      FormFactor.television => SizedBox(
        height: screenHeight * 0.56,
        child: card,
      ),
      FormFactor.window => SizedBox(height: 480, child: card),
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

  @override
  Widget build(BuildContext context) =>
      television ? _televisionPage(context) : _cardPage(context);

  Widget _televisionPage(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final decodeWidth = (size.width * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(720, 1600);
    final titleSize = size.height < 650 ? 42.0 : 48.0;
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
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xD9000000), Color(0x66000000), Color(0x00000000)],
              stops: [0, 0.48, 0.82],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00000000), Color(0xCC000000)],
              stops: [0.42, 1],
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
          bottom: size.height < 650 ? 36 : 44,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(760, size.width * 0.68),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                V3Glass(
                  radius: 999,
                  color: Colors.black.withValues(alpha: 0.34),
                  blur: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    child: Text(
                      drama.badge.isNotEmpty
                          ? drama.badge
                          : drama.category.isNotEmpty
                          ? drama.category
                          : tr('今日推荐'),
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
                const SizedBox(height: 8),
                Text(
                  drama.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: titleSize,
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
                  const SizedBox(height: 7),
                  Text(
                    drama.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.35,
                      color: Colors.white.withValues(alpha: 0.88),
                      shadows: const [
                        Shadow(color: Color(0x80000000), blurRadius: 12),
                      ],
                    ),
                  ),
                ],
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _GradientPill(
                      icon: Icons.play_arrow_rounded,
                      label: tr('立即播放'),
                      onTap: onPlay,
                      height: 52,
                      fontSize: 17,
                      iconSize: 23,
                      autofocus: autofocusPlay,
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
                      onFocusChanged: onFocusChanged,
                    ),
                  ],
                ),
              ],
            ),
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
      ...drama.tags.where((tag) => tag != drama.category).take(3),
      if (drama.score.isNotEmpty) '★ ${drama.score}',
      if (year.isNotEmpty && int.tryParse(year) != null) year,
      if (drama.heat.isNotEmpty)
        drama.heat
      else if (drama.views.isNotEmpty)
        drama.views,
      if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
      if (drama.releaseStatus == 'finished' ||
          drama.releaseStatus == 'completed' ||
          drama.releaseStatus == 'ongoing')
        drama.releaseLabel,
    ];
    return parts.take(7).join('  ·  ');
  }

  /// 手机/平板/窗口整幅 Hero：渐变遮罩 + 大标题 + 元信息 +
  /// 紫蓝渐变「播放」与毛玻璃「片单」双按钮。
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
            colors: [Color(0x66111318), Color(0x00111318), V3.bgPrimary],
            stops: [0, 0.35, 1],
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
        left: 20,
        right: 20,
        bottom: 34,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_tags.isNotEmpty)
              Text(
                _tags.join('  ·  '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              drama.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 34,
                height: 1.15,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                color: Colors.white,
                shadows: [Shadow(color: Color(0x99000000), blurRadius: 18)],
              ),
            ),
            if (drama.description.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                drama.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: Colors.white.withValues(alpha: 0.88),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _HeroButton(
                  icon: Icons.play_arrow_rounded,
                  label: tr('播放'),
                  primary: true,
                  onTap: onPlay,
                ),
                const SizedBox(width: 12),
                _HeroButton(
                  icon: favorite ? Icons.check_rounded : Icons.add_rounded,
                  label: favorite ? tr('已加入') : tr('片单'),
                  primary: false,
                  onTap: onToggleFavorite,
                ),
              ],
            ),
          ],
        ),
      ),
    ],
  );

  List<String> get _tags => [
    if (drama.badge.isNotEmpty) drama.badge,
    if (drama.category.isNotEmpty) drama.category,
    ...drama.tags.where((tag) => tag != drama.category).take(2),
    if (drama.score.isNotEmpty) '★ ${drama.score}',
    if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
  ].take(4).toList();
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
  });
  final String title;
  final double inset;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  /// 分类板块：标题带 > 箭头，点标题进发现页对应分类。
  final VoidCallback? onTitleTap;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final titleText = Text(
      title,
      style: TextStyle(
        fontSize: television ? 24 : 19,
        fontWeight: FontWeight.w700,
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

/// 海报横滑带；榜单带名次角标，卡片点击进详情。
/// 电视端 [landscape] 时改 16:9 横版卡，其余形态保持竖版海报卡。
class _Rail extends StatefulWidget {
  const _Rail({
    required this.title,
    required this.items,
    required this.width,
    required this.inset,
    required this.onOpen,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.onTitleTap,
    this.rankOf,
    this.landscape = false,
    this.bigRank = false,
    this.onCardFocus,
  });
  final String title;
  final List<Drama> items;
  final double width;
  final double inset;
  final void Function(Drama drama) onOpen;
  final void Function(Drama drama)? onCardFocus;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final VoidCallback? onTitleTap;
  final int? Function(Drama drama)? rankOf;
  final bool landscape;

  /// 热门行大数字排名（手机/平板/窗口）：描边大数字压在海报左下。
  final bool bigRank;

  @override
  State<_Rail> createState() => _RailState();
}

class _RailState extends State<_Rail> {
  late final _scroll = ScrollController(
    initialScrollOffset: TvFocusMemory.offsetOf(widget.title),
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(
      () => TvFocusMemory.recordOffset(widget.title, _scroll.offset),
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
        ),
        const SizedBox(height: V3.railGap),
        SizedBox(
          height: landscape ? width * 9 / 16 : width * 1.5 + 52,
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
                    rank: widget.rankOf?.call(items[i]),
                    onTap: () => widget.onOpen(items[i]),
                    focusNode: TvFocusMemory.nodeFor(title, items[i].id),
                    onFocusChanged: (focused) {
                      if (focused) widget.onCardFocus?.call(items[i]);
                    },
                  )
                : _PosterCard(
                    drama: items[i],
                    width: width,
                    rank: widget.bigRank ? null : widget.rankOf?.call(items[i]),
                    bigRank: widget.bigRank
                        ? widget.rankOf?.call(items[i])
                        : null,
                    onTap: () => widget.onOpen(items[i]),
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
    this.landscape = false,
    this.onCardFocus,
  });
  final List<WatchEntry> entries;
  final double width;
  final double inset;
  final void Function(WatchEntry entry) onOpen;
  final bool landscape;
  final void Function(Drama drama)? onCardFocus;

  @override
  State<_ContinueRail> createState() => _ContinueRailState();
}

class _ContinueRailState extends State<_ContinueRail> {
  late final _scroll = ScrollController(
    initialScrollOffset: TvFocusMemory.offsetOf(tr('继续观看')),
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(
      () => TvFocusMemory.recordOffset(tr('继续观看'), _scroll.offset),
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
        _RailHeader(title: tr('继续观看'), inset: inset, television: landscape),
        const SizedBox(height: V3.railGap),
        SizedBox(
          height: landscape ? width * 9 / 16 : width * 1.5 + 52,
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
              final total = entry.drama.episodes;
              final progress = total > 0
                  ? entry.episode / total
                  : entry.duration > 0
                  ? entry.position / entry.duration
                  : 0.0;
              final subtitle =
                  total > 0 && entry.episode >= total && entry.finished
                  ? tr('已看完')
                  : total > 0
                  ? tr('看到第 {0} 集 · 共 {1} 集', [entry.episode, total])
                  : tr('看到第 {0} 集', [entry.episode]);
              return landscape
                  ? _LandscapeCard(
                      drama: entry.drama,
                      width: width,
                      subtitle: subtitle,
                      progress: progress.clamp(0.0, 1.0),
                      onTap: () => widget.onOpen(entry),
                      focusNode: TvFocusMemory.nodeFor(
                        tr('继续观看'),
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
    this.rank,
    this.subtitle,
    this.progress,
    this.focusNode,
    this.onFocusChanged,
  });
  final Drama drama;
  final double width;
  final VoidCallback onTap;
  final int? rank;
  final String? subtitle;
  final double? progress;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  String get _sub {
    if (subtitle case final subtitle?) return subtitle;
    if (drama.description.isNotEmpty) return drama.description;
    return [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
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
                  colors: [Color(0x00000000), Color(0xD9000000)],
                  stops: [0.38, 1],
                ),
              ),
            ),
            if (rank case final rank?)
              Positioned(
                left: 10,
                top: 10,
                child: V3Glass(
                  radius: 9,
                  color: Colors.black.withValues(alpha: 0.42),
                  blur: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    child: Text(
                      '$rank',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            if (progress != null)
              Positioned(
                right: 10,
                top: 10,
                child: V3Glass(
                  radius: 999,
                  color: Colors.black.withValues(alpha: 0.42),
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
            else if (drama.score.isNotEmpty)
              Positioned(
                right: 10,
                top: 10,
                child: V3Glass(
                  radius: 999,
                  color: Colors.black.withValues(alpha: 0.42),
                  blur: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 13,
                          color: V3.rating,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          drama.score,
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
                child: ShaderMask(
                  shaderCallback: (bounds) =>
                      V3.accentGradient.createShader(bounds),
                  blendMode: BlendMode.srcIn,
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 4,
                    color: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.24),
                    stopIndicatorColor: Colors.transparent,
                  ),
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
    this.rank,
    this.bigRank,
    this.subtitle,
    this.progress,
  });
  final Drama drama;
  final double width;
  final VoidCallback onTap;
  final int? rank;

  /// 大数字排名：描边数字压海报左下，卡片整体加宽容纳数字。
  final int? bigRank;
  final String? subtitle;
  final double? progress;

  String get _sub {
    if (subtitle case final subtitle?) return subtitle;
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
    ].join(' · ');
    return meta.isNotEmpty ? meta : drama.description;
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: bigRank != null ? width + 36 : width,
    // 整卡可点（含标题/副标题），此前只有封面能点，点字没反应。
    child: V3Pressable(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: bigRank != null ? width + 36 : width,
            height: width * 1.5,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: bigRank != null ? 36 : 0,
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
                if (bigRank case final bigRank?)
                  Positioned(
                    left: 0,
                    bottom: -6,
                    child: Text(
                      '$bigRank',
                      style: TextStyle(
                        fontSize: 88,
                        height: 1,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -4,
                        foreground: Paint()
                          ..style = PaintingStyle.stroke
                          ..strokeWidth = 2.5
                          ..color = V3.accentSolid,
                        shadows: const [
                          Shadow(color: Color(0x66000000), blurRadius: 8),
                        ],
                      ),
                    ),
                  ),
                if (progress != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ShaderMask(
                      shaderCallback: (bounds) =>
                          V3.accentGradient.createShader(bounds),
                      blendMode: BlendMode.srcIn,
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3.5,
                        color: Colors.white,
                        backgroundColor: Colors.white.withValues(alpha: 0.24),
                        stopIndicatorColor: Colors.transparent,
                      ),
                    ),
                  ),
                if (rank case final rank?)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: V3Glass(
                      radius: 9,
                      color: Colors.black.withValues(alpha: 0.42),
                      blur: 0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        child: Text(
                          '$rank',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (drama.score.isNotEmpty)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: V3Glass(
                      radius: 999,
                      color: Colors.black.withValues(alpha: 0.42),
                      blur: 0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 12,
                              color: V3.rating,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              drama.score,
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
          const SizedBox(height: 8),
          Padding(
            padding: EdgeInsets.only(left: bigRank != null ? 36 : 0),
            child: Text(
              drama.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                height: 1.25,
                color: V3.textPrimary,
              ),
            ),
          ),
          if (_sub.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: EdgeInsets.only(left: bigRank != null ? 36 : 0),
              child: Text(
                _sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: V3.textTertiary),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Hero 双按钮：主按钮白底黑字「播放」，次按钮深灰半透明「片单」。
class _HeroButton extends StatelessWidget {
  const _HeroButton({
    required this.icon,
    required this.label,
    required this.primary,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool primary;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => V3Pressable(
    onTap: onTap,
    focusRadius: V3.radiusButton,
    child: DecoratedBox(
      decoration: ShapeDecoration(
        gradient: primary ? V3.accentGradient : null,
        color: primary ? null : Colors.white.withValues(alpha: 0.16),
        shape: const SquircleBorder(radius: V3.radiusButton),
        shadows: primary ? V3.glowShadow : null,
      ),
      child: SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 26),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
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

class _GradientPill extends StatelessWidget {
  const _GradientPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.height = 44,
    this.fontSize = 15,
    this.iconSize = 20,
    this.autofocus = false,
    this.onFocusChanged,
    this.focusRadius = 18,
    this.revealOnly = false,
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

  @override
  Widget build(BuildContext context) => V3Pressable(
    onTap: onTap,
    focusRadius: focusRadius,
    autofocus: autofocus,
    onFocusChanged: onFocusChanged,
    revealOnly: revealOnly,
    child: DecoratedBox(
      decoration: ShapeDecoration(
        gradient: V3.accentGradient,
        shape: const SquircleBorder(radius: V3.radiusButton),
        shadows: [
          BoxShadow(
            color: V3.accentSolid.withValues(alpha: 0.42),
            blurRadius: 18,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: height > 44 ? 28 : 22),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: iconSize, color: Colors.white),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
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

/// 电视 Hero 次按钮：玻璃胶囊（加入收藏）。
class _GlassPill extends StatelessWidget {
  const _GlassPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.onFocusChanged,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onFocusChanged;

  @override
  Widget build(BuildContext context) => V3Pressable(
    onTap: onTap,
    focusRadius: V3.radiusButton,
    onFocusChanged: onFocusChanged,
    revealOnly: true,
    child: V3Glass(
      radius: V3.radiusButton,
      color: Colors.white.withValues(alpha: 0.14),
      blur: 0,
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 26),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 21, color: Colors.white),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 17,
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
