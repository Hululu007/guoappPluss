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
  _Entry(this.drama, {this.kind, this.reservation, this.metric = ''});
  Drama drama;
  String? kind;
  WatchReservation? reservation;

  /// 预约榜指标原文（如「681.9万人预约 · 预计12月18日上线」），
  /// 非预约榜条目为空。
  String metric;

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

/// 日历请求并发上限与总超时：多页多分类全量并发会打满站源与
/// Go 读请求槽（16），慢站还会让刷新无限转圈。限 4 并发、
/// 整轮 20 秒截止，未启动的请求直接放弃，已拿到的先展示。
const _calendarMaxConcurrent = 4;
const _calendarLoadTimeout = Duration(seconds: 20);

/// 简单 FIFO 信号量：跨代次共享，切源/新一轮与旧一轮合计
/// 也不超过上限；旧代次排队中的任务拿到槽后自查代次跳过。
class _Semaphore {
  _Semaphore(this.max);
  final int max;
  int _active = 0;
  final _queue = <Completer<void>>[];

  Future<void> acquire() {
    if (_active < max) {
      _active++;
      return Future.value();
    }
    final completer = Completer<void>();
    _queue.add(completer);
    return completer.future;
  }

  void release() {
    if (_queue.isNotEmpty) {
      // 槽位直接转交队首，_active 不变。
      _queue.removeAt(0).complete();
    } else {
      _active--;
    }
  }
}

class _CalendarPageState extends State<CalendarPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  int _generation = 0;
  String? _loadedSource;
  final _limiter = _Semaphore(_calendarMaxConcurrent);
  bool _hadKindCategories = false;
  bool _hadSubscribeBoard = false;
  String? _error;
  List<_Entry> _sourceEntries = const [];
  _Segment? _segment;
  String? _kind;

  ReservationBook get _book => ReservationBook(
    widget.store.preferences,
    profileId: widget.store.profile.id,
  );

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    // 在途结果代次失效，回来也不再 setState/合并。
    _generation++;
    super.dispose();
  }

  /// 切源弃旧：源变了就废弃在途一轮（排队任务自查跳过、
  /// 在途目录/推荐请求取消），按新源重新加载，不把旧源
  /// 条目混进新源日历。store 其他变更不触发。
  void _storeChanged() {
    if (!_started || !mounted) return;
    if (widget.store.source == _loadedSource) return;
    // store 通知可能落在 build 期，延到 microtask 再 setState/发请求；
    // 连续通知只认最后一次源。
    scheduleMicrotask(() {
      if (!mounted || widget.store.source == _loadedSource) return;
      _generation++;
      _busy = false;
      final repository = AppScope.of(context).repository;
      unawaited(repository.cancelCatalog().catchError((Object _) {}));
      unawaited(repository.cancelRecommendations().catchError((Object _) {}));
      unawaited(_load(force: true));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_load());
  }

  /// 条目里有没有能进日历段的真实日期（近14天内或未来）。
  /// 上游返回一堆无日期条目对日历等于空结果，不能覆盖旧数据。
  bool _hasDated(Iterable<_Entry> entries) => entries.any((entry) {
    final diff = entry.diffDays;
    return diff != null && diff >= -13;
  });

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  static Duration _remaining(DateTime deadline) {
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _load({bool force = false}) async {
    // busy 守卫 + 代次：同源连点刷新不叠发，后到结果不覆盖先到；
    // 刷新中保留旧列表与分段胶囊，只显示刷新指示，不清屏。
    // 源已切换时不被 busy 挡住：旧一轮代次失效、结果弃掉。
    if (_busy && widget.store.source == _loadedSource) return;
    _busy = true;
    final generation = ++_generation;
    final source = widget.store.source;
    _loadedSource = source;
    final deadline = DateTime.now().add(_calendarLoadTimeout);
    var closed = false;
    bool alive() =>
        mounted &&
        !closed &&
        generation == _generation &&
        widget.store.source == source;
    final hadData = _segments.isNotEmpty;
    setState(() {
      _loading = !hadData;
      _error = null;
    });
    try {
      final repository = AppScope.of(context).repository;
      final byKey = <String, _Entry>{};
      void addAll(Iterable<Drama> dramas, {String? fetchKind}) {
        // 超时截止/切源/新代次之后迟到的结果不再合并。
        if (!alive()) return;
        for (final drama in dramas) {
          final key = '${drama.source}/${drama.id}';
          final kind =
              _kindOf(drama.category) ??
              drama.displayTags.map(_kindOf).whereType<String>().firstOrNull ??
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
      var partialFailure = false;
      if (source.isNotEmpty) {
        final site = SourceSite.byId(source);
        // 请求必须以闭包延迟创建：先建 Future 等于立即发出，
        // 限流就形同虚设。guard 只负责把失败收敛成部分失败。
        Future<void> guard(
          Future<CatalogPage> Function() request, {
          String? fetchKind,
        }) async {
          try {
            final page = await request();
            // warning 是上游部分失败/陈旧兜底信号，同样算部分失败。
            if (page.warning.isNotEmpty) {
              partialFailure = true;
              failure ??= page.warning;
            }
            addAll(page.items, fetchKind: fetchKind);
          } catch (error) {
            partialFailure = true;
            failure ??= '$error';
          }
        }

        // 限并发 + 总截止：排队拿到槽时若已切源/换代次/超时，
        // 直接放弃不再发出；超时放弃算部分失败，保留旧数据合并。
        Future<void> limited(Future<void> Function() task) async {
          await _limiter.acquire();
          try {
            if (!alive()) return;
            if (!DateTime.now().isBefore(deadline)) {
              partialFailure = true;
              failure ??= tr('刷新超时，已显示先到的数据');
              return;
            }
            await task();
          } finally {
            _limiter.release();
          }
        }

        // 先拿站源真实分类：真人/漫剧/短剧/AI 分类各拉两页，
        // 分类维度才有数据；拿不到分类不阻塞目录/推荐，
        // 但刷新时算部分失败，避免分类维度数据被整批刷掉。
        // 分类请求同样占并发槽并受总截止约束。
        var kindCategories = const <CatalogCategory>[];
        await limited(() async {
          try {
            final categories = await repository
                .categories(source, force: force)
                .timeout(_remaining(deadline));
            kindCategories = [
              for (final category in categories)
                if (category.id.isNotEmpty && _kindOf(category.name) != null)
                  category,
            ].take(6).toList();
            if (kindCategories.isNotEmpty) _hadKindCategories = true;
          } catch (_) {
            // 以前拿得到分类、这次拿不到才算部分失败；站源本就不支持
            // 分类时不误报。
            if (_hadKindCategories) partialFailure = true;
          }
        });
        if (!alive()) return;
        // 任务顺序即排队顺序：目录第1页与预约榜优先，
        // 其余页/推荐/分类页随后，慢站先有可用数据。
        final futures = <Future<void>>[
          limited(
            () => guard(
              () => repository.catalog(source, page: 1, force: force),
            ),
          ),
        ];
        // 预约榜真数据（预计上线/预约人数）：与目录并行拉，
        // 目录合并完再叠加，预约榜的预计日期/指标优先，
        // 与推算条目同剧去重。拿不到不阻塞日历其余段；
        // 以前拿得到、这次失败算部分失败，保留旧预约条目。
        var subscribeItems = const <RankingItem>[];
        futures.add(
          limited(() async {
            try {
              final boards = await repository.rankingBoards();
              final candidates = [
                for (final board in boards)
                  if (board.source == source && board.isSubscribe) board,
              ];
              if (candidates.isEmpty) return;
              _hadSubscribeBoard = true;
              final board = candidates.firstWhere(
                (b) => b.group == 'all',
                orElse: () => candidates.first,
              );
              final first = await repository.rankings(board, force: force);
              if (!alive()) return;
              subscribeItems = first.items;
              if (first.hasMore) {
                final second = await repository.rankings(
                  board,
                  page: 2,
                  force: force,
                );
                if (!alive()) return;
                subscribeItems = [...first.items, ...second.items];
              }
            } catch (error) {
              if (_hadSubscribeBoard) {
                partialFailure = true;
                failure ??= '$error';
              }
            }
          }),
        );
        futures.addAll([
          for (var page = 2; page <= 5; page++)
            limited(
              () => guard(
                () => repository.catalog(source, page: page, force: force),
              ),
            ),
          if (site.recommends)
            limited(
              () => guard(
                () => repository.recommendations(
                  source,
                  'find_drama',
                  force: force,
                ),
              ),
            ),
          for (final category in kindCategories)
            for (var page = 1; page <= 2; page++)
              limited(
                () => guard(
                  () => repository.catalog(
                    source,
                    page: page,
                    category: category.id,
                    force: force,
                  ),
                  fetchKind: _kindOf(category.name),
                ),
              ),
        ]);
        // 总截止：到点不再等慢请求，先到数据照常合并展示；
        // 迟到结果被 closed 挡在 addAll 之外，排队任务自查放弃。
        try {
          await Future.wait(futures).timeout(_remaining(deadline));
        } on TimeoutException {
          partialFailure = true;
          failure ??= tr('刷新超时，已显示先到的数据');
        }
        closed = true;
        for (final item in subscribeItems) {
          final drama = item.drama;
          final key = '${drama.source}/${drama.id}';
          final kind =
              _kindOf(drama.category) ??
              drama.displayTags.map(_kindOf).whereType<String>().firstOrNull;
          final existing = byKey[key];
          if (existing == null) {
            byKey[key] = _Entry(drama, kind: kind, metric: item.metric);
          } else {
            existing.drama = existing.drama.merge(drama);
            existing.kind ??= kind;
            if (item.metric.isNotEmpty) existing.metric = item.metric;
          }
        }
      }
      if (!mounted || generation != _generation) return;
      final fresh = byKey.values.toList();
      final oldUsable = _hasDated(_sourceEntries);
      if (!_hasDated(fresh) && oldUsable) {
        // 刷新拿到空页/全无日期/全失败：保留上次数据，绝不刷成
        // 空状态。只有首次加载真无数据才进空状态/错误页。
        setState(() => _loading = false);
        _toast(tr('刷新失败，显示上次数据'));
        return;
      }
      if (fresh.isEmpty && failure != null && _mineEntries.isEmpty) {
        // 首次加载全部请求失败是失败、不是「暂无新剧」。
        setState(() {
          _loading = false;
          _error = failure;
        });
        return;
      }
      var next = fresh;
      if (partialFailure && oldUsable) {
        // 部分请求失败：新旧合并（新条目优先、旧条目补缺），
        // 不让成功的那几页把其余段/分类整批刷掉。
        final merged = <String, _Entry>{
          for (final entry in _sourceEntries)
            '${entry.drama.source}/${entry.drama.id}': entry,
        };
        for (final entry in fresh) {
          final key = '${entry.drama.source}/${entry.drama.id}';
          final existing = merged[key];
          if (existing == null) {
            merged[key] = entry;
          } else {
            existing.drama = existing.drama.merge(entry.drama);
            existing.kind ??= entry.kind;
            if (entry.metric.isNotEmpty) existing.metric = entry.metric;
          }
        }
        next = merged.values.toList();
      }
      setState(() {
        _sourceEntries = next;
        _loading = false;
        // 不重置 _segment/_kind：刷新后停留在用户当前段与分类，
        // 该段若已无数据 build 会自动落到第一个有数据的段。
      });
      if (partialFailure && oldUsable) {
        _toast(tr('部分刷新失败，已保留上次数据'));
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      if (_segments.isNotEmpty) {
        setState(() => _loading = false);
        _toast(tr('刷新失败，显示上次数据'));
      } else {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    } finally {
      if (generation == _generation) {
        _busy = false;
        if (mounted) setState(() {});
      }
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
            drama.displayTags.map(_kindOf).whereType<String>().firstOrNull,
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
          // 预约榜只有模糊预计文案（预计2月/1周内上架）无确切
          // 日期时也进即将上线段，排在有日期条目之后，不硬凑日期。
          if ((entry.diffDays ?? 0) > 0 ||
              (entry.metric.isNotEmpty && entry.date == null)) {
            byKey['${entry.drama.source}/${entry.drama.id}'] = entry;
          }
        }
        // 我的预约并入即将上线时间线并标出，不与站源排期重复；
        // 同剧已有预约榜指标时保留指标，只叠加预约标记。
        for (final entry in mine) {
          if ((entry.diffDays ?? 0) > 0) {
            final key = '${entry.drama.source}/${entry.drama.id}';
            final existing = byKey[key];
            if (existing != null && existing.metric.isNotEmpty) {
              existing.reservation = entry.reservation;
            } else {
              byKey[key] = entry;
            }
          }
        }
        return byKey.values.toList();
      }(),
      _Segment.mine => mine,
    };
    entries.sort((a, b) {
      if (segment == _Segment.upcoming) {
        final byDate = (a.date ?? DateTime(9999)).compareTo(
          b.date ?? DateTime(9999),
        );
        if (byDate != 0) return byDate;
        return a.drama.title.compareTo(b.drama.title);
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
      if (entry.metric.isNotEmpty) {
        // 预约人数/期待值原文；预计日期已由日期标签表达，
        // 指标里的预计文案只在无确切日期时保留，避免重复。
        final metricParts = entry.metric
            .split(' · ')
            .where(
              (part) => entry.date == null || !part.startsWith('预计'),
            )
            .toList();
        if (metricParts.isNotEmpty) parts.add(metricParts.join(' · '));
      }
      if (entry.reservation != null) parts.add(tr('我的预约'));
    }
    // 集数在封面角标上（displayEpisodes>0 才显），状态行不重复。
    if (entry.kind != null) parts.add(entry.kind!);
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final inset = television
        ? televisionInset
        : V3.pageInset(AppScope.formFactorOf(context));
    // 刷新/失败时胶囊与旧列表保留，只在顶部显示刷新指示；
    // 只有首次加载无数据时才进加载/错误/空状态。
    final segments = _segments;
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
          if (_busy && segments.isNotEmpty)
            const LinearProgressIndicator(minHeight: 2),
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
            child: _loading && segments.isEmpty
                ? StatusView.loading()
                : _error != null && segments.isEmpty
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

  /// 排行榜同款纵向列表：汇总行 + 列表行（封面带集数角标、
  /// 标题、类型/上线日期），不再用首推大卡+卡片墙。
  Widget _body(
    BuildContext context, {
    required _Segment segment,
    required List<_Entry> entries,
    required double inset,
    required bool television,
  }) {
    final summary = switch (segment) {
      _Segment.today => tr('今日已更新 {0} 部', [entries.length]),
      _Segment.week => tr('近7天上新 {0} 部', [entries.length]),
      _Segment.days14 => tr('近14天上新 {0} 部', [entries.length]),
      _Segment.upcoming => tr('即将上线 {0} 部', [entries.length]),
      _Segment.mine => tr('追剧 {0} 部', [entries.length]),
    };
    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(inset, 4, inset, 24),
        itemCount: entries.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Row(
              children: [
                Expanded(
                  child: Text(
                    summary,
                    style: TextStyle(
                      fontSize: television ? V3.fontRailTitle : 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (segment == _Segment.mine ||
                    segment == _Segment.upcoming)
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
            );
          }
          final entry = entries[index - 1];
          return _CalendarRow(
            entry: entry,
            segment: segment,
            status: _statusLine(entry, segment),
            reserved:
                entry.reservation != null ||
                _book.isReserved(entry.drama.id),
            television: television,
            store: widget.store,
            onReserve: () => unawaited(_reserve(entry)),
          );
        },
      ),
    );
  }
}

/// 列表行（同排行榜 _RankRow 形态）：封面（集数角标 displayEpisodes>0
/// 才显、今日上新 NEW 角标）+ 标题 + 类型/上线日期状态行；
/// 即将上线段行尾带预约按钮。TV 遥控靠 FocusRing+InkWell 可达。
class _CalendarRow extends StatelessWidget {
  const _CalendarRow({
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
      radius: V3.radiusCard,
      child: InkWell(
        borderRadius: BorderRadius.circular(V3.radiusCard),
        focusColor: Colors.transparent,
        // 预约榜条目未上线，点击走预约不进详情报错；
        // 其余条目照常进详情。
        onTap: () => upcoming && entry.metric.isNotEmpty && !reserved
            ? onReserve()
            : openPage(
                context,
                (_) => DetailPage(store: store, drama: drama),
              ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(V3.radiusPoster),
                    child: SizedBox(
                      width: television ? 96 : 76,
                      height: television ? 128 : 104,
                      child: CoverImage(
                        drama: drama,
                        repository: AppScope.of(context).repository,
                        placeholder: const ColoredBox(color: V3.glassCard),
                      ),
                    ),
                  ),
                  if (entry.diffDays == 0)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          borderRadius: BorderRadius.circular(V3.radiusBadge),
                        ),
                        child: Text(
                          tr('NEW'),
                          style: TextStyle(
                            fontSize: V3.fontBadge,
                            fontWeight: FontWeight.w800,
                            color: Theme.of(context).colorScheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  if (drama.episodeLabel.isNotEmpty)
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
                          drama.episodeLabel,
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
                        fontSize: television ? 18 : V3.fontCardTitle,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    if (status.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: V3.fontCardSub,
                          height: V3.cardSubLineHeight,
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
                          fontSize: V3.fontCardSub,
                          height: V3.cardSubLineHeight,
                          color: V3.textSecondary,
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
