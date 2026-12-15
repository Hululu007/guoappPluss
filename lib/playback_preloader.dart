import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';

typedef PreloadTarget = ({
  Drama drama,
  Episode episode,
  int quality,
  bool online,

  /// 距当前集的集数距离（1=下一集）：Go 侧按距离分配预取
  /// 预算，近集深预取保无缝、远集只取起播首段。
  int distance,
});

typedef _Slot = ({PlaybackPlan plan, DateTime expires});

/// 播放前的地址与片段预取。
///
/// 参考 fongmi 的预加载思路：真正看进去之后才值得准备下一批。
/// 滚动窗口：当前集之后 5 集（另留一槽给下一季首集）逐集
/// 串行解析入槽，播一集窗口前移补一集；窗口外的槽位与在途
/// 解析在 prepareMany 时释放/取消，跳集到窗口外即按新位置
/// 重建。切集时按集号直接命中槽位，用完即释放。
class PlaybackPreloader extends ChangeNotifier {
  PlaybackPreloader(
    this.repository, {
    DateTime Function()? now,
    this.isIncognito,
    this.maxDepth = windowDepth,
  }) : _now = now ?? DateTime.now;

  final AppRepository repository;
  final DateTime Function() _now;
  final bool Function(String source)? isIncognito;

  /// 预载深度上限（距当前集的最大距离）：模块/红果滚动
  /// 窗口 5 集；Python 爬虫站传 1，只备下一集，逐集取链
  /// 不并发、不连跑远集（对齐 FongMi 按需调用）。
  final int maxDepth;

  /// 同时驻留的预载槽位上限：滚动窗口 5 集 + 下一季首集。
  /// 下一集被 standby/队列取走后不在槽内，实际驻留更少。
  static const int capacity = 6;

  /// 滚动窗口深度：当前集之后准备的集数。
  static const int windowDepth = 5;

  final Map<String, _Slot> _slots = {};

  /// 每槽过期定时器：凭证到期主动丢弃释放，不只靠 take/ready
  /// 时 _prune（暂停久了没人访问，过期计划一直占会话）。
  final Map<String, Timer> _slotTimers = {};
  List<PreloadTarget> _queue = const [];
  Timer? _delay;

  /// 正在延迟/解析中的目标 key；目标集变化时据此取消旧预载，
  /// 不能让已切走的集继续占槽位与带宽。
  String? _activeKey;

  /// 失败冷却按目标 key 记：下一集解析失败不能把排在后面的
  /// 下一季首集一起堵 30 秒、反复失败就永远备不上。
  final Map<String, DateTime> _retryByKey = {};
  int _generation = 0;
  bool _closed = false, loading = false;

  /// 上一集预载解析的启动时刻：滚动窗口逐集启动间隔预算
  /// （见 _pump），开播 5 秒闸门打开后 5 集解析不在同一
  /// tick 连环启动叠加负载尖峰。
  DateTime? _lastStartAt;

  /// 相邻两集预载解析的最小启动间隔。下一集（distance=1）
  /// 首启仍是固定 120ms 让路当前取流，不受预算推迟——
  /// 无缝衔接优先；远集逐集错开启动。
  static const startInterval = Duration(milliseconds: 300);

  /// 在途（含延迟期）：闸门抖动时不能取消，否则预载永远备不好。
  bool get busy => loading || _delay != null;
  String error = '';

  void _record(String source, String message) {
    if (isIncognito?.call(source) == true) return;
    unawaited(
      repository
          .recordVideoDiagnostic(message, source: source)
          .catchError((Object _) {}),
    );
  }

  void _release(PlaybackPlan plan) =>
      unawaited(repository.release(plan.session).catchError((Object _) {}));

  void _cancelSlotTimer(String key) => _slotTimers.remove(key)?.cancel();

  void _prune() {
    _slots.removeWhere((key, slot) {
      if (_now().isBefore(slot.expires)) return false;
      _cancelSlotTimer(key);
      _release(slot.plan);
      return true;
    });
  }

  bool get ready {
    _prune();
    return _slots.isNotEmpty;
  }

  /// 已入槽集数（不含被 standby/队列取走的下一集）。
  int get slotCount {
    _prune();
    return _slots.length;
  }

  String get status {
    _prune();
    final count = _slots.length;
    if (count > 1) return tr('接下来 {0} 集已准备', [count]);
    if (count == 1) {
      final slot = _slots.values.first;
      final bytes = slot.plan.prefetchedBytes;
      return slot.plan.local
          ? tr('下一集已下载')
          : bytes > 0
          ? tr('下一集已准备 · 预取 {0} KB', [(bytes / 1024).ceil()])
          : tr('下一集播放地址已准备');
    }
    if (loading || _delay != null) {
      return maxDepth <= 1 ? tr('正在准备下一集') : tr('正在准备接下来几集');
    }
    if (error.isNotEmpty) return tr('下一集预加载暂不可用，切集时会重新获取');
    return maxDepth <= 1 ? tr('开播后准备下一集') : tr('开播后滚动准备接下来 5 集');
  }

  String _key(Drama drama, Episode episode, int quality, bool online) =>
      '${drama.id}\u0000${episode.number}\u0000$quality\u0000$online';

  /// 排一批要预载的分集，重复调用会以新的顺序覆盖队列（已解析的槽位保留）。
  void prepareMany(List<PreloadTarget> targets) {
    if (_closed) return;
    _prune();
    final seen = <String>{};
    final queue = <PreloadTarget>[];
    for (final target in targets) {
      // 深度封顶兜底：Python 站 maxDepth=1，远集目标直接
      // 丢弃不排队（会话层已封顶，这里防调用方漏封）。
      if (target.distance > maxDepth) continue;
      final key = _key(
        target.drama,
        target.episode,
        target.quality,
        target.online,
      );
      // 在途目标不重复排队：进度 tick 反复 prepareMany 时
      // 同一集只 start 一次，完成后入槽；重复排队会在
      // 在途被取消/失败后立刻同集再 start 一遍。
      if (seen.add(key) &&
          !_slots.containsKey(key) &&
          !(busy && key == _activeKey)) {
        queue.add(target);
      }
    }
    // 播放进度/缓冲 tick 会反复以相同目标调用：目标已全部
    // 入槽且无在途时直接返回，不再每 tick 重建队列并
    // notifyListeners 触发 _prime 与 UI 监听连锁刷新。
    if (queue.isEmpty &&
        !busy &&
        _queue.isEmpty &&
        seen.length == _slots.length &&
        seen.containsAll(_slots.keys)) {
      return;
    }
    // 目标集之外的槽位与在途预载都是旧集的：释放/取消，
    // 否则切集、改清晰度后旧计划还占着 2 个槽位，
    // 新的下一集反而被淘汰或排不上。
    _slots.removeWhere((key, slot) {
      if (seen.contains(key)) return false;
      _cancelSlotTimer(key);
      _release(slot.plan);
      return true;
    });
    if (_activeKey != null && !seen.contains(_activeKey)) {
      _generation++;
      _delay?.cancel();
      _delay = null;
      if (loading) {
        unawaited(repository.cancelPreload().catchError((Object _) {}));
      }
      loading = false;
      _activeKey = null;
    }
    _queue = queue;
    if (_queue.isEmpty) {
      if (!loading && _delay == null) notifyListeners();
      return;
    }
    _pump();
  }

  /// 只保留目标集的槽位/在途解析，窗外一律释放/取消，
  /// 但不新排解析：弱网收窗口时用，不能一边收一边新解析
  /// 近集与当前集抢带宽（近集下个健康 tick 自然补排）。
  void retainOnly(List<PreloadTarget> targets) {
    if (_closed) return;
    _prune();
    final seen = {
      for (final target in targets)
        _key(target.drama, target.episode, target.quality, target.online),
    };
    var changed = false;
    _slots.removeWhere((key, slot) {
      if (seen.contains(key)) return false;
      _cancelSlotTimer(key);
      _release(slot.plan);
      changed = true;
      return true;
    });
    final queue = [
      for (final target in _queue)
        if (seen.contains(
          _key(target.drama, target.episode, target.quality, target.online),
        ))
          target,
    ];
    if (queue.length != _queue.length) changed = true;
    _queue = queue;
    if (_activeKey != null && !seen.contains(_activeKey)) {
      _generation++;
      _delay?.cancel();
      _delay = null;
      if (loading) {
        unawaited(repository.cancelPreload().catchError((Object _) {}));
      }
      loading = false;
      _activeKey = null;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void prepare(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    int distance = 1,
  }) => prepareMany([
    (
      drama: drama,
      episode: episode,
      quality: quality,
      online: online,
      distance: distance,
    ),
  ]);

  void _pump() {
    if (_closed || loading || _delay != null || _queue.isEmpty) return;
    final pending = _queue.where((target) {
      final key = _key(
        target.drama,
        target.episode,
        target.quality,
        target.online,
      );
      if (_slots.containsKey(key)) return false;
      final retryAt = _retryByKey[key];
      return retryAt == null || !_now().isBefore(retryAt);
    }).toList();
    if (pending.isEmpty) {
      // 全在冷却中时保留队列：播放进度 tick 会再 prepareMany
      // 重新 _pump，冷却一过自动重试；全已入槽才清队列。
      final allSlotted = _queue.every(
        (target) => _slots.containsKey(
          _key(target.drama, target.episode, target.quality, target.online),
        ),
      );
      if (allSlotted) {
        _queue = const [];
        notifyListeners();
      }
      return;
    }
    final target = pending.first;
    final targetKey = _key(
      target.drama,
      target.episode,
      target.quality,
      target.online,
    );
    _activeKey = targetKey;
    final ticket = _generation;
    var delay = const Duration(milliseconds: 120);
    final lastStart = _lastStartAt;
    if (lastStart != null && target.distance > 1) {
      final budgetDelay = lastStart.add(startInterval).difference(_now());
      if (budgetDelay > delay) delay = budgetDelay;
    }
    _delay = Timer(delay, () async {
      _lastStartAt = _now();
      _delay = null;
      loading = true;
      _record(
        target.drama.source,
        'preload start episode=${target.episode.number}',
      );
      notifyListeners();
      try {
        final plan = await repository.preload(
          target.drama,
          target.episode,
          quality: target.quality,
          online: target.online,
          distance: target.distance,
        );
        if (_closed || ticket != _generation) {
          if (plan != null) await repository.release(plan.session);
          return;
        }
        if (plan == null || plan.url.isEmpty) throw AppFailure(tr('未取得预加载结果'));
        var expires = _now().add(const Duration(minutes: 8));
        if (plan.expiresAt > 0) {
          final authorizationExpiry = DateTime.fromMillisecondsSinceEpoch(
            plan.expiresAt,
          ).subtract(const Duration(seconds: 5));
          if (authorizationExpiry.isBefore(expires)) {
            expires = authorizationExpiry;
          }
        }
        if (!expires.isAfter(_now())) {
          _release(plan);
          throw AppFailure(tr('下一集播放凭证即将过期'));
        }
        // 成功后才淘汰最旧槽位：解析失败不能把已备好的
        // 下一集先丢掉。正常路径槽位只含目标集、不会超限，
        // 这里只是上限兜底。
        while (_slots.length >= capacity && !_slots.containsKey(targetKey)) {
          final oldest = _slots.keys.first;
          final slot = _slots.remove(oldest);
          _cancelSlotTimer(oldest);
          if (slot != null) _release(slot.plan);
        }
        _slots[targetKey] = (plan: plan, expires: expires);
        // expires 已是 min(8 分钟, 凭证 expiresAt-5s)；挂定时器
        // 到期主动丢弃，_syncPreload 下一轮会重新解析排新鲜的。
        _cancelSlotTimer(targetKey);
        _slotTimers[targetKey] = Timer(expires.difference(_now()), () {
          _slotTimers.remove(targetKey);
          final slot = _slots.remove(targetKey);
          if (slot == null || _closed) return;
          _release(slot.plan);
          notifyListeners();
        });
        _queue = [
          for (final item in _queue)
            if (_key(item.drama, item.episode, item.quality, item.online) !=
                _key(
                  target.drama,
                  target.episode,
                  target.quality,
                  target.online,
                ))
              item,
        ];
        error = '';
        _retryByKey.remove(targetKey);
        _record(
          target.drama.source,
          'preload ready episode=${target.episode.number} '
          'prefetched_bytes=${plan.prefetchedBytes} local=${plan.local} '
          'queued=${_slots.length}',
        );
      } catch (failure) {
        if (_closed || ticket != _generation) return;
        error = failure.toString();
        _record(
          target.drama.source,
          'preload failed episode=${target.episode.number} error=$error',
        );
        final retryAt = failure is AppFailure ? failure.retryAt : null;
        final now = _now();
        _retryByKey[targetKey] = retryAt != null && retryAt.isAfter(now)
            ? retryAt
            : now.add(const Duration(seconds: 8));
      } finally {
        if (!_closed && ticket == _generation) {
          loading = false;
          if (_activeKey == targetKey) _activeKey = null;
          notifyListeners();
          _pump();
        }
      }
    });
    notifyListeners();
  }

  PlaybackPlan? take(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) {
    _prune();
    final key = _key(drama, episode, quality, online);
    final slot = _slots.remove(key);
    _cancelSlotTimer(key);
    if (slot != null) {
      _queue = [
        for (final item in _queue)
          if (_key(item.drama, item.episode, item.quality, item.online) != key)
            item,
      ];
    }
    return slot?.plan;
  }

  /// 目标集是否正在预载（延迟/解析中）。
  bool isActiveFor(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) => _activeKey == _key(drama, episode, quality, online) && busy;

  /// 切集时若目标集正在预载，等它完成直接用，不取消后
  /// 重新解析一遍（无缝衔接最常见的加载来源）。超时返回
  /// null，调用方走正常解析；超时本身不取消预载——Go 侧
  /// 预取预算 15 秒，12 秒等不到就先正常解析，在途预载
  /// 继续跑完入槽，后续 prepareMany 会清掉用不上的槽位。
  Future<PlaybackPlan?> takeOrWait(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final key = _key(drama, episode, quality, online);
    final deadline = _now().add(timeout);
    while (_activeKey == key && busy && _now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final plan = take(drama, episode, quality: quality, online: online);
      if (plan != null) return plan;
    }
    return take(drama, episode, quality: quality, online: online);
  }

  void pause() {
    final changed = loading || _delay != null || _queue.isNotEmpty;
    _generation++;
    _delay?.cancel();
    _delay = null;
    _activeKey = null;
    _queue = const [];
    if (loading) {
      unawaited(repository.cancelPreload().catchError((Object _) {}));
    }
    loading = false;
    if (changed && !_closed) notifyListeners();
  }

  void clear() {
    pause();
    for (final timer in _slotTimers.values) {
      timer.cancel();
    }
    _slotTimers.clear();
    for (final slot in _slots.values) {
      _release(slot.plan);
    }
    _slots.clear();
    _retryByKey.clear();
    error = '';
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    clear();
    super.dispose();
  }
}
