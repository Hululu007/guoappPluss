import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';

/// 排行榜：站源榜单（红果总热播/真人/漫剧/AI 剧等）胶囊切换，
/// 名次大字 + 海报 + 题材 + 热度；无榜单的站源用目录热度排序兜底。
/// 两个主题共用此页，入口在发现页顶栏与首页热门剧标题。
class RankingsPage extends StatefulWidget {
  const RankingsPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<RankingsPage> createState() => _RankingsPageState();
}

class _RankingsPageState extends State<RankingsPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  List<RankingBoard> _boards = const [];
  int _boardIndex = 0;
  final _pages = <String, RankingPage>{};
  final _boardErrors = <String, String>{};
  final _loadingBoards = <String>{};
  List<Drama> _fallback = const [];

  final _scroll = ScrollController();

  AppRepository get _repository => AppScope.of(context).repository;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _scroll.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_boards.isEmpty) return;
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels < _scroll.position.maxScrollExtent - 600) {
      return;
    }
    unawaited(_loadBoard(_boards[_boardIndex], more: true));
  }

  Future<void> _load({bool force = false}) async {
    // 防重入：连点刷新不叠发请求，后到结果也不覆盖先到。
    if (_busy) return;
    _busy = true;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final source = widget.store.source;
      final boards = (await _repository.rankingBoards())
          .where((board) => board.source == source)
          .toList();
      var fallback = const <Drama>[];
      if (boards.isNotEmpty) {
        // 各榜单首屏并行拉，切换胶囊不用再等。
        String? failure;
        final results = await Future.wait([
          for (final board in boards)
            _repository
                .rankings(board, force: force)
                .then<RankingPage?>(
                  (page) => page,
                  onError: (Object error) {
                    failure ??= '$error';
                    _boardErrors[board.id] = '$error';
                    return null;
                  },
                ),
        ]);
        var succeeded = 0;
        for (var i = 0; i < boards.length; i++) {
          final page = results[i];
          if (page == null) continue;
          succeeded++;
          _pages[boards[i].id] = page;
          _boardErrors.remove(boards[i].id);
        }
        // 全部榜单都拉失败是失败、不是「榜单还没有内容」。
        if (succeeded == 0 && failure != null) {
          throw AppFailure(failure!);
        }
      }
      if (boards.isEmpty && source.isNotEmpty) {
        // 无榜单站源：推荐/目录按热度排序兜底。
        final site = SourceSite.byId(source);
        final page = site.recommends
            ? await _repository.recommendations(
                source,
                'find_drama',
                force: force,
              )
            : await _repository.catalog(source, force: force);
        fallback = [...page.items]
          ..sort((a, b) => heatValue(b).compareTo(heatValue(a)));
      }
      if (!mounted) return;
      setState(() {
        _boards = boards;
        _boardIndex = _boardIndex.clamp(
          0,
          boards.isEmpty ? 0 : boards.length - 1,
        );
        _fallback = fallback;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _loadBoard(
    RankingBoard board, {
    bool more = false,
    bool force = false,
  }) async {
    final current = _pages[board.id];
    if (more && (current == null || !current.hasMore)) return;
    if (!_loadingBoards.add(board.id)) return;
    try {
      final page = await _repository.rankings(
        board,
        page: more ? (current?.page ?? 1) + 1 : 1,
        force: force,
      );
      if (!mounted) return;
      setState(() {
        _boardErrors.remove(board.id);
        _pages[board.id] = more && current != null
            ? RankingPage(
                items: [...current.items, ...page.items],
                page: page.page,
                hasMore: page.hasMore,
                warning: page.warning,
                updatedText: page.updatedText,
                stale: page.stale,
              )
            : page;
      });
    } catch (error) {
      if (mounted && !more) {
        // 记下单榜错误：正文区显示失败+重试，不伪装空榜单；
        // 已有缓存内容时仍展示内容，只弹提示。
        setState(() => _boardErrors[board.id] = '$error');
        if (current != null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$error')));
        }
      }
    } finally {
      _loadingBoards.remove(board.id);
    }
  }

  void _open(Drama drama, {bool autoplay = false}) => openPage(
    context,
    (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
  );

  @override
  Widget build(BuildContext context) {
    final inset = V3.pageInset(AppScope.formFactorOf(context));
    return Scaffold(
      backgroundColor: V3.bgPrimary,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
              child: Row(
                children: [
                  _CircleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: tr('返回'),
                    // TV 从左栏进来要有初始焦点，否则遥控第一下无落点。
                    autofocus: AppScope.of(context).television,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      tr('排行榜'),
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _CircleButton(
                    icon: Icons.refresh_rounded,
                    tooltip: tr('刷新'),
                    onTap: _busy ? null : () => unawaited(_load(force: true)),
                  ),
                ],
              ),
            ),
            Expanded(child: _body(inset)),
          ],
        ),
      ),
    );
  }

  Widget _body(double inset) {
    if (_loading) return StatusView.loading();
    if (_error case final error?) {
      return StatusView(
        title: tr('榜单加载失败'),
        message: error,
        icon: Icons.leaderboard_outlined,
        action: tr('重试'),
        onAction: () => unawaited(_load(force: true)),
      );
    }
    return _rankingBody(inset);
  }

  Widget _rankingBody(double inset) {
    final items = _boards.isEmpty
        ? [
            for (var i = 0; i < _fallback.length; i++)
              RankingItem(i + 1, _fallback[i]),
          ]
        : _pages[_boards[_boardIndex].id]?.items ?? const <RankingItem>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_boards.isNotEmpty)
          SizedBox(
            height: V3.chipRowHeight + 16,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 4),
              itemCount: _boards.length,
              separatorBuilder: (_, _) => const SizedBox(width: V3.chipGap),
              itemBuilder: (context, i) => _BoardChip(
                label: _boards[i].name,
                selected: i == _boardIndex,
                onTap: () {
                  setState(() => _boardIndex = i);
                  if (!_pages.containsKey(_boards[i].id)) {
                    unawaited(_loadBoard(_boards[i]));
                  }
                },
              ),
            ),
          )
        else
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
            child: Text(
              tr('当前站源没有榜单，按热度排序'),
              style: const TextStyle(color: V3.textTertiary, fontSize: 12),
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? _boards.isNotEmpty &&
                        _boardErrors[_boards[_boardIndex].id] != null
                    ? StatusView(
                        title: tr('榜单加载失败'),
                        message: _boardErrors[_boards[_boardIndex].id],
                        icon: Icons.leaderboard_outlined,
                        action: tr('重试'),
                        autofocus: AppScope.of(context).television,
                        onAction: () => unawaited(
                          _loadBoard(_boards[_boardIndex], force: true),
                        ),
                      )
                    : StatusView(
                        title: tr('这个榜单还没有内容'),
                        icon: Icons.leaderboard_outlined,
                      )
              : RefreshIndicator(
                  color: Colors.white,
                  backgroundColor: V3.bgCard,
                  onRefresh: () => _load(force: true),
                  child: ListView.builder(
                    controller: _scroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(inset, 10, inset, 32),
                    itemCount: items.length,
                    itemBuilder: (context, i) => _RankRow(
                      item: items[i],
                      repository: _repository,
                      onTap: () => _open(items[i].drama),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.autofocus = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: V3.glassCard,
      shape: const CircleBorder(side: BorderSide(color: V3.glassCardBorder)),
      child: InkWell(
        customBorder: const CircleBorder(),
        autofocus: autofocus,
        onTap: onTap,
        child: SizedBox(
          width: V3.headerCircleSize,
          height: V3.headerCircleSize,
          child: Icon(
            icon,
            color: onTap == null ? V3.textSecondary : V3.textPrimary,
            size: 18,
          ),
        ),
      ),
    ),
  );
}

class _BoardChip extends StatelessWidget {
  const _BoardChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? V3.pillWhite : V3.glassCard,
    borderRadius: BorderRadius.circular(V3.radiusPill),
    child: InkWell(
      borderRadius: BorderRadius.circular(V3.radiusPill),
      onTap: onTap,
      child: Container(
        height: V3.chipHeight,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingH),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(V3.radiusPill),
          border: Border.all(
            color: selected ? V3.pillWhite : V3.glassCardBorder,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? V3.onPillWhite : V3.textSecondary,
            fontSize: V3.fontChip,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

class _RankRow extends StatelessWidget {
  const _RankRow({
    required this.item,
    required this.repository,
    required this.onTap,
  });
  final RankingItem item;
  final AppRepository repository;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final drama = item.drama;
    final metric = item.metric.isNotEmpty
        ? item.metric
        : drama.heat.isNotEmpty
        ? tr('{0}热度', [drama.heat])
        : drama.views;
    final rankColor = switch (item.rank) {
      1 => const Color(0xFFF5C544),
      2 => const Color(0xFFD8DCE2),
      3 => const Color(0xFFE08A4C),
      _ => V3.textTertiary,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(V3.radiusCard),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            SizedBox(
              width: 52,
              child: Text(
                '${item.rank}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: rankColor,
                  fontSize: item.rank <= 3 ? 34 : 26,
                  fontWeight: FontWeight.w900,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(V3.radiusPoster),
              child: SizedBox(
                width: 76,
                height: 104,
                child: CoverImage(
                  drama: drama,
                  repository: repository,
                  placeholder: const ColoredBox(color: V3.bgCard),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.textPrimary,
                      fontSize: V3.fontCardTitle,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                  if (drama.category.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      drama.category,
                      style: const TextStyle(
                        color: V3.textTertiary,
                        fontSize: V3.fontCardSub,
                      ),
                    ),
                  ],
                  if (metric.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      metric,
                      style: const TextStyle(
                        color: V3.rating,
                        fontSize: V3.fontCardSub,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
