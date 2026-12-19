import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../aggregate_search.dart';
import '../../catalog_sort.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../../source_catalog.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/letter_keyboard.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/source_switch_sheet.dart';
import '../widgets/status_view.dart';

/// 当前站源的热搜榜：只认站源自己声明的热搜榜单（榜名含「热搜」
/// 或榜单 id 含 hot_search/hotsearch），优先「全部」组。
/// 没有热搜榜的站源返回空，搜索空态就不显示热搜区，不造假词。
RankingBoard? pickHotSearchBoard(List<RankingBoard> boards, String source) {
  final candidates = [
    for (final board in boards)
      if (board.source == source &&
          (board.name.contains('热搜') ||
              board.id.contains('hot_search') ||
              board.id.contains('hotsearch')))
        board,
  ];
  if (candidates.isEmpty) return null;
  for (final board in candidates) {
    if (board.group == 'all') return board;
  }
  return candidates.first;
}

/// 热搜词：榜单条目标题去重限量，空标题不进空态。
List<String> hotSearchWords(RankingPage page, {int limit = 10}) {
  final words = <String>[];
  final seen = <String>{};
  for (final item in page.items) {
    final title = item.drama.title.trim();
    if (title.isEmpty || !seen.add(title)) continue;
    words.add(title);
    if (words.length >= limit) break;
  }
  return words;
}

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
  });
  final LocalStore store;
  final SourceSite source;
  final String query;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(text: widget.query);
  final _focus = FocusNode();

  /// 页脚重试钮 TV 六键链：网格末行下键落重试钮，
  /// 上键/ error 消失回原末行格（见 FeedFooter）。
  final _footerRetryFocus = FocusNode(debugLabel: 'search-footer-retry');
  final _gridFocusHandle = DramaGridFocusHandle();
  int _footerReturnIndex = 0;

  bool _footerDown(DramaFeed feed, int index) {
    if (feed.error.isEmpty || feed.loadingMore) return false;
    _footerReturnIndex = index;
    if (focusNodeAttached(_footerRetryFocus)) {
      revealFocus(_footerRetryFocus);
    } else {
      ensureFocus(
        _footerRetryFocus,
        scrollIntoView: () => _gridFocusHandle.scrollGrid(1),
        fallback: () => _gridFocusHandle.focusIndex(index),
      );
    }
    return true;
  }

  late AppRepository _repository;
  late SourceCatalog _catalog;
  DramaFeed? _results;
  String _submitted = '';
  List<String> _suggestions = const [];

  /// 空态热搜词（当前源热搜榜真数据）；无榜/失败/空榜时保持空，
  /// 空态区整段隐藏。空词联想接口实证不返热搜（红果空词 500），
  /// 不拿它凑数。
  List<String> _hotWords = const [];
  Timer? _debounce;
  int _suggestion = 0;
  final _shownSuggestions = <Object>{};
  bool _ready = false;

  /// 聚合搜索（全部站源）/ 本站搜索。多站源时默认聚合（FongMi
  /// 聚搜），单站源退化为本站。
  bool _aggregate = false;
  AggregateProgress? _aggProgress;
  // 聚合结果按站源筛选（左栏）：''=全部，每组只露最佳一份。
  String _aggSource = '';
  StreamSubscription<AggregateProgress>? _aggSub;

  bool get _canAggregate =>
      widget.store.sources.where((site) => site.pagedSearch).length > 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, widget.source);
    // 记住上次聚合/本站选择；从未选过才多站源默认聚合。
    _aggregate = _canAggregate && (widget.store.searchAggregate ?? true);
    // 带词进来也要备热搜：无结果空态下可直接点热搜换词。
    unawaited(_loadHotWords());
    if (widget.query.trim().isNotEmpty) _submit(widget.query);
  }

  Future<void> _loadHotWords() async {
    try {
      final boards = await _repository.rankingBoards();
      final board = pickHotSearchBoard(boards, widget.source.id);
      if (board == null) return;
      final words = hotSearchWords(await _repository.rankings(board));
      if (mounted && words.isNotEmpty) {
        setState(() => _hotWords = words);
      }
    } catch (_) {
      // 热搜加载失败就保持干净空态，不报错、不占位。
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _suggestion++;
    unawaited(_repository.cancelSuggestions());
    _results?.dispose();
    unawaited(_aggSub?.cancel());
    _controller.dispose();
    _focus.dispose();
    _footerRetryFocus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _submit(String text) {
    final query = text.trim();
    if (query.isEmpty) return;
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    unawaited(
      widget.store
          .rememberSearch(query, source: widget.source.id)
          .catchError((Object _) {}),
    );
    _results?.dispose();
    _results = null;
    unawaited(_aggSub?.cancel());
    _aggSub = null;
    _aggProgress = null;
    _aggSource = '';
    if (_aggregate && _canAggregate) {
      _aggSub = AggregateSearch(_repository, widget.store).search(query).listen(
        (progress) {
          if (mounted) setState(() => _aggProgress = progress);
        },
      );
      setState(() {
        _submitted = query;
        _suggestions = const [];
      });
      return;
    }
    final results = _results = DramaFeed(
      load: (page, _) => _catalog.search(query, page: page),
    )..addListener(() => setState(() {}));
    unawaited(results.reload());
    setState(() {
      _submitted = query;
      _suggestions = const [];
    });
  }

  void _changed(String text) {
    _debounce?.cancel();
    final query = text.trim();
    final generation = ++_suggestion;
    if (!widget.source.searchSuggestions || query.isEmpty) {
      setState(() => _suggestions = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(widget.source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  /// TV/pad 遥控方向键只在本页子树内逐格走：字母键盘、
  /// 输入框、模式胶囊、联想/历史/结果同一区，候选不串
  /// 壳层侧栏与相邻 tab；左边缘 ignored 交壳层，上边缘
  /// 无出口停住（结果上键几何回胶囊/搜索框）。本站网格
  /// 显式链在内层先接，边缘 ignored 才冒泡到这里，不
  /// 破坏网格链；输入框光标左右由 textFieldKeepsKey
  /// 在 remotePageKey 内让行。手机/PC 窗口不接。
  /// pageContext 传 build context：它是本页全部焦点节点
  /// 的祖先元素（同追剧/历史页口径）。
  KeyEventResult _remoteKey(BuildContext context, KeyEvent event) {
    final form = AppScope.formFactorOf(context);
    return form == FormFactor.television || form == FormFactor.pad
        ? remotePageKey(context, event)
        : KeyEventResult.ignored;
  }

  Widget _remoteWrap(BuildContext context, Widget child) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _remoteKey(context, event),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final field = SearchField(
      hint: _aggregate && _canAggregate
          ? tr('聚合搜索全部站源')
          : tr('在 {0} 中搜索', [widget.source.name]),
      controller: _controller,
      focusNode: _focus,
      autofocus:
          widget.query.isEmpty &&
          !(AppScope.of(context).television && widget.store.televisionKeyboard),
      onChanged: _changed,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches: widget.source.searchSuggestions
          ? (query) => _repository.suggestions(widget.source.id, query)
          : null,
    );
    if (AppScope.of(context).television) {
      // TV 横版参考 FongMi：左字母键盘、右输入框与联想/历史/
      // 结果，遥控方向键在键盘与结果间移动，输入即联想、确定
      // 搜索。关掉「搜索用字母键盘」时退回整宽输入框+系统输入法。
      final keyboard = widget.store.televisionKeyboard;
      final content = Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              keyboard ? 0 : televisionInset,
              27,
              televisionInset,
              0,
            ),
            child: field,
          ),
          Expanded(child: FadeSwitcher(child: _body(context))),
        ],
      );
      return _remoteWrap(
        context,
        Scaffold(
          body: keyboard
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        televisionInset,
                        27,
                        20,
                        27,
                      ),
                      child: SizedBox(
                        width: 360,
                        child: ListenableBuilder(
                          listenable: _controller,
                          builder: (context, _) => LetterKeyboardPanel(
                            text: _controller.text,
                            autofocus: widget.query.isEmpty,
                            onChanged: (text) {
                              _controller.text = text;
                              _changed(text);
                            },
                            onSubmit: _submit,
                          ),
                        ),
                      ),
                    ),
                    Expanded(child: content),
                  ],
                )
              : content,
        ),
      );
    }
    return _remoteWrap(
      context,
      Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Padding(
            padding: const EdgeInsets.only(right: 16),
            child: field,
          ),
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: FadeSwitcher(child: _body(context)),
        ),
      ),
    );
  }

  Widget _modeChips(BuildContext context) {
    if (!_canAggregate) return const SizedBox.shrink();
    final television = AppScope.of(context).television;
    return Padding(
      padding: EdgeInsets.fromLTRB(television ? televisionInset : 16, 8, 16, 0),
      child: Row(
        children: [
          for (final (aggregate, label) in [
            (true, tr('聚合搜索')),
            (false, tr('本站搜索')),
          ])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FocusRing(
                radius: 999,
                child: ChoiceChip(
                  label: Text(label),
                  selected: _aggregate == aggregate,
                  onSelected: (_) {
                    if (_aggregate == aggregate) return;
                    setState(() => _aggregate = aggregate);
                    // 记住这次选择，下次进搜索直接是这个模式。
                    unawaited(
                      widget.store
                          .setSearchAggregate(aggregate)
                          .catchError((Object _) {}),
                    );
                    if (_submitted.isNotEmpty) _submit(_submitted);
                  },
                ),
              ),
            ),
          if (_aggregate && _aggProgress != null)
            Expanded(
              child: Text(
                _aggProgress!.finished
                    ? tr('已搜 {0} 个站源，找到 {1} 部', [
                        _aggProgress!.total,
                        _aggProgress!.variantCount,
                      ])
                    : tr('搜索中 {0}/{1} 个站源', [
                        _aggProgress!.done,
                        _aggProgress!.total,
                      ]),
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  Widget _aggregateBody(BuildContext context) {
    final progress = _aggProgress;
    final television = AppScope.of(context).television;
    if (progress == null || (progress.groups.isEmpty && !progress.finished)) {
      return StatusView.loading(
        key: ValueKey('agg-loading'),
        title: tr('正在搜索'),
      );
    }
    if (progress.groups.isEmpty) {
      return _emptyWithHot(
        context,
        StatusView(
          key: ValueKey('agg-empty'),
          title: tr('没有找到「{0}」', [_submitted]),
          message: progress.failed > 0
              ? tr('{0} 个站源搜索失败，换个关键词试试', [progress.failed])
              : tr('换个关键词试试'),
          icon: Icons.search_off_rounded,
        ),
      );
    }
    if (television) {
      // 随 store 重建：行尾追剧胶囊切换后标签即时更新，
      // 行 element 复用、焦点不丢。
      return ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => ListView.builder(
          key: ValueKey(('agg', _submitted)),
          padding: const EdgeInsets.fromLTRB(
            televisionInset,
            8,
            televisionInset,
            24,
          ),
          itemCount: progress.groups.length,
          itemBuilder: (context, index) {
            final group = progress.groups[index];
            if (group.variants.length == 1) {
              return AggregateDramaTile(
                drama: group.first,
                autofocus: index == 0,
                followed: widget.store.isFavorite(group.first.id),
                onFollow: () => quickFollow(context, widget.store, group.first),
                onTap: () => _open(group.first),
              );
            }
            return ExpansionTile(
              initiallyExpanded: index == 0,
              leading: SizedBox(
                width: 44,
                height: 60,
                child: DramaCover(
                  drama: group.first,
                  radius: 8,
                  details: false,
                ),
              ),
              title: Text(
                group.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(tr('{0} 个站源可看', [group.variants.length])),
              children: [
                for (final (variantIndex, drama) in group.variants.indexed)
                  AggregateDramaTile(
                    drama: drama,
                    // 首组多版本时首个子行给落点：此前只有单
                    // 版本首行 autofocus，多版本首组结果到达
                    // 后焦点悬空在 scope、方向键无落点（P1）。
                    // 首组默认展开，子行可见；已有键盘/输入框
                    // 焦点时 autofocus 不抢，与本站网格口径
                    // 一致；上键经组标题回模式胶囊。
                    autofocus: index == 0 && variantIndex == 0,
                    followed: widget.store.isFavorite(drama.id),
                    onFollow: () => quickFollow(context, widget.store, drama),
                    onTap: () => _open(drama),
                  ),
              ],
            );
          },
        ),
      );
    }
    // 手机/平板/窗口：左站源栏筛选 + 右海报墙。全部时每组只露
    // 最佳一份（副标题标站源数），选站源看该源全部结果，
    // 不像参考视频那样同剧重复铺满墙。
    final counts = <String, int>{};
    for (final group in progress.groups) {
      for (final drama in group.variants) {
        counts[drama.source] = (counts[drama.source] ?? 0) + 1;
      }
    }
    final sources = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final selected = sources.contains(_aggSource) ? _aggSource : '';
    final items = <(Drama, String)>[
      if (selected.isEmpty)
        for (final group in progress.groups)
          (
            group.first,
            group.variants.length > 1
                ? tr('{0} 个站源可看', [group.variants.length])
                : SourceSite.byId(group.first.source).name,
          )
      else
        for (final group in progress.groups)
          for (final drama in group.variants)
            if (drama.source == selected)
              (
                drama,
                [
                  if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
                  if (drama.category.isNotEmpty) drama.category,
                ].join(' · '),
              ),
    ];
    final theme = Theme.of(context);
    Widget railItem(String id, String label, int count) {
      final active = selected == id;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Semantics(
          button: true,
          selected: active,
          label: label,
          child: Material(
            color: active
                ? theme.colorScheme.primaryContainer
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() => _aggSource = id),
              child: ConstrainedBox(
                // 单行站源名也要够单手点按高度。
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: active
                                ? FontWeight.w600
                                : FontWeight.w600,
                            color: active
                                ? theme.colorScheme.onPrimaryContainer
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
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

    return Row(
      key: ValueKey(('agg', _submitted)),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 104,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              8,
              8,
              4,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              railItem('', tr('全部'), progress.groups.length),
              for (final id in sources)
                railItem(id, SourceSite.byId(id).name, counts[id]!),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth < 340
                  ? 2
                  : constraints.maxWidth < 560
                  ? 3
                  // PC 超宽屏不把海报拉成巨幅：列数随宽增长封顶卡宽。
                  : (constraints.maxWidth / 170).floor().clamp(3, 12);
              final tileWidth =
                  (constraints.maxWidth - 20 - (columns - 1) * 10) / columns;
              return ListenableBuilder(
                listenable: widget.store,
                builder: (context, _) => GridView.builder(
                  key: ValueKey(('agg-grid', selected)),
                  // body 底部不避虚拟键：末行留出安全区不被遮。
                  padding: EdgeInsets.fromLTRB(
                    8,
                    8,
                    12,
                    24 + MediaQuery.paddingOf(context).bottom,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 18,
                    mainAxisExtent: DramaTile.extentFor(context, tileWidth),
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final (drama, subtitle) = items[index];
                    return DramaTile(
                      key: ValueKey('${drama.source}-${drama.id}'),
                      drama: drama,
                      subtitle: subtitle,
                      showScore: drama.score.isNotEmpty,
                      watched: widget.store.watched(drama.id) != null,
                      followed: widget.store.isFavorite(drama.id),
                      onFollow: () => quickFollow(context, widget.store, drama),
                      onTap: () => _open(drama),
                      onMore: () => quickFollow(context, widget.store, drama),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _suggestionTitle(BuildContext context, String item) {
    final ranges = suggestionHighlightRanges(item, _controller.text);
    if (ranges.isEmpty) return Text(item);
    final highlight = TextStyle(
      color: Theme.of(context).colorScheme.primary,
      fontWeight: FontWeight.w800,
    );
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final (start, end) in ranges) {
      if (start > cursor)
        spans.add(TextSpan(text: item.substring(cursor, start)));
      spans.add(TextSpan(text: item.substring(start, end), style: highlight));
      cursor = end;
    }
    if (cursor < item.length) spans.add(TextSpan(text: item.substring(cursor)));
    return Text.rich(TextSpan(children: spans));
  }

  Widget _body(BuildContext context) {
    if (_aggregate &&
        _submitted.isNotEmpty &&
        _controller.text.trim() == _submitted) {
      return Column(
        children: [
          _modeChips(context),
          Expanded(child: _aggregateBody(context)),
        ],
      );
    }
    final television = AppScope.of(context).television;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return ListView(
        key: const ValueKey('suggest'),
        padding: television
            ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
            : EdgeInsets.fromLTRB(
                0,
                8,
                0,
                8 + MediaQuery.paddingOf(context).bottom,
              ),
        children: [
          for (final (index, item) in _suggestions.indexed)
            EnterOnce(
              key: ValueKey(index),
              id: item,
              played: _shownSuggestions,
              index: index,
              child: TileFocus(
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  leading: const Icon(Icons.search_rounded),
                  title: _suggestionTitle(context, item),
                  onTap: () => _submit(item),
                ),
              ),
            ),
        ],
      );
    }
    final results = _results;
    if (results == null) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    }
    // 本站结果页（加载/空/错/结果）保留模式胶囊，可切回聚合搜索。
    Widget withChips(Widget child) => Column(
      children: [
        _modeChips(context),
        Expanded(child: child),
      ],
    );
    if (results.items.isEmpty) {
      if (results.loading) {
        return withChips(
          StatusView.loading(key: ValueKey('loading'), title: tr('正在搜索')),
        );
      }
      if (results.error.isNotEmpty) {
        return withChips(
          StatusView(
            key: const ValueKey('error'),
            title: tr('搜索失败'),
            message: results.error,
            icon: Icons.cloud_off_rounded,
            action: tr('重试'),
            onAction: () => results.reload(),
            // TV 带词进来搜索失败时焦点原本悬空（只有 scope），
            // 落到重试键才有可见落点；已有键盘/输入框焦点时
            // autofocus 不抢。
            autofocus: television,
          ),
        );
      }
      return withChips(
        _emptyWithHot(
          context,
          StatusView(
            key: const ValueKey('empty'),
            title: tr('没有找到「{0}」', [_submitted]),
            message: tr('换个关键词试试'),
            icon: Icons.search_off_rounded,
          ),
        ),
      );
    }
    final inset = television
        ? televisionInset
        : AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return withChips(
      ListenableBuilder(
        key: ValueKey(('results', _submitted)),
        listenable: widget.store,
        builder: (context, _) => AutoLoadMore(
          feed: results,
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  television ? 16 : 8,
                  inset,
                  0,
                ),
                sliver: DramaSliverGrid(
                  items: results.items,
                  watchedOf: (drama) => widget.store.watched(drama.id) != null,
                  followedOf: (drama) => widget.store.isFavorite(drama.id),
                  autofocus: television,
                  // 首行上键回搜索框，首列左键停住，
                  // 不落几何遍历乱跳。
                  onUpEdge: () => revealFocus(_focus),
                  onLeftEdge: () => revealFocus(_focus),
                  onDownEdge: (index) => _footerDown(results, index),
                  focusHandle: _gridFocusHandle,
                  onOpen: _open,
                  onMore: (drama) => quickFollow(context, widget.store, drama),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  8,
                  inset,
                  television ? 27 : 16 + MediaQuery.paddingOf(context).bottom,
                ),
                sliver: SliverToBoxAdapter(
                  child: FeedFooter(
                    feed: results,
                    retryFocusNode: _footerRetryFocus,
                    onRetryUp: () =>
                        _gridFocusHandle.focusIndex(_footerReturnIndex),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return FadeSwitcher(child: _recentContent(context, recent));
    },
  );

  /// 热搜区：真有热搜词才渲染，点击直接搜索。
  Widget _hotSection(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('热搜'),
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (index, word) in _hotWords.indexed)
              FocusRing(
                radius: 8,
                child: ActionChip(
                  // TV 无结果时给首个热搜词一个可见落点；
                  // 初始进搜索页时键盘/输入框已占焦点，
                  // autofocus 不抢，不会把落点从键盘偷走。
                  autofocus: television && index == 0,
                  avatar: const Icon(Icons.trending_up_rounded, size: 16),
                  label: Text(word),
                  onPressed: () => _submit(word),
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// 无结果空态下挂热搜词（有才挂），换个词不用退回上一页。
  Widget _emptyWithHot(BuildContext context, Widget status) {
    if (_hotWords.isEmpty) return status;
    final television = AppScope.of(context).television;
    return Column(
      children: [
        Expanded(child: status),
        Padding(
          padding: television
              ? const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  27,
                )
              : EdgeInsets.fromLTRB(
                  16,
                  0,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
          child: _hotSection(context),
        ),
      ],
    );
  }

  Widget _recentContent(BuildContext context, List<String> recent) {
    if (recent.isEmpty && _hotWords.isEmpty) {
      return Column(
        children: [
          _modeChips(context),
          Expanded(
            child: StatusView(
              key: const ValueKey('empty'),
              title: _aggregate
                  ? tr('聚合搜索全部站源')
                  : tr('在 {0} 中搜索', [widget.source.name]),
              message: tr('输入剧名或关键词'),
              icon: Icons.search_rounded,
            ),
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    return ListView(
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : EdgeInsets.fromLTRB(
              16,
              8,
              16,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
      children: [
        _modeChips(context),
        if (recent.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('最近搜索'),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton(
                  onPressed: () => widget.store
                      .clearRecentSearches()
                      .catchError((Object _) {}),
                  child: Text(tr('清空')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          AnimatedSize(
            duration: Motion.of(context, Motion.medium),
            curve: Motion.enter,
            alignment: Alignment.topLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final query in recent)
                  _RecentChip(
                    query: query,
                    onTap: () => _submit(query),
                    onForget: () => _forget(query),
                  ),
              ],
            ),
          ),
        ],
        if (_hotWords.isNotEmpty) ...[
          if (recent.isNotEmpty) const SizedBox(height: 24),
          _hotSection(context),
        ],
      ],
    );
  }
}

/// 最近搜索词胶囊：点词搜索，点右侧 × 删除该词（不用再靠
/// 长按/右键猜）；长按/右键删除保留。× 是独立可聚焦钮，
/// TV 遥控方向键能落上去确认删除。
class _RecentChip extends StatelessWidget {
  const _RecentChip({
    required this.query,
    required this.onTap,
    required this.onForget,
  });
  final String query;
  final VoidCallback onTap;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPress: onForget,
      onSecondaryTap: onForget,
      child: Material(
        color: colors.surfaceContainerLow,
        shape: StadiumBorder(side: BorderSide(color: colors.outlineVariant)),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FocusRing(
              radius: 999,
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      const Icon(Icons.history_rounded, size: 16),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          query,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            FocusRing(
              radius: 999,
              child: IconButton(
                tooltip: tr('删除「{0}」', [query]),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                iconSize: 16,
                onPressed: onForget,
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
