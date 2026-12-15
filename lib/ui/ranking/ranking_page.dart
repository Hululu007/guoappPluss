import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../follow_notifications.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../../reserve/reservation_book.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

/// 排行榜：两级分组胶囊（内容组 全部/真人/漫剧/AI × 榜单
/// 推荐/热播/臻果/预约/新剧/热搜/追更/必看/收藏，站源真实
/// 声明的才显示）+ 口径行（榜单说明与接口更新文案）+ 名次行
/// （封面集数角标、指标原文）。只拉当前榜，切换才加载，不再
/// 一次并行拉全部榜单。当前站源没有真实榜单时入口直接隐藏
/// （见 source_features.dart），不拿目录热度冒充排行榜。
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

  List<RankingGroup> _groups = const [];
  int _groupIndex = 0;
  String? _boardId;
  final _pages = <String, RankingPage>{};
  final _boardErrors = <String, String>{};
  final _loadingBoards = <String>{};

  final _scroll = ScrollController();

  AppRepository get _repository => AppScope.of(context).repository;

  RankingGroup? get _group =>
      _groups.isEmpty
      ? null
      : _groups[_groupIndex.clamp(0, _groups.length - 1)];

  RankingBoard? get _board {
    final group = _group;
    if (group == null || group.boards.isEmpty) return null;
    for (final board in group.boards) {
      if (board.id == _boardId) return board;
    }
    return group.boards.first;
  }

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
    final board = _board;
    if (board == null || !_scroll.hasClients) return;
    if (_scroll.position.pixels < _scroll.position.maxScrollExtent - 600) {
      return;
    }
    unawaited(_loadBoard(board, more: true));
  }

  Future<void> _load({bool force = false}) async {
    // 防重入：连点刷新不叠发请求。刷新时有旧榜单就保留展示，
    // 只显示刷新指示，失败弹提示，绝不整屏盖掉旧数据。
    if (_busy) return;
    _busy = true;
    final hadBoards = _groups.isNotEmpty;
    setState(() {
      _loading = !hadBoards;
      _error = null;
    });
    try {
      final source = widget.store.source;
      final boards = (await _repository.rankingBoards())
          .where((board) => board.source == source)
          .toList();
      if (!mounted) return;
      final groups = groupRankingBoards(boards);
      if (groups.isEmpty && _groups.isNotEmpty) {
        // 空成功不覆盖旧榜单胶囊（与日历同口径）。
        setState(() => _loading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
        return;
      }
      setState(() {
        _groups = groups;
        _groupIndex = _groupIndex.clamp(
          0,
          groups.isEmpty ? 0 : groups.length - 1,
        );
        _loading = false;
      });
      final board = _board;
      if (board != null) {
        await _loadBoard(board, force: force);
      }
    } catch (error) {
      if (!mounted) return;
      if (_groups.isNotEmpty) {
        // 刷新失败保留旧榜单与胶囊，只提示。
        setState(() => _loading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
      } else {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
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
    if (mounted) setState(() {});
    try {
      final page = await _repository.rankings(
        board,
        page: more ? (current?.page ?? 1) + 1 : 1,
        force: force,
      );
      if (!mounted) return;
      final keptEmpty =
          page.items.isEmpty && current != null && current.items.isNotEmpty;
      setState(() {
        _boardErrors.remove(board.id);
        _pages[board.id] = mergeRankingPage(current, page, more: more);
      });
      if (keptEmpty && !more) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
      }
    } catch (error) {
      if (mounted && !more) {
        // 记下单榜错误：无缓存时正文区显示失败+重试，不伪装
        // 空榜单；已有内容时保留内容，只弹提示。
        setState(() => _boardErrors[board.id] = '$error');
        if (current != null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
        }
      }
    } finally {
      _loadingBoards.remove(board.id);
      if (mounted) setState(() {});
    }
  }

  void _selectGroup(int index) {
    final currentName = _board?.name;
    setState(() {
      _groupIndex = index;
      // 切内容组尽量停在同名榜单（如各组热播榜），没有则第一榜。
      final boards = _groups[index].boards;
      _boardId = boards
          .where((board) => board.name == currentName)
          .firstOrNull
          ?.id;
    });
    final board = _board;
    if (board != null && !_pages.containsKey(board.id)) {
      unawaited(_loadBoard(board));
    }
  }

  void _selectBoard(RankingBoard board) {
    setState(() => _boardId = board.id);
    if (!_pages.containsKey(board.id)) {
      unawaited(_loadBoard(board));
    }
  }

  void _open(Drama drama) => openPage(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  ReservationBook get _book => ReservationBook(
    widget.store.preferences,
    profileId: widget.store.profile.id,
  );

  /// 预约榜行：未上线剧不进详情报错，直接走本机预约+追剧提醒，
  /// 与新剧日历/预约页同一套账本。
  Future<void> _reserve(Drama drama) async {
    final store = widget.store;
    if (store.isIncognito(drama.source)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('无痕模式下不保存预约，关闭无痕后再预约'))),
      );
      return;
    }
    if (_book.isReserved(drama.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('已预约「{0}」，上线后会提醒你', [drama.title]))),
      );
      return;
    }
    await _book.reserve(
      drama,
      expectedDate: DateTime.tryParse(drama.onlineDate),
    );
    await FollowNotifier.syncReservations(store, requestPermission: true);
    if (!store.isFavorite(drama.id)) {
      await store.toggleFavorite(drama).catchError((Object _) {});
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('已预约「{0}」，上线后会提醒你', [drama.title]))),
    );
  }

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
                        fontSize: V3.fontRailTitle,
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
            if (_busy && _groups.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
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

  /// 口径行：榜单说明 + 接口更新文案原文，一行不重复
  /// （更新文案已含口径时只显示更新文案）；stale/warning
  /// 单独一行提示，不与口径混排。
  Widget _basisLine(RankingBoard board, RankingPage? page, double inset) {
    final description = board.description.trim();
    final updated = page?.updatedText.trim() ?? '';
    final basis = updated.isEmpty
        ? description
        : description.isEmpty || updated.contains(description)
        ? updated
        : '$updated · $description';
    final warning = page == null
        ? ''
        : page.warning.isNotEmpty
        ? page.warning
        : page.stale
        ? tr('榜单刷新失败，显示上次取得的榜单')
        : '';
    if (basis.isEmpty && warning.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 2, inset, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (basis.isNotEmpty)
            Text(
              basis,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: V3.textTertiary,
                fontSize: V3.fontCardSub,
              ),
            ),
          if (warning.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: V3.warning,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    warning,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.warning,
                      fontSize: V3.fontCardSub,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _chipRow(
    double inset, {
    required List<String> labels,
    required int selected,
    required ValueChanged<int> onTap,
    bool strong = false,
  }) {
    final television = AppScope.of(context).television;
    return SizedBox(
      height: (television ? V3.chipRowHeightTv : V3.chipRowHeight) + 12,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 10, inset, 2),
        itemCount: labels.length,
        separatorBuilder: (_, _) => const SizedBox(width: V3.chipGap),
        itemBuilder: (context, i) => FocusRing(
          radius: V3.radiusPill,
          child: _BoardChip(
            label: labels[i],
            selected: i == selected,
            strong: strong,
            television: television,
            onTap: () => onTap(i),
          ),
        ),
      ),
    );
  }

  Widget _rankingBody(double inset) {
    final group = _group;
    final board = _board;
    if (group == null || board == null) {
      return StatusView(
        title: tr('当前站源没有排行榜'),
        message: tr('换个有榜单的站源再看'),
        icon: Icons.leaderboard_outlined,
      );
    }
    final page = _pages[board.id];
    final items = page?.items ?? const <RankingItem>[];
    final boardIndex = group.boards.indexWhere((b) => b.id == board.id);
    final showGroups = _groups.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showGroups)
          _chipRow(
            inset,
            labels: [for (final g in _groups) g.name],
            selected: _groupIndex,
            strong: true,
            onTap: _selectGroup,
          ),
        _chipRow(
          inset,
          labels: [for (final b in group.boards) b.name],
          selected: boardIndex < 0 ? 0 : boardIndex,
          onTap: (i) => _selectBoard(group.boards[i]),
        ),
        _basisLine(board, page, inset),
        Expanded(
          child: items.isEmpty
              ? _loadingBoards.contains(board.id)
                    ? StatusView.loading()
                    : _boardErrors[board.id] != null
                    ? StatusView(
                        title: tr('榜单加载失败'),
                        message: _boardErrors[board.id],
                        icon: Icons.leaderboard_outlined,
                        action: tr('重试'),
                        autofocus: AppScope.of(context).television,
                        onAction: () =>
                            unawaited(_loadBoard(board, force: true)),
                      )
                    : StatusView(
                        title: tr('这个榜单还没有内容'),
                        icon: Icons.leaderboard_outlined,
                      )
              : RefreshIndicator(
                  color: Colors.white,
                  backgroundColor: V3.bgCard,
                  onRefresh: () => _loadBoard(board, force: true),
                  child: ListView.builder(
                    controller: _scroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(inset, 6, inset, 32),
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final item = items[i];
                      final upcoming = item.isUpcoming || board.isSubscribe;
                      return _RankRow(
                        item: item,
                        repository: _repository,
                        television: AppScope.of(context).television,
                        upcoming: upcoming,
                        reserved: upcoming && _book.isReserved(item.drama.id),
                        onTap: () => upcoming
                            ? unawaited(_reserve(item.drama))
                            : _open(item.drama),
                        onReserve: upcoming
                            ? () => unawaited(_reserve(item.drama))
                            : null,
                      );
                    },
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
      color: V3.circleButton,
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
    this.strong = false,
    this.television = false,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// 第一排内容组字重更强，与第二排榜单分层，选中态同款白胶囊。
  final bool strong;
  final bool television;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? V3.pillWhite : V3.glassCard,
    borderRadius: BorderRadius.circular(V3.radiusPill),
    child: InkWell(
      borderRadius: BorderRadius.circular(V3.radiusPill),
      onTap: onTap,
      child: Container(
        height: television ? V3.chipHeightTv : V3.chipHeight,
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(
          horizontal: television ? V3.chipPaddingHTv : V3.chipPaddingH,
        ),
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
            fontSize: television ? V3.fontChipTv : V3.fontChip,
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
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
    this.television = false,
    this.upcoming = false,
    this.reserved = false,
    this.onReserve,
  });
  final RankingItem item;
  final AppRepository repository;
  final bool television;
  final VoidCallback onTap;
  final bool upcoming;
  final bool reserved;
  final VoidCallback? onReserve;

  /// 指标按口径着色，文案始终接口原文。
  Color get _metricColor => switch (item.metricType) {
    'score' => V3.rating,
    'expect' => V3.metricExpect,
    'share' || 'collect' || 'like' => V3.metricSocial,
    _ => V3.rating,
  };

  @override
  Widget build(BuildContext context) {
    final drama = item.drama;
    final metric = item.metric.isNotEmpty
        ? item.metric
        : drama.heat.isNotEmpty
        ? tr('{0}热度', [drama.heat])
        : drama.views;
    final rankColor = switch (item.rank) {
      1 => V3.rankGold,
      2 => V3.rankSilver,
      3 => V3.rankBronze,
      _ => V3.textTertiary,
    };
    // 集数角标只显可信集数（displayEpisodes 滤掉 1000 这类
    // 占位值），预约榜未上线无集数不显，宁缺勿假。
    final episodes = drama.displayEpisodes;
    return FocusRing(
      radius: V3.radiusCard,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(V3.radiusCard),
        focusColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: television ? 64 : 52,
                child: Text(
                  '${item.rank}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: rankColor,
                    fontSize: item.rank <= 3
                        ? (television ? 40 : 34)
                        : (television ? 30 : 26),
                    fontWeight: FontWeight.w900,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(V3.radiusPoster),
                    child: SizedBox(
                      width: television ? 96 : 76,
                      height: television ? 128 : 104,
                      child: CoverImage(
                        drama: drama,
                        repository: repository,
                        placeholder: const ColoredBox(color: V3.bgCard),
                      ),
                    ),
                  ),
                  if (episodes > 0)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(V3.radiusBadge),
                        ),
                        child: Text(
                          tr('共 {0} 集', [episodes]),
                          style: const TextStyle(
                            fontSize: V3.fontBadge,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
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
                      style: TextStyle(
                        color: V3.textPrimary,
                        fontSize: television ? 18 : V3.fontCardTitle,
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
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _metricColor,
                          fontSize: V3.fontCardSub,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (upcoming) ...[
                const SizedBox(width: 12),
                FilledButton.icon(
                  icon: Icon(
                    reserved
                        ? Icons.event_available_rounded
                        : Icons.event_outlined,
                    size: 18,
                  ),
                  label: Text(reserved ? tr('已预约') : tr('预约')),
                  onPressed: reserved ? null : onReserve,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
