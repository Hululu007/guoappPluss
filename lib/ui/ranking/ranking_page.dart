import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_calendar.dart';
import '../../ranking_models.dart';
import '../../reserve/reservation_book.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../theme/glass_surface.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';

/// 排行榜 + 追剧日历（参考短剧之家截图，数据全真实）：
/// - 排行榜：站源榜单（红果总热播/真人/漫剧/AI 剧等）胶囊切换，
///   名次大字 + 海报 + 题材 + 热度；无榜单的站源用目录热度排序兜底。
/// - 追剧日历：上新日历（周历条 + 当日上新卡，日期来自 onlineDate
///   与预约预计日期）/ 新剧推荐（近 30 天上新网格）。
/// 两个主题共用此页，入口在发现页顶栏与首页热门剧标题。
class RankingCalendarPage extends StatefulWidget {
  const RankingCalendarPage({
    super.key,
    required this.store,
    this.calendar = false,
  });
  final LocalStore store;

  /// true 时直接打开追剧日历页签。
  final bool calendar;

  @override
  State<RankingCalendarPage> createState() => _RankingCalendarPageState();
}

class _RankingCalendarPageState extends State<RankingCalendarPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  late bool _calendar = widget.calendar;
  bool _calendarGrid = false;

  List<RankingBoard> _boards = const [];
  int _boardIndex = 0;
  final _pages = <String, RankingPage>{};
  final _loadingBoards = <String>{};
  List<Drama> _fallback = const [];

  /// 日历素材：各榜单首屏 + 推荐/目录 + 追剧 + 预约，合并去重。
  List<Drama> _pool = const [];
  late DateTime _selectedDay = dayOnly(DateTime.now());
  final _scroll = ScrollController();

  AppRepository get _repository => AppScope.of(context).repository;
  ReservationBook get _book => ReservationBook(
    widget.store.preferences,
    profileId: widget.store.profile.id,
  );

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
    if (_calendar || _boards.isEmpty) return;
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
      final pool = <String, Drama>{};
      void addAll(Iterable<Drama> dramas) {
        for (final drama in dramas) {
          final key = '${drama.source}|${drama.id}';
          pool[key] = pool[key]?.merge(drama) ?? drama;
        }
      }

      addAll(widget.store.favorites);
      addAll(_book.active.map((item) => item.drama));
      var fallback = const <Drama>[];
      if (boards.isNotEmpty) {
        // 各榜单首屏并行拉：排行榜展示 + 日历素材共用。
        final results = await Future.wait([
          for (final board in boards)
            _repository
                .rankings(board, force: force)
                .then<RankingPage?>((page) => page, onError: (_) => null),
        ]);
        for (var i = 0; i < boards.length; i++) {
          final page = results[i];
          if (page == null) continue;
          _pages[boards[i].id] = page;
          addAll(page.items.map((item) => item.drama));
        }
      }
      if (source.isNotEmpty) {
        // 推荐/目录补日历素材；无榜单站源同时作热度榜兜底。
        try {
          final site = SourceSite.byId(source);
          final page = site.recommends
              ? await _repository.recommendations(
                  source,
                  'find_drama',
                  force: force,
                )
              : await _repository.catalog(source, force: force);
          addAll(page.items);
          fallback = [...page.items]
            ..sort((a, b) => heatValue(b).compareTo(heatValue(a)));
        } catch (_) {
          if (boards.isEmpty) rethrow;
        }
      }
      if (!mounted) return;
      setState(() {
        _boards = boards;
        _boardIndex = _boardIndex.clamp(
          0,
          boards.isEmpty ? 0 : boards.length - 1,
        );
        _fallback = fallback;
        _pool = pool.values.toList();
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

  Future<void> _loadBoard(RankingBoard board, {bool more = false}) async {
    final current = _pages[board.id];
    if (more && (current == null || !current.hasMore)) return;
    if (!_loadingBoards.add(board.id)) return;
    try {
      final page = await _repository.rankings(
        board,
        page: more ? (current?.page ?? 1) + 1 : 1,
      );
      if (!mounted) return;
      setState(() {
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
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      _loadingBoards.remove(board.id);
    }
  }

  void _open(Drama drama, {bool autoplay = false}) => openPage(
    context,
    (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
  );

  final _reserveBusy = <String>{};

  Future<void> _toggleReserve(CalendarEntry entry) async {
    // 连点时第二次点击读到的还是旧预约状态，会重复预约/取消；
    // 同一部剧的预约切换串行化，失败也要有提示而不是无声吞掉。
    if (!_reserveBusy.add(entry.drama.id)) return;
    try {
      final book = _book;
      if (book.isReserved(entry.drama.id)) {
        await book.cancel(entry.drama.id);
      } else if (widget.store.isIncognito(entry.drama.source)) {
        // 无痕站源不落预约账本，与不新增收藏一致。
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('无痕模式下不保存预约，关闭无痕后再预约'))),
          );
        }
      } else {
        await book.reserve(entry.drama, expectedDate: entry.date);
        if (!widget.store.isFavorite(entry.drama.id)) {
          await widget.store
              .toggleFavorite(entry.drama)
              .catchError((Object _) {});
        }
      }
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      _reserveBusy.remove(entry.drama.id);
      if (mounted) setState(() {});
    }
  }

  Map<DateTime, List<CalendarEntry>> get _calendarEntries {
    final entries = <CalendarEntry>[
      for (final drama in _pool)
        if (parseOnlineDate(drama.onlineDate) case final date?)
          CalendarEntry(drama, date),
      for (final item in _book.active)
        if (item.expectedDate case final date?)
          CalendarEntry(item.drama, date, reserved: true),
    ];
    return groupCalendarEntries(entries);
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.sizeOf(context).width > 900 ? 48.0 : 16.0;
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
                      _calendar ? tr('追剧日历') : tr('排行榜'),
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: 26,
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
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
              child: _Segment(
                labels: [tr('排行榜'), tr('追剧日历')],
                index: _calendar ? 1 : 0,
                onChanged: (i) => setState(() => _calendar = i == 1),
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
    return _calendar ? _calendarBody(inset) : _rankingBody(inset);
  }

  // ---- 排行榜 ----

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
            height: 56,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(inset, 14, inset, 4),
              itemCount: _boards.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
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
              style: const TextStyle(color: V3.textTertiary, fontSize: 13),
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? StatusView(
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

  // ---- 追剧日历 ----

  Widget _calendarBody(double inset) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
          child: _Segment(
            labels: [tr('上新日历'), tr('新剧推荐')],
            index: _calendarGrid ? 1 : 0,
            onChanged: (i) => setState(() => _calendarGrid = i == 1),
          ),
        ),
        Expanded(child: _calendarGrid ? _newGrid(inset) : _calendarList(inset)),
      ],
    );
  }

  Widget _calendarList(double inset) {
    final grouped = _calendarEntries;
    final days = weekDays(DateTime.now());
    final today = dayOnly(DateTime.now());
    final entries = grouped[_selectedDay] ?? const <CalendarEntry>[];
    return ListView(
      padding: EdgeInsets.fromLTRB(inset, 16, inset, 32),
      children: [
        Row(
          children: [
            for (final day in days)
              Expanded(
                child: _DayCell(
                  day: day,
                  selected: day == _selectedDay,
                  hasItems: grouped.containsKey(day),
                  onTap: () => setState(() => _selectedDay = day),
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                _selectedDay == today
                    ? tr('{0}月{1}日 · 今日上新', [
                        _selectedDay.month,
                        _selectedDay.day,
                      ])
                    : tr('{0}月{1}日 · 上新', [
                        _selectedDay.month,
                        _selectedDay.day,
                      ]),
                style: const TextStyle(
                  color: V3.textPrimary,
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Text(
              tr('共 {0} 部', [entries.length]),
              style: const TextStyle(color: V3.textTertiary, fontSize: 14),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: StatusView(
              title: tr('这天没有上新记录'),
              message: tr('只显示站源给出上线日期的剧和你的预约'),
              icon: Icons.calendar_month_outlined,
            ),
          )
        else
          for (final entry in entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: _CalendarCard(
                entry: entry,
                repository: _repository,
                reserved: _book.isReserved(entry.drama.id),
                onTap: () => _open(entry.drama),
                onWatch: () => _open(entry.drama, autoplay: true),
                onReserve: () => unawaited(_toggleReserve(entry)),
              ),
            ),
      ],
    );
  }

  Widget _newGrid(double inset) {
    final items = recentNewDramas(_pool, now: DateTime.now());
    if (items.isEmpty) {
      return StatusView(
        title: tr('还没有新剧记录'),
        message: tr('只显示站源给出上线日期的剧'),
        icon: Icons.new_releases_outlined,
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final columns = width > 1100
        ? 6
        : width > 700
        ? 4
        : 3;
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(inset, 16, inset, 32),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 18,
        crossAxisSpacing: 12,
        childAspectRatio: 0.52,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final drama = items[i];
        final date = parseOnlineDate(drama.onlineDate);
        return InkWell(
          onTap: () => _open(drama),
          borderRadius: BorderRadius.circular(V3.radiusPoster),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(V3.radiusPoster),
                  child: CoverImage(
                    drama: drama,
                    repository: _repository,
                    placeholder: const ColoredBox(color: V3.bgCard),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: V3.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              if (date != null)
                Text(
                  tr('{0}月{1}日上新', [date.month, date.day]),
                  style: const TextStyle(color: V3.rating, fontSize: 12),
                ),
            ],
          ),
        );
      },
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
          width: 44,
          height: 44,
          child: Icon(
            icon,
            color: onTap == null ? V3.textSecondary : V3.textPrimary,
            size: 21,
          ),
        ),
      ),
    ),
  );
}

/// 截图式分段：玻璃底槽 + 选中白胶囊黑字。
class _Segment extends StatelessWidget {
  const _Segment({
    required this.labels,
    required this.index,
    required this.onChanged,
  });
  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: V3.glassCard,
      borderRadius: BorderRadius.circular(V3.radiusPill),
      border: Border.all(color: V3.glassCardBorder),
    ),
    child: Row(
      children: [
        for (var i = 0; i < labels.length; i++)
          Expanded(
            child: Material(
              color: i == index ? V3.pillWhite : Colors.transparent,
              borderRadius: BorderRadius.circular(V3.radiusPill),
              child: InkWell(
                borderRadius: BorderRadius.circular(V3.radiusPill),
                onTap: () => onChanged(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    labels[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: i == index ? V3.onPillWhite : V3.textSecondary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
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
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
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
            fontSize: 15,
            fontWeight: FontWeight.w700,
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
              borderRadius: BorderRadius.circular(12),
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
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                  if (drama.category.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      drama.category,
                      style: const TextStyle(
                        color: V3.textTertiary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                  if (metric.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      metric,
                      style: const TextStyle(
                        color: V3.rating,
                        fontSize: 14,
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

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.selected,
    required this.hasItems,
    required this.onTap,
  });
  final DateTime day;
  final bool selected;
  final bool hasItems;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final week = [
      tr('周一'),
      tr('周二'),
      tr('周三'),
      tr('周四'),
      tr('周五'),
      tr('周六'),
      tr('周日'),
    ][day.weekday - 1];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Material(
        color: selected ? V3.pillWhite : V3.glassCard,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? V3.pillWhite : V3.glassCardBorder,
              ),
            ),
            child: Column(
              children: [
                Text(
                  week,
                  style: TextStyle(
                    color: selected ? V3.onPillWhite : V3.textTertiary,
                    fontSize: 12,
                  ),
                ),
                Text(
                  '${day.day}',
                  style: TextStyle(
                    color: selected ? V3.onPillWhite : V3.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hasItems
                        ? (selected ? V3.onPillWhite : V3.rating)
                        : Colors.transparent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CalendarCard extends StatelessWidget {
  const _CalendarCard({
    required this.entry,
    required this.repository,
    required this.reserved,
    required this.onTap,
    required this.onWatch,
    required this.onReserve,
  });
  final CalendarEntry entry;
  final AppRepository repository;
  final bool reserved;
  final VoidCallback onTap;
  final VoidCallback onWatch;
  final VoidCallback onReserve;

  @override
  Widget build(BuildContext context) {
    final drama = entry.drama;
    final future = dayOnly(entry.date).isAfter(dayOnly(DateTime.now()));
    final badge = reserved
        ? tr('已预约')
        : future
        ? tr('待上线')
        : tr('已上线');
    final time =
        '${entry.date.month.toString().padLeft(2, '0')}-${entry.date.day.toString().padLeft(2, '0')}'
        '${entry.date.hour == 0 && entry.date.minute == 0 ? '' : ' ${entry.date.hour.toString().padLeft(2, '0')}:${entry.date.minute.toString().padLeft(2, '0')}'}';
    return Material(
      color: V3.glassCard,
      borderRadius: BorderRadius.circular(V3.radiusCard),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(V3.radiusCard),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(V3.radiusCard),
            border: Border.all(color: V3.glassCardBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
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
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            drama.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: V3.textPrimary,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF2E4A38),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            badge,
                            style: const TextStyle(
                              color: Color(0xFF8FE3AE),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (drama.category.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        drama.category,
                        style: const TextStyle(
                          color: V3.textTertiary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    if (drama.description.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        drama.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: V3.textTertiary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            time,
                            style: const TextStyle(
                              color: V3.textTertiary,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        if (future)
                          _PillButton(
                            label: reserved ? tr('已预约') : tr('预约'),
                            icon: reserved
                                ? Icons.check_rounded
                                : Icons.notifications_none_rounded,
                            filled: !reserved,
                            onTap: onReserve,
                          )
                        else
                          _PillButton(
                            label: tr('观看'),
                            icon: Icons.play_arrow_rounded,
                            filled: true,
                            onTap: onWatch,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.label,
    required this.icon,
    required this.filled,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final bool filled;
  final VoidCallback onTap;

  @override
  // 列表行内小胶囊：半透明填充+细描边模拟毛玻璃，不挂实时模糊。
  Widget build(BuildContext context) => Material(
    color: filled
        ? GlassButtonTokens.primaryFill(Brightness.dark)
        : V3.glassCard,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(999),
      side: BorderSide(
        color: filled
            ? GlassButtonTokens.primaryBorder(Brightness.dark)
            : V3.glassCardBorder,
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 17,
              color: filled
                  ? GlassButtonTokens.primaryForeground(Brightness.dark)
                  : V3.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: filled
                    ? GlassButtonTokens.primaryForeground(Brightness.dark)
                    : V3.textSecondary,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
