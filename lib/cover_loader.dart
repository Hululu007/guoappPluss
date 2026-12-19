import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';

/// 一次封面请求句柄。同一封面（仓储实例 + id + cover）的
/// 并发请求共享同一个 [_CoverJob]，每个调用方拿自己的
/// 句柄：取消只摘掉自己，不影响其他等待者，也不再像旧
/// 实现那样每个句柄各占一个限流名额、各发一遍仓储请求。
class CoverRequest {
  CoverRequest._(this._job, {required bool forceWaiter})
    : _forceWaiter = forceWaiter {
    // 取消/失败时若已无人监听（控件已 dispose、FutureBuilder
    // 已换新 future），错误不能变成未处理异步错误；ignore
    // 只兜底，真等待者照常收到结果或错误。
    _result.future.ignore();
  }

  final _CoverJob _job;

  /// 本等待者要求 force 结果、且加入时普通请求已在途：
  /// 本轮普通结果不发给它，普通轮结束后 job 自动补跑
  /// 一轮 force 再交付（见 [_CoverJob._settle]）。
  final bool _forceWaiter;

  final _result = Completer<CoverAsset>();
  bool _cancelled = false;

  Future<CoverAsset> get asset => _result.future;

  /// 取消本等待者：asset 立即以 StateError 完成，永不
  /// 悬空（旧实现取消排队/延迟中的请求后 completer 永不
  /// 完成，await 它的人挂死）。job 还有其他等待者则照常
  /// 跑；最后一个等待者取消且 job 未开跑时整 job 摘除，
  /// 已开跑则让它跑完（仓储侧结果照常入缓存），只是
  /// 结果无人接收。
  void cancel() {
    if (_cancelled || _result.isCompleted) return;
    _cancelled = true;
    _job._detach(this);
    _result.completeError(StateError('Cover request cancelled'));
  }

  void _deliver(CoverAsset asset) {
    if (!_result.isCompleted) _result.complete(asset);
  }

  void _deliverError(Object error, StackTrace stackTrace) {
    if (!_result.isCompleted) _result.completeError(error, stackTrace);
  }
}

/// 同一封面的共享加载 job：限流队列里只占一个名额。
///
/// force 与普通并发的口径（不重复并发请求、不丢 force
/// 语义、不丢结果）：
/// - 普通在途（延迟/排队未开跑）时 force 加入：原地升级
///   为 force，一轮请求，所有等待者拿 force 结果；
/// - 普通已开跑时 force 加入：不能把已发出的普通请求
///   改成 force，也不再并发发第二路；force 等待者挂起，
///   普通轮一结束 job 立即补跑 force 轮交付给它；
/// - force 在途时普通加入：直接共享 force 结果；
/// - 同类并发（普通+普通、force+force）：共享一轮。
class _CoverJob {
  _CoverJob(this.key, this.repository, this.drama, {required this.force});

  final String key;
  final AppRepository repository;

  /// 开跑时用的剧目信息；force 等待者加入时换成 force
  /// 调用方的最新一份（重试常带刷新后的元数据）：未开跑
  /// 本轮就用它，普通轮已开跑则补跑轮用它，不能拿普通
  /// 轮的陈旧元数据补跑。
  Drama drama;

  /// 下一轮（或当前轮）是否 force。未开跑时可被升级。
  bool force;

  final _waiters = <CoverRequest>{};
  Timer? _delay;

  /// 已进限流队列（_waiting）或正在跑；延迟中为 false。
  bool _queued = false;
  bool _running = false;

  /// 当前这一轮是否 force（开跑时定格，force 等待者据此
  /// 判断本轮结果能否满足自己）。
  bool _runForce = false;

  /// 已终局（结果已交付、已从 inflight 表摘除）。
  bool _done = false;

  void _detach(CoverRequest request) {
    _waiters.remove(request);
    if (_waiters.isNotEmpty || _done) return;
    // 无人等待：未开跑的 job 直接摘除，别占队列名额、
    // 别让后来者加入一个永不开跑的 job 悬空等待；已
    // 开跑的留着跑完（后来者仍可加入共享结果，force
    // 后来者走补跑口径），终局时自行摘表。
    if (!_running) CoverLoader._discard(this);
  }

  void _run() {
    _queued = false;
    _running = true;
    _runForce = force;
    CoverLoader._running++;
    final Future<CoverAsset> future;
    try {
      future = repository.cover(drama, force: force);
    } catch (error, stackTrace) {
      // 仓储同步抛错（旧实现在此漏记 _running、整条队列
      // 卡死且 completer 悬空）：按本轮失败交付并继续排水。
      _settle(error: error, stackTrace: stackTrace);
      return;
    }
    future.then(
      (asset) => _settle(asset: asset),
      onError: (Object error, StackTrace stackTrace) =>
          _settle(error: error, stackTrace: stackTrace),
    );
  }

  void _settle({CoverAsset? asset, Object? error, StackTrace? stackTrace}) {
    _running = false;
    CoverLoader._running--;
    // 普通轮结束且仍有 force 等待者：补跑 force 轮。
    // force 等待者已全部取消则不补跑，不做无主请求。
    final forceWaiters = _waiters.where((w) => w._forceWaiter).toList();
    if (!_runForce && forceWaiters.isNotEmpty) {
      force = true;
      // 本轮结果只交付普通等待者；force 等待者留到补跑轮。
      final normalWaiters = _waiters
          .where((w) => !w._forceWaiter)
          .toList();
      _waiters.removeAll(normalWaiters);
      _deliverAll(normalWaiters, asset, error, stackTrace);
      // 补跑不走突发延迟（已等完一轮），直接回队列尾
      // （最新优先口径下排在最前），仍受并发上限约束。
      _queued = true;
      CoverLoader._waiting.add(this);
      CoverLoader._drain();
      return;
    }
    _done = true;
    // 先摘 inflight 表再交付：等待者在结果回调里立刻
    // 重发同封面（失败重试）时拿到新 job，而不是加入
    // 这个已终局 job 拿到同一份旧结果/旧错误。
    CoverLoader._forget(this);
    final waiters = _waiters.toList();
    _waiters.clear();
    _deliverAll(waiters, asset, error, stackTrace);
    CoverLoader._drain();
  }

  void _deliverAll(
    List<CoverRequest> waiters,
    CoverAsset? asset,
    Object? error,
    StackTrace? stackTrace,
  ) {
    for (final waiter in waiters) {
      if (error != null) {
        waiter._deliverError(error, stackTrace ?? StackTrace.current);
      } else {
        waiter._deliver(asset!);
      }
    }
  }
}

abstract final class CoverLoader {
  static const _limit = 6;
  static const _delay = Duration(milliseconds: 150);
  static final _waiting = <_CoverJob>[];

  /// 在途 job 表：键含仓储实例身份，不同仓储不串结果。
  static final _inflight = <String, _CoverJob>{};
  static var _running = 0;
  static var _recent = 0;
  static Timer? _recentTimer;
  static bool _draining = false;

  static Future<CoverAsset>? cached(AppRepository repository, Drama drama) =>
      repository.coverCached(drama) ? repository.cover(drama) : null;

  /// [force] 透传给仓储（封面重试绕过已知路径/旧 inflight），
  /// 仍走同一限流队列，不因重试绕开并发上限。同封面并发
  /// 请求共享 job，force/普通合并口径见 [_CoverJob]。
  static CoverRequest request(
    AppRepository repository,
    Drama drama, {
    bool force = false,
  }) {
    final key =
        '${identityHashCode(repository)}\u0000${drama.id}\u0000${drama.cover}';
    final existing = _inflight[key];
    if (existing != null && !existing._done) {
      if (force) {
        // force 等待者带最新剧目信息：无论未开跑升级、
        // 还是普通轮已开跑等补跑，下一轮 force 都用这
        // 一份，不拿陈旧元数据补跑（补跑语义本身保留：
        // 已发出的普通请求改不了 force，只能等它结束
        // 再补跑一轮，不能省、不能并发第二路）。
        existing.drama = drama;
        if (!existing.force && !existing._running) {
          // 未开跑：原地升级 force，一轮请求交付全部。
          existing.force = true;
        }
      }
      final request = CoverRequest._(
        existing,
        // 普通轮已在跑时 force 等待者等补跑轮；其余情况
        // （未开跑已升级、或当前轮本就是 force）本轮结果
        // 即满足 force。
        forceWaiter: force && existing._running && !existing._runForce,
      );
      existing._waiters.add(request);
      return request;
    }
    final job = _CoverJob(key, repository, drama, force: force);
    _inflight[key] = job;
    final request = CoverRequest._(job, forceWaiter: false);
    job._waiters.add(request);
    // 突发节流只按新 job 记账：共享加入不算新请求，
    // 不把后来者无谓延迟。首个 job 立即发，窗口内其余
    // job 延迟一小会儿，滚动中已离屏的封面来得及取消。
    final idle = _recent == 0;
    _recent++;
    (_recentTimer ??= Timer(const Duration(milliseconds: 200), () {
      _recent = 0;
      _recentTimer = null;
    }));
    if (idle) {
      job._queued = true;
      _waiting.add(job);
      _drain();
    } else {
      job._delay = Timer(_delay, () {
        job._delay = null;
        if (job._done) return;
        if (job._waiters.isEmpty) {
          _discard(job);
          return;
        }
        job._queued = true;
        _waiting.add(job);
        _drain();
      });
    }
    return request;
  }

  /// 无人等待且未开跑的 job 摘除：取消延迟、移出队列与
  /// inflight 表，后来者重新建 job，不加入死 job。
  static void _discard(_CoverJob job) {
    job._done = true;
    job._delay?.cancel();
    job._delay = null;
    if (job._queued) {
      job._queued = false;
      _waiting.remove(job);
    }
    _forget(job);
  }

  static void _forget(_CoverJob job) {
    if (identical(_inflight[job.key], job)) _inflight.remove(job.key);
  }

  static void _drain() {
    // 同步抛错的 job 在 _run 里直接 _settle 并回调 _drain：
    // 重入时只置位让外层循环继续，避免深队列递归爆栈。
    if (_draining) return;
    _draining = true;
    try {
      while (_running < _limit && _waiting.isNotEmpty) {
        // 最新优先：滚动中刚进屏的封面先加载，旧的排队
        // job 多半已离屏会被取消摘除。
        final next = _waiting.removeLast();
        if (next._done || next._waiters.isEmpty) {
          // 无主 job 不开跑（取消时已摘除，这里兜底），
          // 顺手摘表免得后来者加入死 job。
          if (!next._done) _discard(next);
          continue;
        }
        next._run();
      }
    } finally {
      _draining = false;
    }
  }
}
