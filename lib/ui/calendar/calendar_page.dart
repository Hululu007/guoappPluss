import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
import '../theme/motion.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/status_view.dart';
import '../widgets/tab_swipe.dart';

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

  // 日期解析缓存：分段/排序/行渲染反复读 date/diffDays，
  // 每次 tryParse + DateTime.now() 是 build 重活的一部分。
  // drama/reservation 被合并替换时按对象身份失效；跨天按日戳失效。
  Drama? _dateDrama;
  WatchReservation? _dateReservation;
  DateTime? _dateCache;
  int _dateDay = -1;
  int _diffDay = -1;
  int? _diffCache;

  DateTime? get date {
    final now = DateTime.now();
    final day = now.year * 10000 + now.month * 100 + now.day;
    if (_dateDay == day &&
        identical(_dateDrama, drama) &&
        identical(_dateReservation, reservation)) {
      return _dateCache;
    }
    final expected = reservation?.expectedDate;
    final online = DateTime.tryParse(drama.onlineDate);
    final value = expected != null && (online == null || expected.isAfter(now))
        ? expected
        : online;
    _dateDay = day;
    _dateDrama = drama;
    _dateReservation = reservation;
    _diffDay = -1;
    return _dateCache = value;
  }

  int? get diffDays {
    final value = date;
    if (value == null) return null;
    final now = DateTime.now();
    final day = now.year * 10000 + now.month * 100 + now.day;
    if (_diffDay == day) return _diffCache;
    _diffDay = day;
    return _diffCache = DateTime(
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
/// 也不超过上限。排队必须有截止保护：占槽任务若永不返回
/// （站源请求挂死），无超时 acquire 会让后续 force 刷新
/// 永久排队、_busy 永不复位。acquire 超时/被代次取消时
/// 返回 false 且不占槽，调用方直接放弃本任务。
class _SemaphoreWaiter {
  _SemaphoreWaiter(this.generation);
  final int generation;
  final completer = Completer<bool>();
  bool settled = false;
}

class _Semaphore {
  _Semaphore(this.max);
  final int max;
  int _active = 0;
  final _queue = <_SemaphoreWaiter>[];

  Future<bool> acquire({required int generation, required Duration timeout}) {
    if (timeout <= Duration.zero) return Future.value(false);
    if (_active < max && _queue.isEmpty) {
      _active++;
      return Future.value(true);
    }
    final waiter = _SemaphoreWaiter(generation);
    _queue.add(waiter);
    final timer = Timer(timeout, () {
      if (waiter.settled) return;
      waiter.settled = true;
      _queue.remove(waiter);
      waiter.completer.complete(false);
    });
    return waiter.completer.future.whenComplete(timer.cancel);
  }

  /// 新一轮/切源/销毁时把旧代次排队者立即唤醒放弃，
  /// 不让它们堵在队首等占槽任务慢慢超时。
  void dropQueued(bool Function(int generation) shouldDrop) {
    for (final waiter in [..._queue]) {
      if (waiter.settled || !shouldDrop(waiter.generation)) continue;
      waiter.settled = true;
      _queue.remove(waiter);
      waiter.completer.complete(false);
    }
  }

  void release() {
    while (_queue.isNotEmpty) {
      final waiter = _queue.removeAt(0);
      if (waiter.settled) continue;
      waiter.settled = true;
      // 槽位直接转交队首，_active 不变。
      waiter.completer.complete(true);
      return;
    }
    if (_active > 0) _active--;
  }
}

/// 一次算齐的日历派生数据（见 _snapshot 的缓存与失效条件）。
class _CalendarSnapshot {
  const _CalendarSnapshot({
    required this.bySegment,
    required this.segments,
    required this.reservedIds,
    required this.kindCounts,
  });
  final Map<_Segment, List<_Entry>> bySegment;

  /// 有数据的段（胶囊与分页一一对应）。
  final List<_Segment> segments;

  /// 已预约剧 id 集合：行渲染查集合，不再每行解析预约账本 JSON。
  final Set<String> reservedIds;

  /// 每段类型计数（按短剧/真人/漫剧/AI 顺序，只含有数据的类型）。
  final Map<_Segment, Map<String, int>> kindCounts;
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

  // 分段快照缓存：build 不再每帧重算五段（排序/预约账本解析/
  // 追剧扫描）。源条目换批、store 变更、预约变更、跨天时失效。
  _CalendarSnapshot? _snapshotCache;
  List<_Entry>? _snapshotSource;
  int _snapshotDay = -1;
  bool _snapshotDirty = true;

  // 内容分页（照发现页范式）：手机/平板 PageView 左右滑切段，
  // TV/PC 不分页（遥控焦点不落入离屏页，胶囊点选切换）。
  PageController? _pager;

  /// 程序化切页（点胶囊/段数变化同步）的目标守卫：非空期间
  /// onPageChanged 的途经/到达回调一律忽略、不改选中，
  /// 且回调本身不清守卫——清守卫只由发起方按代次显式
  /// 释放（animate 完成、手指接管作废），不依赖
  /// onPageChanged 是否同步触发的隐式时序（同排行榜页）。
  int? _pagerTarget;
  int _pagerTargetGeneration = 0;
  bool _pagerDragging = false;
  List<_Segment> _pagerSegments = const [];
  int _pagerDesiredIndex = 0;
  final _segmentScrolls = <_Segment, ScrollController>{};

  /// 正文区（胶囊行+列表）元素锚点：遥控候选只限正文
  /// 子树，AppBar 返回/刷新不在候选内，胶囊行右缘不跳
  /// 刷新钮串区；回顶栏走 onUpEdge 出口。
  final _bodyKey = GlobalKey();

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
    // 在途结果代次失效，回来也不再 setState/合并；
    // 排队者立即放弃，不留永不完成的 acquire。
    _generation++;
    _limiter.dropQueued((_) => true);
    _pager?.dispose();
    for (final scroll in _segmentScrolls.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  /// 切源弃旧：源变了就废弃在途一轮（排队任务自查跳过、
  /// 在途目录/推荐请求取消），按新源重新加载，不把旧源
  /// 条目混进新源日历。store 其他变更不触发。
  void _storeChanged() {
    // 追剧/预约/更新标记都可能变，分段快照先失效（只置旗，
    // 可能落在 build 期也不 setState）。
    _snapshotDirty = true;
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
    // 旧代次排队者立即放弃腾队首；旧占槽任务靠其自身截止
    // 超时回收槽位（见 limited），新一轮排队也有截止，
    // 不会因旧请求挂死而永久等不到槽。
    _limiter.dropQueued((queued) => queued != generation);
    final source = widget.store.source;
    _loadedSource = source;
    final deadline = DateTime.now().add(_calendarLoadTimeout);
    var closed = false;
    bool alive() =>
        mounted &&
        !closed &&
        generation == _generation &&
        widget.store.source == source;
    final hadData = _snapshot.segments.isNotEmpty;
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

        // 限并发 + 总截止，三重截止保护缺一不可：
        // 1) acquire 带剩余时间超时，排队等不到槽直接放弃；
        // 2) 占槽任务本身带剩余时间超时，请求挂死也回收槽位
        //    （底层请求迟到结果被 alive/closed 挡在合并之外，
        //    截止后短暂超并发好过槽位永久泄漏）；
        // 3) release 只执行一次，超时与正常完成竞态不重复放槽。
        // 超时放弃是否算部分失败由 timeoutIsPartial 决定：
        // 分类/预约榜以前拿得到才算，目录类默认算。
        Future<void> limited(
          Future<void> Function() task, {
          bool Function()? timeoutIsPartial,
        }) async {
          void markTimeout() {
            if (timeoutIsPartial != null && !timeoutIsPartial()) return;
            partialFailure = true;
            failure ??= tr('刷新超时，已显示先到的数据');
          }

          final acquired = await _limiter.acquire(
            generation: generation,
            timeout: _remaining(deadline),
          );
          if (!acquired) {
            // 排队超时或被新代次取消：未占槽，无需 release。
            // 同时关闸：本轮已到截止，release 转交槽位时排队
            // 任务自查 alive() 直接放弃，不在截止后新发请求
            // （新发挂死请求会占槽到下一轮、超时定时器悬空）。
            closed = true;
            if (generation == _generation) markTimeout();
            return;
          }
          var released = false;
          try {
            if (!alive()) return;
            if (!DateTime.now().isBefore(deadline)) {
              closed = true;
              markTimeout();
              return;
            }
            await task().timeout(_remaining(deadline));
          } on TimeoutException {
            // 占槽任务超时即总截止到点：先关闸再 release，
            // 排队任务拿到槽位也只放弃、不新发请求；其余在途
            // 任务迟到结果同样被 closed 挡在合并之外。
            closed = true;
            markTimeout();
          } finally {
            if (!released) {
              released = true;
              _limiter.release();
            }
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
        }, timeoutIsPartial: () => _hadKindCategories);
        if (!alive()) return;
        // 任务顺序即排队顺序：目录第1页与预约榜优先，
        // 其余页/推荐/分类页随后，慢站先有可用数据。
        final futures = <Future<void>>[
          limited(
            () =>
                guard(() => repository.catalog(source, page: 1, force: force)),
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
          }, timeoutIsPartial: () => _hadSubscribeBoard),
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
      if (fresh.isEmpty &&
          failure != null &&
          _snapshot.bySegment[_Segment.mine]!.isEmpty) {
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
      if (_snapshot.segments.isNotEmpty) {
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

  List<_Entry> _segmentEntries(
    _Segment segment,
    List<_Entry> mine,
    Set<String> updatedIds,
  ) {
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
      // 复制一份再排序，别把 mine 原表顺序搅掉（其余段还要用）。
      _Segment.mine => [...mine],
    };
    // 排序键只算一次：比较器里反复 heatValue（正则）/following
    // 查询是旧 build 的重活，条目越多越卡。
    final keyed = [
      for (final entry in entries)
        (
          entry: entry,
          date: entry.date,
          heat: heatValue(entry.drama),
          updated: updatedIds.contains(entry.drama.id),
        ),
    ];
    keyed.sort((a, b) {
      if (segment == _Segment.upcoming) {
        final byDate = (a.date ?? DateTime(9999)).compareTo(
          b.date ?? DateTime(9999),
        );
        if (byDate != 0) return byDate;
        return a.entry.drama.title.compareTo(b.entry.drama.title);
      }
      if (segment == _Segment.mine && a.updated != b.updated) {
        return a.updated ? -1 : 1;
      }
      final byDate = (b.date ?? DateTime(0)).compareTo(a.date ?? DateTime(0));
      if (byDate != 0) return byDate;
      return b.heat.compareTo(a.heat);
    });
    return [for (final item in keyed) item.entry];
  }

  /// 五段数据一次算齐并缓存：胶囊计数、类型计数、预约集合、
  /// 各段列表都从快照取，build 只做排版。失效条件见字段注释；
  /// 只列有数据的段，今日与近7天数据完全相同时不重复列近7天，
  /// 避免「全部与今日重复」式假维度。
  _CalendarSnapshot get _snapshot {
    final now = DateTime.now();
    final day = now.year * 10000 + now.month * 100 + now.day;
    final cache = _snapshotCache;
    if (cache != null &&
        !_snapshotDirty &&
        identical(_snapshotSource, _sourceEntries) &&
        _snapshotDay == day) {
      return cache;
    }
    final mine = _mineEntries;
    final reservedIds = {
      for (final entry in mine)
        if (entry.reservation != null) entry.drama.id,
    };
    // 即将上线叠加过的预约标记，取消预约后要清掉，
    // 不能让站源条目一直挂着「已预约」。
    for (final entry in _sourceEntries) {
      if (entry.reservation != null && !reservedIds.contains(entry.drama.id)) {
        entry.reservation = null;
      }
    }
    final updatedIds = {
      for (final entry in mine)
        if (widget.store.following(entry.drama.id)?.hasUpdates == true)
          entry.drama.id,
    };
    final bySegment = {
      for (final segment in _Segment.values)
        segment: _segmentEntries(segment, mine, updatedIds),
    };
    final counts = {
      for (final segment in _Segment.values)
        segment: bySegment[segment]!.length,
    };
    final segments = [
      for (final segment in _Segment.values)
        if (counts[segment]! > 0 &&
            !(segment == _Segment.week &&
                counts[_Segment.week] == counts[_Segment.today]) &&
            !(segment == _Segment.days14 &&
                counts[_Segment.days14] == counts[_Segment.week]))
          segment,
    ];
    final kindOrder = [tr('短剧'), tr('真人剧'), tr('漫剧'), tr('AI剧')];
    final kindCounts = <_Segment, Map<String, int>>{};
    for (final segment in _Segment.values) {
      final tally = <String, int>{};
      for (final entry in bySegment[segment]!) {
        final kind = entry.kind;
        if (kind != null) tally[kind] = (tally[kind] ?? 0) + 1;
      }
      kindCounts[segment] = {
        for (final kind in kindOrder)
          if (tally.containsKey(kind)) kind: tally[kind]!,
      };
    }
    final snapshot = _CalendarSnapshot(
      bySegment: bySegment,
      segments: segments,
      reservedIds: reservedIds,
      kindCounts: kindCounts,
    );
    _snapshotCache = snapshot;
    _snapshotSource = _sourceEntries;
    _snapshotDay = day;
    _snapshotDirty = false;
    return snapshot;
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
    // 已是追剧时 toggleFavorite 不通知，预约集合要手动失效快照。
    _snapshotDirty = true;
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
            .where((part) => entry.date == null || !part.startsWith('预计'))
            .toList();
        if (metricParts.isNotEmpty) parts.add(metricParts.join(' · '));
      }
      if (entry.reservation != null) parts.add(tr('我的预约'));
    }
    // 集数在封面角标上（displayEpisodes>0 才显），状态行不重复。
    if (entry.kind != null) parts.add(entry.kind!);
    return parts.join(' · ');
  }

  // ---- 分段分页（照发现页范式）----

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(int index) =>
      _pager ??= PageController(initialPage: math.max(index, 0));

  /// 落程序化切页守卫并返回本次代次：必须先于 jump/animate
  /// 调用，途经页回调才不会被误认成用户滑切。代次用于
  /// 释放时认领，旧一轮的迟到释放不清新一轮守卫。
  int _guardPagerTarget(int index) {
    _pagerTarget = index;
    return ++_pagerTargetGeneration;
  }

  /// 按代次释放守卫：只有仍是当前代次才清；已被手指接管
  /// 或新一轮切页取代时，迟到的释放直接作废。
  void _releasePagerTarget(int generation) {
    if (generation == _pagerTargetGeneration) _pagerTarget = null;
  }

  /// 作废当前守卫（手指接管）：递增代次使在途 animate 的
  /// 完成释放失效，之后滑到哪段算哪段。
  void _invalidatePagerTarget() {
    _pagerTarget = null;
    _pagerTargetGeneration++;
  }

  /// 程序化滑到 [index]：远距离先跳到邻页再滑入，守卫在
  /// animate 完成时由发起方释放，不等 onPageChanged 认领。
  void _animatePagerTo(PageController pager, int index, int from) {
    final generation = _guardPagerTarget(index);
    if ((index - from).abs() > 1) {
      pager.jumpToPage(index > from ? index - 1 : index + 1);
    }
    unawaited(
      pager
          .animateToPage(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() => _releasePagerTarget(generation)),
    );
  }

  /// 点胶囊切段：先落选中态再 animateToPage，途经页不改选中
  /// （_pagerTarget 守卫）；距离远时先跳到目标邻页再滑入，
  /// 与发现页 _follow 同口径，不逐页长滑。
  void _selectSegment(_Segment segment, List<_Segment> segments) {
    final index = segments.indexOf(segment);
    if (index < 0) return;
    setState(() {
      _segment = segment;
      _kind = null;
    });
    final pager = _pager;
    if (pager == null || !pager.hasClients || _pagerDragging) return;
    final page = pager.page;
    if (page == null || (page - index).abs() < .01) return;
    _animatePagerTo(pager, index, page.round());
  }

  /// 手指滑切：页码落定即切段（胶囊同步滚入由胶囊行负责），
  /// 类型筛选随段重置，与点胶囊一致。animateToPage 途经页
  /// 被 _pagerTarget 挡住，不闪切。
  void _pageChanged(int index) {
    // 程序化切页期间的回调（途经页与到达页）只忽略、不清
    // 守卫：守卫由发起方释放（见 _guardPagerTarget），
    // 到达回调先于 animate 落定触发时也不会提前放行，
    // 让 _followPager 误判切页已结束又重复发起 animate。
    if (_pagerTarget != null) return;
    final segments = _pagerSegments;
    if (index < 0 || index >= segments.length) return;
    final segment = segments[index];
    if (segment == _segment && _kind == null) return;
    setState(() {
      _segment = segment;
      _kind = null;
    });
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // 手指接管：作废在途 animate 的目标守卫，滑到哪段算哪段。
      _pagerDragging = true;
      _invalidatePagerTarget();
    } else if (notification is ScrollEndNotification) {
      _pagerDragging = false;
    }
    return false;
  }

  /// 段数动态变化（刷新后段增减/当前段消失）后把页码同步回
  /// 选中段且不越界：手指拖动中不抢，落定后由 _pageChanged
  /// 与下一帧同步收敛。
  void _followPager() {
    // 读最新期望值：旧帧排队的回调不把页码抢回旧段。
    final index = _pagerDesiredIndex;
    final count = _pagerSegments.length;
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _pagerDragging) {
      return;
    }
    if (index < 0 || index >= count) return;
    final page = pager.page;
    if (page == null || _pagerTarget == index) return;
    if ((page - index).abs() < .01) return;
    _animatePagerTo(pager, index, page.round().clamp(0, count - 1));
  }

  /// 正文上边缘出口：回顶栏（左胶囊回返回钮、右胶囊回
  /// 刷新钮，几何最近），顶栏再下键回正文走全局遍历。
  void _exitUp() {
    FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.up);
  }

  /// TV/pad 遥控方向键只在正文子树内逐格走（段/类型
  /// 胶囊、列表行、预约钮同一区，懒列表下键先滚再找由
  /// remotePageKey 提供），候选不串顶栏、壳层侧栏与
  /// 相邻 tab；左边缘 ignored 交壳层。手机/PC 窗口不
  /// 接，行为不变。pageContext 传正文锚点元素：它是
  /// 正文全部焦点节点的祖先，顶栏节点不在其子树内
  /// （同设置详情收窄 scope 口径）；锚点未挂载时退回
  /// build context。
  Widget _remoteWrap(BuildContext context, Widget child) => KeyedSubtree(
    key: _bodyKey,
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        final form = AppScope.formFactorOf(context);
        return form == FormFactor.television || form == FormFactor.pad
            ? remotePageKey(
                _bodyKey.currentContext ?? context,
                event,
                onUpEdge: _exitUp,
              )
            : KeyEventResult.ignored;
      },
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final television = form == FormFactor.television;
    final inset = television ? televisionInset : V3.pageInset(form);
    final paged = _swipes(form);
    // 刷新/失败时胶囊与旧列表保留，只在顶部显示刷新指示；
    // 只有首次加载无数据时才进加载/错误/空状态。
    final snapshot = _snapshot;
    final segments = snapshot.segments;
    _pagerSegments = segments;
    final segment = segments.contains(_segment)
        ? _segment!
        : segments.firstOrNull;
    final segmentIndex = segment == null ? -1 : segments.indexOf(segment);
    final kindCounts = segment == null
        ? const <String, int>{}
        : snapshot.kindCounts[segment]!;
    final kinds = kindCounts.keys.toList();
    final kind = kinds.contains(_kind) ? _kind : null;
    // 类型行占位：任一段有类型筛选时全段预留同高，
    // 滑切时分页器不上下跳、手指手势不被布局变化吞。
    final reserveKindRow = segments.any(
      (item) => snapshot.kindCounts[item]!.length > 1,
    );
    _pagerDesiredIndex = segmentIndex;
    if (paged && segment != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _followPager());
    }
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
      body: _remoteWrap(
        context,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_busy && segments.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            if (segments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: _ChipRow(
                  labels: [
                    for (final item in segments)
                      '${item.label} · ${snapshot.bySegment[item]!.length}',
                  ],
                  selected: segmentIndex,
                  inset: inset,
                  television: television,
                  autofocusFirst: television,
                  onTap: (index) => _selectSegment(segments[index], segments),
                ),
              ),
            if (segments.isNotEmpty && reserveKindRow)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: kinds.length > 1
                    ? _ChipRow(
                        labels: [
                          tr('全部'),
                          for (final item in kinds)
                            '$item · ${kindCounts[item]}',
                        ],
                        selected: kind == null ? 0 : kinds.indexOf(kind) + 1,
                        inset: inset,
                        television: television,
                        onTap: (index) => setState(
                          () => _kind = index == 0 ? null : kinds[index - 1],
                        ),
                      )
                    : SizedBox(
                        height: television
                            ? V3.chipRowHeightTv
                            : V3.chipRowHeight,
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
                  : segment == null
                  ? StatusView(
                      title: tr('当前站源暂无带上线日期的新剧'),
                      message: tr('换个站源看看，或追剧后在这里看上线日历'),
                      icon: Icons.calendar_month_outlined,
                      action: tr('刷新'),
                      autofocus: television,
                      onAction: () => unawaited(_load(force: true)),
                    )
                  : paged
                  ? NotificationListener<ScrollNotification>(
                      onNotification: _pageScrolled,
                      child: PageViewEdgeGuard(
                        child: PageView.builder(
                          controller: _pagerFor(segmentIndex),
                          allowImplicitScrolling: true,
                          itemCount: segments.length,
                          onPageChanged: _pageChanged,
                          itemBuilder: (context, index) {
                            final item = segments[index];
                            // pad 遥控候选放宽一截先滚再找时，
                            // 相邻离屏段的行会进候选集、右键
                            // 串到邻段；非当前段整页排除焦点
                            // （手机不排除，触摸滑切与原遍历
                            // 行为不变）。
                            return ExcludeFocus(
                              excluding:
                                  form == FormFactor.pad && item != segment,
                              child: _segmentPage(
                                context,
                                snapshot: snapshot,
                                segment: item,
                                // 类型筛选只作用于当前段：邻页是滑切预览，
                                // 落定即重置筛选，不让邻页先闪空。
                                kind: item == segment ? kind : null,
                                inset: inset,
                                television: television,
                              ),
                            );
                          },
                        ),
                      ),
                    )
                  : _segmentPage(
                      context,
                      snapshot: snapshot,
                      segment: segment,
                      kind: kind,
                      inset: inset,
                      television: television,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 排行榜同款纵向列表：汇总行 + 列表行（封面带集数角标、
  /// 标题、类型/上线日期），不再用首推大卡+卡片墙。
  /// 每段独立滚动控制器，滑走再回来位置不丢；上下滚与
  /// 分页器左右滑、行点击、边缘返回手势互不吞。
  Widget _segmentPage(
    BuildContext context, {
    required _CalendarSnapshot snapshot,
    required _Segment segment,
    required String? kind,
    required double inset,
    required bool television,
  }) {
    final allEntries = snapshot.bySegment[segment]!;
    final entries = kind == null
        ? allEntries
        : [
            for (final entry in allEntries)
              if (entry.kind == kind) entry,
          ];
    final summary = switch (segment) {
      _Segment.today => tr('今日已更新 {0} 部', [entries.length]),
      _Segment.week => tr('近7天上新 {0} 部', [entries.length]),
      _Segment.days14 => tr('近14天上新 {0} 部', [entries.length]),
      _Segment.upcoming => tr('即将上线 {0} 部', [entries.length]),
      _Segment.mine => tr('追剧 {0} 部', [entries.length]),
    };
    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      // 随 store 重建：行尾追剧胶囊切换后标签即时更新，
      // 行 element 复用、焦点不丢。
      child: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => ListView.builder(
          controller: _segmentScrolls.putIfAbsent(
            segment,
            ScrollController.new,
          ),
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
                  if (segment == _Segment.mine || segment == _Segment.upcoming)
                    TextButton.icon(
                      icon: const Icon(Icons.event_available_rounded, size: 18),
                      label: Text(tr('我的预约')),
                      onPressed: () =>
                          openPage(
                            context,
                            (_) => ReservePage(store: widget.store),
                          ).then((_) {
                            if (!mounted) return;
                            _snapshotDirty = true;
                            setState(() {});
                          }),
                    ),
                ],
              );
            }
            final entry = entries[index - 1];
            final form = AppScope.formFactorOf(context);
            final remote =
                form == FormFactor.pad || form == FormFactor.television;
            return _CalendarRow(
              entry: entry,
              segment: segment,
              status: _statusLine(entry, segment),
              reserved:
                  entry.reservation != null ||
                  snapshot.reservedIds.contains(entry.drama.id),
              television: television,
              store: widget.store,
              onReserve: () => unawaited(_reserve(entry)),
              // 非预约段 pad/TV 行尾快速追剧；即将上线段已有
              // 预约钮不重复，手机/PC 不加钮。
              followed: widget.store.isFavorite(entry.drama.id),
              onFollow: segment == _Segment.upcoming || !remote
                  ? null
                  : () => quickFollow(context, widget.store, entry.drama),
            );
          },
        ),
      ),
    );
  }
}

/// 横滑胶囊行（照发现页 CategoryTabs 范式）：单行可滚、
/// 选中自动滚入居中；TV 首胶囊可 autofocus，遥控左右移
/// 焦点时滚动行跟随焦点露出（Scrollable 默认行为）。
class _ChipRow extends StatefulWidget {
  const _ChipRow({
    required this.labels,
    required this.selected,
    required this.inset,
    required this.television,
    required this.onTap,
    this.autofocusFirst = false,
  });
  final List<String> labels;
  final int selected;
  final double inset;
  final bool television;
  final bool autofocusFirst;
  final ValueChanged<int> onTap;

  @override
  State<_ChipRow> createState() => _ChipRowState();
}

class _ChipRowState extends State<_ChipRow> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  @override
  void didUpdateWidget(covariant _ChipRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.labels.length != widget.labels.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    if (!mounted) return;
    final context = _keys[widget.selected]?.currentContext;
    if (context == null) return;
    unawaited(
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _keys.removeWhere((index, _) => index >= widget.labels.length);
    return SizedBox(
      height: widget.television ? V3.chipRowHeightTv : V3.chipRowHeight,
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: widget.inset),
        child: Row(
          children: [
            for (final (index, label) in widget.labels.indexed)
              Padding(
                padding: EdgeInsets.only(
                  right: index == widget.labels.length - 1 ? 0 : 8,
                ),
                child: KeyedSubtree(
                  key: _keys.putIfAbsent(index, GlobalKey.new),
                  child: FocusRing(
                    radius: 999,
                    child: ChoiceChip(
                      label: Text(label),
                      selected: index == widget.selected,
                      autofocus: widget.autofocusFirst && index == 0,
                      onSelected: (_) => widget.onTap(index),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 列表行（同排行榜 _RankRow 形态）：封面（集数角标 displayEpisodes>0
/// 才显、今日上新 NEW 角标）+ 标题 + 类型/上线日期状态行；
/// 即将上线段行尾带预约按钮。TV 遥控靠 FocusRing+InkWell 可达。
class _CalendarRow extends StatefulWidget {
  const _CalendarRow({
    required this.entry,
    required this.segment,
    required this.status,
    required this.reserved,
    required this.television,
    required this.store,
    required this.onReserve,
    this.followed,
    this.onFollow,
  });
  final _Entry entry;
  final _Segment segment;
  final String status;
  final bool reserved;
  final bool television;
  final LocalStore store;
  final VoidCallback onReserve;

  /// 行尾快速追剧（非预约段 pad/TV）：右键进钮、OK 切换。
  final bool? followed;
  final VoidCallback? onFollow;

  @override
  State<_CalendarRow> createState() => _CalendarRowState();
}

class _CalendarRowState extends State<_CalendarRow> {
  final _rowFocus = FocusNode(debugLabel: 'calendar-row');
  final _trailingFocus = FocusNode(debugLabel: 'calendar-trailing');

  @override
  void dispose() {
    _rowFocus.dispose();
    _trailingFocus.dispose();
    super.dispose();
  }

  /// 行尾钮（追剧/预约）在整行矩形内，几何遍历会排除
  /// 内嵌候选、右键落不到——显式段表：行右键进钮、钮
  /// 左键回行；钮上下冒泡页面 remotePageKey 走行列。
  /// 已预约钮禁用不拦截，右键交页面原地停。
  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final upcoming = widget.segment == _Segment.upcoming;
    final trailingEnabled =
        widget.onFollow != null || (upcoming && !widget.reserved);
    if (!trailingEnabled) return KeyEventResult.ignored;
    final intended = intendedFocusNode();
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        (_rowFocus.hasPrimaryFocus || intended == _rowFocus)) {
      focusSync(_trailingFocus);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        (_trailingFocus.hasPrimaryFocus || intended == _trailingFocus)) {
      focusSync(_rowFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final drama = entry.drama;
    final upcoming = widget.segment == _Segment.upcoming;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _onKey(event),
      child: FocusRing(
        radius: V3.radiusCard,
        child: InkWell(
          focusNode: _rowFocus,
          borderRadius: BorderRadius.circular(V3.radiusCard),
          focusColor: Colors.transparent,
          // 预约榜条目未上线，点击走预约不进详情报错；
          // 其余条目照常进详情。
          onTap: () => upcoming && entry.metric.isNotEmpty && !widget.reserved
              ? widget.onReserve()
              : openPage(
                  context,
                  (_) => DetailPage(store: widget.store, drama: drama),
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
                        width: widget.television ? 96 : 76,
                        height: widget.television ? 128 : 104,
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
                          fontSize: widget.television ? 18 : V3.fontCardTitle,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      if (widget.status.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          widget.status,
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
                    focusNode: _trailingFocus,
                    icon: Icon(
                      widget.reserved
                          ? Icons.event_available_rounded
                          : Icons.event_outlined,
                      size: 18,
                    ),
                    label: Text(widget.reserved ? tr('已预约') : tr('预约')),
                    onPressed: widget.reserved ? null : widget.onReserve,
                  ),
                ] else if (widget.onFollow != null) ...[
                  const SizedBox(width: 12),
                  FollowCapsuleButton(
                    followed: widget.followed ?? false,
                    onPressed: widget.onFollow!,
                    focusNode: _trailingFocus,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
