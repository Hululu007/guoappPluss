import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../follow_notifications.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../../reserve/reservation_book.dart';
import '../../reserve/reserve_page.dart';
import '../../source_catalog.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

/// 新剧日历：今日上新 / 近7天 / 近14天 / 即将上线 / 我的追剧。
/// 数据全部来自站源真实上线日期（onlineDate）、站源分类与本机追剧/预约，
/// 不编造日期、集数、预约人数。没有数据的段与分类不显示，
/// 不留空白页；入口显隐见 source_features.dart 的能力探测。
class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

enum _Segment { today, week, days14, upcoming, mine }

extension on _Segment {
  String get label => switch (this) {
    _Segment.today => tr('今日上新'),
    _Segment.week => tr('近7天上新'),
    _Segment.days14 => tr('近14天'),
    _Segment.upcoming => tr('即将上线'),
    _Segment.mine => tr('我的追剧'),
  };
}

/// 类型口径与刷一刷一致并补短剧/AI：按站源分类名与 drama.category/tags
/// 的真实关键词判定，判不出的只进「全部」，不硬塞分类。
String? _kindOf(String raw) {
  final name = categoryName(raw).replaceAll(' ', '');
  if (name.isEmpty) return null;
  if (name.contains('AI')) return tr('AI剧');
  if (name.contains('漫剧') || name.contains('动漫')) return tr('漫剧');
  if (name.contains('真人')) return tr('真人剧');
  if (name.contains('短剧')) return tr('短剧');
  return null;
}

class _Entry {
  _Entry(this.drama, {this.kind, this.reservation});
  Drama drama;
  String? kind;
  WatchReservation? reservation;

  DateTime? get date {
    final expected = reservation?.expectedDate;
    final online = DateTime.tryParse(drama.onlineDate);
    if (expected != null &&
        (online == null || expected.isAfter(DateTime.now()))) {
      return expected;
    }
    return online;
  }

  int? get diffDays {
    final value = date;
    if (value == null) return null;
    final now = DateTime.now();
    return DateTime(
      value.year,
      value.month,
      value.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
  }
}

class _CalendarPageState extends State<CalendarPage> {
  bool _loading = true;
  String? _error;
  List<_Entry> _sourceEntries = const [];
  _Segment? _segment;
  String? _kind;

  ReservationBook get _book => ReservationBook(
    widget.store.preferences,
    profileId: widget.store.profile.id,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading && _sourceEntries.isEmpty && _error == null) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repository = AppScope.of(context).repository;
      final source = widget.store.source;
      final byKey = <String, _Entry>{};
      void addAll(Iterable<Drama> dramas, {String? fetchKind}) {
        for (final drama in dramas) {
          final key = '${drama.source}/${drama.id}';
          final kind =
              _kindOf(drama.category) ??
              drama.tags.map(_kindOf).whereType<String>().firstOrNull ??
              fetchKind;
          final existing = byKey[key];
          if (existing == null) {
            byKey[key] = _Entry(drama, kind: kind);
          } else {
            existing.drama = existing.drama.merge(drama);
            existing.kind ??= kind;
          }
        }
      }

      String? failure;
      if (source.isNotEmpty) {
        final site = SourceSite.byId(source);
        Future<CatalogPage?> guard(Future<CatalogPage> request) =>
            request.then<CatalogPage?>(
              (p) => p,
              onError: (Object error) {
                failure ??= '$error';
                return null;
              },
            );
        // 先拿站源真实分类：真人/漫剧/短剧/AI 分类各拉两页，
        // 分类维度才有数据；拿不到分类不阻塞目录/推荐。
        var kindCategories = const <CatalogCategory>[];
        try {
          final categories = await repository.categories(source, force: force);
          kindCategories = [
            for (final category in categories)
              if (category.id.isNotEmpty && _kindOf(category.name) != null)
                category,
          ].take(6).toList();
        } catch (_) {}
        final futures = <Future<void>>[
          for (var page = 1; page <= 5; page++)
            guard(repository.catalog(source, page: page, force: force)).then((
              p,
            ) {
              if (p != null) addAll(p.items);
            }),
          if (site.recommends)
            guard(
              repository.recommendations(source, 'find_drama', force: force),
            ).then((p) {
              if (p != null) addAll(p.items);
            }),
          for (final category in kindCategories)
            for (var page = 1; page <= 2; page++)
              guard(
                repository.catalog(
                  source,
                  page: page,
                  category: category.id,
                  force: force,
                ),
              ).then((p) {
                if (p != null) {
                  addAll(p.items, fetchKind: _kindOf(category.name));
                }
              }),
        ];
        await Future.wait(futures);
        // 全部请求失败是失败、不是「暂无新剧」：不拿追剧兜底伪装
        // 成完整日历。部分成功照常展示；本机追剧段不受影响。
        if (byKey.isEmpty && failure != null && _mineEntries.isEmpty) {
          if (!mounted) return;
          setState(() {
            _loading = false;
            _error = failure;
          });
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _sourceEntries = byKey.values.toList();
        _loading = false;
        _segment = null;
        _kind = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  /// 我的追剧：追剧 + 预约合并，预约条目标出预计上线。
  List<_Entry> get _mineEntries {
    final byKey = <String, _Entry>{};
    for (final drama in widget.store.favoritesAll) {
      byKey['${drama.source}/${drama.id}'] = _Entry(
        drama,
        kind:
            _kindOf(drama.category) ??
            drama.tags.map(_kindOf).whereType<String>().firstOrNull,
      );
    }
    for (final reservation in _book.active) {
      final drama = reservation.drama;
      final key = '${drama.source}/${drama.id}';
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _Entry(
          drama,
          kind: _kindOf(drama.category),
          reservation: reservation,
        );
      } else {
        existing.reservation = reservation;
      }
    }
    return byKey.values.toList();
  }

  List<_Entry> _segmentEntries(_Segment segment) {
    final mine = _mineEntries;
    final entries = switch (segment) {
      _Segment.today => [
        for (final entry in _sourceEntries)
          if (entry.diffDays == 0) entry,
      ],
      _Segment.week => [
        for (final entry in _sourceEntries)
          if (entry.diffDays case final diff? when diff >= -6 && diff <= 0)
            entry,
      ],
      _Segment.days14 => [
        for (final entry in _sourceEntries)
          if (entry.diffDays case final diff? when diff >= -13 && diff <= 0)
            entry,
      ],
      _Segment.upcoming => () {
        final byKey = <String, _Entry>{};
        for (final entry in _sourceEntries) {
          if ((entry.diffDays ?? 0) > 0) {
            byKey['${entry.drama.source}/${entry.drama.id}'] = entry;
          }
        }
        // 我的预约并入即将上线时间线并标出，不与站源排期重复。
        for (final entry in mine) {
          if ((entry.diffDays ?? 0) > 0) {
            byKey['${entry.drama.source}/${entry.drama.id}'] = entry;
          }
        }
        return byKey.values.toList();
      }(),
      _Segment.mine => mine,
    };
    entries.sort((a, b) {
      if (segment == _Segment.upcoming) {
        return (a.date ?? DateTime(9999)).compareTo(b.date ?? DateTime(9999));
      }
      if (segment == _Segment.mine) {
        final aUpdate = widget.store.following(a.drama.id)?.hasUpdates == true;
        final bUpdate = widget.store.following(b.drama.id)?.hasUpdates == true;
        if (aUpdate != bUpdate) return aUpdate ? -1 : 1;
      }
      final byDate = (b.date ?? DateTime(0)).compareTo(a.date ?? DateTime(0));
      if (byDate != 0) return byDate;
      return heatValue(b.drama).compareTo(heatValue(a.drama));
    });
    return entries;
  }

  /// 只列有数据的段；今日与近7天数据完全相同时不重复列近7天，
  /// 避免「全部与今日重复」式假维度。
  List<_Segment> get _segments {
    final counts = {
      for (final segment in _Segment.values)
        segment: _segmentEntries(segment).length,
    };
    return [
      for (final segment in _Segment.values)
        if (counts[segment]! > 0 &&
            !(segment == _Segment.week &&
                counts[_Segment.week] == counts[_Segment.today]) &&
            !(segment == _Segment.days14 &&
                counts[_Segment.days14] == counts[_Segment.week]))
          segment,
    ];
  }

  Future<void> _reserve(_Entry entry) async {
    final store = widget.store;
    final drama = entry.drama;
    if (store.isIncognito(drama.source)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('无痕模式下不保存预约，关闭无痕后再预约'))));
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
      SnackBar(content: Text(tr('已预约「{0}」，更新后会提醒你', [drama.title]))),
    );
  }

  String _dateLabel(_Entry entry, {required bool upcoming}) {
    final date = entry.date;
    if (date == null) return '';
    final diff = entry.diffDays ?? 0;
    if (upcoming) {
      if (diff == 1) return tr('明天上线');
      return tr('预计 {0}月{1}日上线', [date.month, date.day]);
    }
    if (diff == 0) return tr('今天上新');
    if (diff == -1) return tr('昨天上新');
    return tr('{0}月{1}日上新', [date.month, date.day]);
  }

  String _statusLine(_Entry entry, _Segment segment) {
    final drama = entry.drama;
    final parts = <String>[];
    if (segment == _Segment.mine) {
      final state = widget.store.following(drama.id);
      if (state != null && state.hasUpdates) {
        parts.add(state.updateBadge ?? tr('已更新'));
      } else if ((entry.diffDays ?? 0) > 0) {
        parts.add(_dateLabel(entry, upcoming: true));
      } else if (entry.reservation != null) {
        parts.add(tr('已预约 · 等待更新'));
      } else if (drama.releaseStatus == 'finished' ||
          drama.releaseStatus == 'completed') {
        parts.add(tr('已完结'));
      } else if (drama.releaseStatus == 'ongoing') {
        parts.add(tr('连载中'));
      }
    } else {
      final label = _dateLabel(entry, upcoming: segment == _Segment.upcoming);
      if (label.isNotEmpty) parts.add(label);
      if (entry.reservation != null) parts.add(tr('我的预约'));
    }
    if (drama.episodes > 0) parts.add(tr('全 {0} 集', [drama.episodes]));
    if (entry.kind != null) parts.add(entry.kind!);
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final inset = television ? televisionInset : 20.0;
    final segments = _loading || _error != null
        ? const <_Segment>[]
        : _segments;
    final segment = segments.contains(_segment)
        ? _segment!
        : segments.firstOrNull;
    final allEntries = segment == null
        ? const <_Entry>[]
        : _segmentEntries(segment);
    final kinds = <String>[
      for (final kind in [tr('短剧'), tr('真人剧'), tr('漫剧'), tr('AI剧')])
        if (allEntries.any((entry) => entry.kind == kind)) kind,
    ];
    final kind = kinds.contains(_kind) ? _kind : null;
    final entries = kind == null
        ? allEntries
        : [
            for (final entry in allEntries)
              if (entry.kind == kind) entry,
          ];
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('新剧日历')),
        actions: [
          FocusRing(
            radius: 999,
            child: IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: tr('刷新'),
              onPressed: () => unawaited(_load(force: true)),
            ),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (segments.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (index, item) in segments.indexed)
                    FocusRing(
                      radius: 999,
                      child: ChoiceChip(
                        label: Text(
                          '${item.label} · ${_segmentEntries(item).length}',
                        ),
                        selected: segment == item,
                        autofocus: television && index == 0,
                        onSelected: (_) => setState(() {
                          _segment = item;
                          _kind = null;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          if (kinds.length > 1)
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FocusRing(
                    radius: 999,
                    child: ChoiceChip(
                      label: Text(tr('全部')),
                      selected: kind == null,
                      onSelected: (_) => setState(() => _kind = null),
                    ),
                  ),
                  for (final item in kinds)
                    FocusRing(
                      radius: 999,
                      child: ChoiceChip(
                        label: Text(
                          '$item · ${allEntries.where((e) => e.kind == item).length}',
                        ),
                        selected: kind == item,
                        onSelected: (_) => setState(() => _kind = item),
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? StatusView(
                    title: tr('新剧日历加载失败'),
                    message: _error,
                    icon: Icons.calendar_month_outlined,
                    action: tr('重试'),
                    autofocus: television,
                    onAction: () => unawaited(_load(force: true)),
                  )
                : segment == null || entries.isEmpty
                ? StatusView(
                    title: tr('当前站源暂无带上线日期的新剧'),
                    message: tr('换个站源看看，或追剧后在这里看上线日历'),
                    icon: Icons.calendar_month_outlined,
                    action: tr('刷新'),
                    onAction: () => unawaited(_load(force: true)),
                  )
                : _body(
                    context,
                    segment: segment,
                    entries: entries,
                    inset: inset,
                    television: television,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context, {
    required _Segment segment,
    required List<_Entry> entries,
    required double inset,
    required bool television,
  }) {
    final featured = segment == _Segment.mine
        ? null
        : ([...entries]..sort(
                (a, b) => heatValue(b.drama).compareTo(heatValue(a.drama)),
              ))
              .first;
    final rest = [
      for (final entry in entries)
        if (entry != featured) entry,
    ];
    // 按日期分组：已上线段日期降序、即将上线日期升序（entries 已排好）。
    final groups = <String, List<_Entry>>{};
    for (final entry in rest) {
      final String key;
      if (segment == _Segment.mine) {
        final state = widget.store.following(entry.drama.id);
        key = state != null && state.hasUpdates
            ? tr('有新更新')
            : (entry.diffDays ?? 0) > 0
            ? tr('待上线')
            : tr('追剧中');
      } else {
        final date = entry.date;
        final diff = entry.diffDays ?? 0;
        key = date == null
            ? tr('日期待定')
            : diff == 0
            ? tr('今天')
            : diff == 1
            ? tr('明天')
            : diff == -1
            ? tr('昨天')
            : tr('{0}月{1}日', [date.month, date.day]);
      }
      groups.putIfAbsent(key, () => []).add(entry);
    }
    final summary = switch (segment) {
      _Segment.today => tr('今日已更新 {0} 部', [entries.length]),
      _Segment.week => tr('近7天上新 {0} 部', [entries.length]),
      _Segment.days14 => tr('近14天上新 {0} 部', [entries.length]),
      _Segment.upcoming => tr('即将上线 {0} 部', [entries.length]),
      _Segment.mine => tr('追剧 {0} 部', [entries.length]),
    };
    return ListView(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                summary,
                style: TextStyle(
                  fontSize: television ? 20 : 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (segment == _Segment.mine || segment == _Segment.upcoming)
              TextButton.icon(
                icon: const Icon(Icons.event_available_rounded, size: 18),
                label: Text(tr('我的预约')),
                onPressed: () =>
                    openPage(
                      context,
                      (_) => ReservePage(store: widget.store),
                    ).then((_) {
                      if (mounted) setState(() {});
                    }),
              ),
          ],
        ),
        if (featured != null) ...[
          const SizedBox(height: 10),
          _FeaturedCard(
            entry: featured,
            segment: segment,
            status: _statusLine(featured, segment),
            reserved:
                featured.reservation != null ||
                _book.isReserved(featured.drama.id),
            television: television,
            store: widget.store,
            onReserve: () => unawaited(_reserve(featured)),
          ),
        ],
        for (final group in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '${group.key} · ${group.value.length}',
              style: TextStyle(
                fontSize: television ? 22 : 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Wrap(
            spacing: 14,
            runSpacing: 18,
            children: [
              for (final entry in group.value)
                _CalendarCard(
                  entry: entry,
                  status: _statusLine(entry, segment),
                  store: widget.store,
                  television: television,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _FeaturedCard extends StatelessWidget {
  const _FeaturedCard({
    required this.entry,
    required this.segment,
    required this.status,
    required this.reserved,
    required this.television,
    required this.store,
    required this.onReserve,
  });
  final _Entry entry;
  final _Segment segment;
  final String status;
  final bool reserved;
  final bool television;
  final LocalStore store;
  final VoidCallback onReserve;

  @override
  Widget build(BuildContext context) {
    final drama = entry.drama;
    final upcoming = segment == _Segment.upcoming;
    return FocusRing(
      radius: 16,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        focusColor: Colors.transparent,
        onTap: () =>
            openPage(context, (_) => DetailPage(store: store, drama: drama)),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: V3.glassCard,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: television ? 120 : 96,
                  child: AspectRatio(
                    aspectRatio: 3 / 4,
                    child: CoverImage(
                      drama: drama,
                      repository: AppScope.of(context).repository,
                      placeholder: const ColoredBox(color: V3.glassCard),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      switch (segment) {
                        _Segment.today => tr('今日首推'),
                        _Segment.upcoming => tr('即将上线首推'),
                        _ => tr('近期首推'),
                      },
                      style: const TextStyle(
                        fontSize: 12,
                        color: V3.textSecondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      drama.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: television ? 22 : 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (status.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        status,
                        style: const TextStyle(
                          fontSize: 13,
                          color: V3.textSecondary,
                        ),
                      ),
                    ],
                    if (drama.description.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        drama.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: V3.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    if (upcoming)
                      FilledButton.icon(
                        icon: Icon(
                          reserved
                              ? Icons.event_available_rounded
                              : Icons.event_outlined,
                          size: 18,
                        ),
                        label: Text(reserved ? tr('已预约') : tr('预约')),
                        onPressed: reserved ? null : onReserve,
                      )
                    else
                      FilledButton.icon(
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text(tr('立即看')),
                        onPressed: () => openPage(
                          context,
                          (_) => DetailPage(
                            store: store,
                            drama: drama,
                            autoplay: true,
                          ),
                        ),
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

class _CalendarCard extends StatelessWidget {
  const _CalendarCard({
    required this.entry,
    required this.status,
    required this.store,
    required this.television,
  });
  final _Entry entry;
  final String status;
  final LocalStore store;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final drama = entry.drama;
    final width = television ? 168.0 : 128.0;
    final isNew = entry.diffDays == 0;
    return SizedBox(
      width: width,
      child: FocusRing(
        radius: 14,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          focusColor: Colors.transparent,
          onTap: () =>
              openPage(context, (_) => DetailPage(store: store, drama: drama)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: AspectRatio(
                      aspectRatio: 3 / 4,
                      child: CoverImage(
                        drama: drama,
                        repository: AppScope.of(context).repository,
                        placeholder: const ColoredBox(color: V3.glassCard),
                      ),
                    ),
                  ),
                  if (isNew)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          tr('NEW'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: Theme.of(context).colorScheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  if (drama.episodes > 0)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          tr('全 {0} 集', [drama.episodes]),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: television ? 16 : 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (status.isNotEmpty)
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: V3.textSecondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
