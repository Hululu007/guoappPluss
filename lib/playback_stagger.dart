import 'dart:async';

/// 开播后台任务错峰调度。
///
/// 开播约 5 秒是负载尖峰点：预载启动闸门（position>=5s）、
/// 下一季预热、周期进度保存、弹幕预取页会在同一 position
/// tick 附近扎堆启动，叠加当前集取流/解码，低内存盒子与
/// Python 站（同实例串行取链）最容易在这一刻卡顿/闪退。
/// 本调度器给后台任务一个可测的启动预算：任意两个经它
/// 启动的任务，启动时刻至少间隔 [interval]；同 key 重复
/// 调度只保留最后一次（进度 tick 反复触发不堆积）；优先级
/// 高的先占下一个预算槽。任务本身可并发跑完（错峰只管
/// 启动时刻，不管完成），用户主动操作不经这里、永远立即。
class StaggerScheduler {
  StaggerScheduler({
    this.interval = const Duration(milliseconds: 400),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// 相邻任务启动的最小间隔（启动预算）。
  final Duration interval;
  final DateTime Function() _now;

  final _pending = <String, _StaggeredTask>{};
  Timer? _timer;
  DateTime? _lastStartAt;
  var _sequence = 0;
  var _closed = false;

  /// 最近一次任务启动时刻（测试断言错峰间隔用）。
  DateTime? get lastStartAt => _lastStartAt;

  int get pendingCount => _pending.length;

  bool get isPending => _pending.isNotEmpty;

  /// 排一个后台任务。[minDelay] 是相对调用时刻的最早启动
  /// 延迟（如预热类任务主动让开开播尖峰）；实际启动还要
  /// 满足与上一个任务的 [interval] 间隔，取两者较晚者。
  /// [priority] 大者优先占槽，同优先级按调度顺序。
  void schedule(
    String key,
    FutureOr<void> Function() task, {
    Duration minDelay = Duration.zero,
    int priority = 0,
  }) {
    if (_closed) return;
    final existing = _pending[key];
    final earliest = _now().add(minDelay);
    _pending[key] = _StaggeredTask(
      task: task,
      // 同 key 合并只换任务、不推迟最早启动时刻：进度 tick
      // 每秒反复调度同一预热任务时，推迟会让它永远轮不上。
      earliest: existing != null && existing.earliest.isBefore(earliest)
          ? existing.earliest
          : earliest,
      priority: priority,
      sequence: existing?.sequence ?? _sequence++,
    );
    _arm();
  }

  void cancel(String key) {
    if (_pending.remove(key) != null) _arm();
  }

  void cancelAll() {
    _pending.clear();
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _closed = true;
    cancelAll();
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    if (_closed || _pending.isEmpty) return;
    final now = _now();
    var wakeAt = _nextTask().earliest;
    final last = _lastStartAt;
    if (last != null) {
      final budgetAt = last.add(interval);
      if (budgetAt.isAfter(wakeAt)) wakeAt = budgetAt;
    }
    final delay = wakeAt.difference(now);
    _timer = Timer(delay.isNegative ? Duration.zero : delay, _fire);
  }

  _StaggeredTask _nextTask() {
    _StaggeredTask? best;
    for (final task in _pending.values) {
      if (best == null ||
          task.priority > best.priority ||
          (task.priority == best.priority && task.sequence < best.sequence)) {
        best = task;
      }
    }
    return best!;
  }

  void _fire() {
    _timer = null;
    if (_closed || _pending.isEmpty) return;
    // 定时器到点但预算/最早时刻还没到（时钟注入或同 tick
    // 新任务改了 earliest）：重新排，不提前启动。
    final now = _now();
    final next = _nextTask();
    final last = _lastStartAt;
    if (now.isBefore(next.earliest) ||
        (last != null && now.isBefore(last.add(interval)))) {
      _arm();
      return;
    }
    final key = _pending.entries
        .firstWhere((entry) => identical(entry.value, next))
        .key;
    _pending.remove(key);
    _lastStartAt = now;
    // 后台任务失败不能冒泡成未处理异步错误拖垮播放。
    try {
      final result = next.task();
      if (result is Future<void>) result.ignore();
    } catch (_) {}
    _arm();
  }
}

class _StaggeredTask {
  const _StaggeredTask({
    required this.task,
    required this.earliest,
    required this.priority,
    required this.sequence,
  });

  final FutureOr<void> Function() task;
  final DateTime earliest;
  final int priority;
  final int sequence;
}
