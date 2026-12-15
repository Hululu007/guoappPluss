import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'app_language.dart';

/// PC Python 爬虫子进程宿主。
///
/// PC（Windows/macOS/Linux）：内置离线 Python 包随 App 分发
/// （scripts/build_python_runtime.py 生成，Windows/Linux 为
/// python-runtime/，macOS universal 包双架构各一份
/// python-runtime-arm64/ 与 python-runtime-x64/，含解释器、
/// bs4/Crypto/pyquery/lxml/requests/json5 依赖与 host/ 共享源码），
/// Dart 起子进程跑 desktop_host.py，stdin/stdout JSON-lines 通信，
/// 与安卓 Chaquopy 同一份 spider_runner/base.spider 协议。
/// iOS/iPad 无 Python 运行时，Python 站点在本机明确标注跳过。
///
/// 安全：.py 是任意代码，PC 子进程以当前用户权限运行。

class PythonSpiderHostFailure implements Exception {
  const PythonSpiderHostFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 内置运行时定位结果：解释器 + 宿主脚本。
class PythonRuntimeLocation {
  const PythonRuntimeLocation(this.executable, this.hostScript, this.bundled);
  final String executable;
  final String hostScript;

  /// true=随包内置离线运行时；false=系统 Python（开发兜底）。
  final bool bundled;
}

bool get isDesktopPlatform =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// macOS 进程架构对应的运行时目录后缀：universal 包双架构各带
/// 一份运行时，按当前进程实际运行的切片选（Rosetta 下跑 x64
/// 切片就选 x64）；非 macOS 返回 null，走无后缀 python-runtime。
String? pythonRuntimeArchSuffix(Abi abi) => switch (abi) {
  Abi.macosArm64 => 'arm64',
  Abi.macosX64 => 'x64',
  _ => null,
};

/// 候选运行时根目录：环境变量覆盖（开发）→ 本架构目录
/// （macOS：python-runtime-arm64/x64，可执行文件旁与 .app
/// Resources 各一）→ 无后缀 python-runtime（Windows/Linux
/// 正式包与旧 macOS 包兜底）。运行时随包内置，不再单独下载/后装。
List<String> pythonRuntimeCandidates({String? exeDir, Abi? abi}) {
  final dir = exeDir ?? File(Platform.resolvedExecutable).parent.path;
  final suffix = pythonRuntimeArchSuffix(abi ?? Abi.current());
  return [
    if ((Platform.environment['CANDY_PYTHON_RUNTIME'] ?? '').isNotEmpty)
      Platform.environment['CANDY_PYTHON_RUNTIME']!,
    if (suffix != null) ...[
      '$dir/python-runtime-$suffix',
      '$dir/../Resources/python-runtime-$suffix',
    ],
    '$dir/python-runtime',
    '$dir/../Resources/python-runtime',
  ];
}

PythonRuntimeLocation? locatePythonRuntime({List<String>? candidates}) {
  for (final root in candidates ?? pythonRuntimeCandidates()) {
    final host = File('$root/host/desktop_host.py');
    if (!host.existsSync()) continue;
    for (final exe in [
      '$root/python.exe',
      '$root/bin/python3',
      '$root/python3',
      '$root/python',
    ]) {
      if (File(exe).existsSync()) {
        return PythonRuntimeLocation(exe, host.path, true);
      }
    }
  }
  // 开发兜底：系统 Python + 仓库共享源码（CANDY_PYTHON_HOST 指定
  // desktop_host.py 路径）。正式包不应走到这里，缺内置运行时
  // 应明确报错重装，而不是悄悄用系统环境（依赖版本不可控）。
  final devHost = Platform.environment['CANDY_PYTHON_HOST'] ?? '';
  if (devHost.isNotEmpty && File(devHost).existsSync()) {
    return PythonRuntimeLocation(
      Platform.isWindows ? 'python' : 'python3',
      devHost,
      false,
    );
  }
  return null;
}

/// 同站连续超时熔断状态机（与安卓 SpiderCircuitBreaker 同口径）：
/// 连续 [threshold] 次超时后打开 [cooldown]，期间快速失败；
/// 冷却到期只放一个探针，探针成功关闭、超时/失败重新打开。
/// 非超时失败不计数；成功清零。clock 可注入便于测试。
class SpiderCircuitBreaker {
  SpiderCircuitBreaker({
    this.threshold = 3,
    this.cooldown = const Duration(seconds: 60),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final int threshold;
  final Duration cooldown;
  final DateTime Function() _clock;
  final _states = <String, _BreakerState>{};

  bool tryAcquire(String key) {
    final state = _states[key];
    if (state == null) return true;
    final now = _clock();
    if (state.openUntil != null && state.openUntil!.isAfter(now)) {
      return false;
    }
    if (state.openUntil != null) {
      if (state.probeInFlight) return false;
      state.probeInFlight = true;
    }
    return true;
  }

  void recordSuccess(String key) => _states.remove(key);

  void recordTimeout(String key) {
    final state = _states.putIfAbsent(key, _BreakerState.new);
    state.probeInFlight = false;
    state.consecutiveTimeouts++;
    if (state.consecutiveTimeouts >= threshold) {
      state.openUntil = _clock().add(cooldown);
    }
  }

  /// 非超时失败：普通状态不计数；探针失败重新打开熔断。
  void recordFailure(String key) {
    final state = _states[key];
    if (state != null && state.probeInFlight) {
      state.probeInFlight = false;
      state.openUntil = _clock().add(cooldown);
    }
  }

  /// 已放行但未真正执行（队列满/排队过期）时释放探针名额。
  void release(String key) {
    _states[key]?.probeInFlight = false;
  }

  Duration cooldownRemaining(String key) {
    final openUntil = _states[key]?.openUntil;
    if (openUntil == null) return Duration.zero;
    final remaining = openUntil.difference(_clock());
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

class _BreakerState {
  var consecutiveTimeouts = 0;
  DateTime? openUntil;
  var probeInFlight = false;
}

/// 有界等待队列门：等待数到顶后新请求快速失败，不无限排队
/// 等满超时。leave 与成功的 tryEnter 一一对应。
class SpiderQueueGate {
  SpiderQueueGate(this.capacity);

  final int capacity;
  var _waiting = 0;

  int get waiting => _waiting;

  bool tryEnter() {
    if (_waiting >= capacity) return false;
    _waiting++;
    return true;
  }

  void leave() {
    if (_waiting > 0) _waiting--;
  }
}

/// 站点亲和槽位：同一站点恒定落同一 worker 进程，保住进程内
/// 实例状态（登录 token/缓存）；FNV-1a 稳定哈希，不依赖
/// String.hashCode 的运行期实现。
int spiderAffinitySlot(String key, int workerCount) {
  var hash = 0x811c9dc5;
  for (final unit in key.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash % workerCount;
}

class _PendingRequest {
  _PendingRequest({
    required this.id,
    required this.slot,
    required this.breakerKey,
    required this.payload,
  });

  final int id;
  final int slot;
  final String breakerKey;
  final Map<String, Object?> payload;
  final completer = Completer<Object?>();
  Timer? timer;
  var dispatched = false;
}

class _PythonWorker {
  Process? process;
  StreamSubscription<String>? stdoutSub;
  Completer<void>? ready;
  Future<void>? starting;
  _PendingRequest? current;

  bool get busy => current != null;
}

/// PC 子进程宿主客户端：多进程池隔离（默认 3 个 worker），
/// 同站亲和同一进程保实例状态；单次调用超时只杀所在进程，
/// 其他站的在飞/排队请求不受连坐（此前单进程串行：一站
/// 死循环，排队请求全部等满 60 秒后随杀进程一起失败）。
/// 等待队列有界快速失败，同站连续超时熔断。
class DesktopPythonSpiderHost {
  DesktopPythonSpiderHost({
    PythonRuntimeLocation? location,
    int workerCount = 3,
    int queueCapacity = 32,
    SpiderCircuitBreaker? circuitBreaker,
  }) : _location = location,
       _workers = List.generate(
         workerCount < 1 ? 1 : workerCount,
         (_) => _PythonWorker(),
       ),
       _gate = SpiderQueueGate(queueCapacity),
       _breaker = circuitBreaker ?? SpiderCircuitBreaker();

  PythonRuntimeLocation? _location;
  final List<_PythonWorker> _workers;
  final SpiderQueueGate _gate;
  final SpiderCircuitBreaker _breaker;
  final _queue = <_PendingRequest>[];
  var _nextId = 1;
  var _disposed = false;

  bool get available => (_location ??= locatePythonRuntime()) != null;
  bool get bundled => _location?.bundled ?? false;

  Future<void> _ensureStarted(_PythonWorker worker) {
    if (worker.process != null) return Future.value();
    return worker.starting ??= _start(worker).whenComplete(
      () => worker.starting = null,
    );
  }

  Future<void> _start(_PythonWorker worker) async {
    final location = _location ??= locatePythonRuntime();
    if (location == null) {
      throw PythonSpiderHostFailure(
        tr('本机缺少内置 Python 运行时，请重装应用后重试'),
      );
    }
    final Process process;
    try {
      process = await Process.start(
        location.executable,
        ['-u', location.hostScript],
        environment: {
          ...Platform.environment,
          'PYTHONUTF8': '1',
          'PYTHONDONTWRITEBYTECODE': '1',
        },
      );
    } catch (_) {
      throw PythonSpiderHostFailure(tr('内置 Python 运行时启动失败，请重装应用后重试'));
    }
    worker.process = process;
    final ready = Completer<void>();
    worker.ready = ready;
    worker.stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            final decoded = _tryJson(line);
            if (decoded is! Map) return;
            final id = decoded['id'];
            if (id == 0) {
              if (!ready.isCompleted) ready.complete();
              return;
            }
            final pending = worker.current;
            if (pending == null || pending.id != id) return;
            worker.current = null;
            pending.timer?.cancel();
            if (decoded['ok'] == true) {
              _breaker.recordSuccess(pending.breakerKey);
              if (!pending.completer.isCompleted) {
                pending.completer.complete(decoded['result']);
              }
            } else {
              _breaker.recordFailure(pending.breakerKey);
              if (!pending.completer.isCompleted) {
                pending.completer.completeError(
                  PythonSpiderHostFailure(
                    decoded['error']?.toString() ?? tr('Python 爬虫执行失败'),
                  ),
                );
              }
            }
            _pump(worker);
          },
          onDone: () => _onProcessGone(worker, process),
          onError: (_) => _onProcessGone(worker, process),
        );
    // 爬虫 print 与堆栈走 stderr，只留最近输出供排查，不进 UI。
    process.stderr.transform(utf8.decoder).listen((_) {}, onError: (_) {});
    unawaited(process.exitCode.then((_) => _onProcessGone(worker, process)));
    await ready.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        _kill(worker, process);
        throw PythonSpiderHostFailure(tr('内置 Python 运行时启动超时，请重装应用后重试'));
      },
    );
  }

  void _onProcessGone(_PythonWorker worker, Process process) {
    if (!identical(worker.process, process)) return;
    worker.process = null;
    unawaited(worker.stdoutSub?.cancel());
    worker.stdoutSub = null;
    final ready = worker.ready;
    worker.ready = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(
        PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
      );
    }
    final pending = worker.current;
    worker.current = null;
    if (pending != null && !pending.completer.isCompleted) {
      pending.timer?.cancel();
      _breaker.recordFailure(pending.breakerKey);
      pending.completer.completeError(
        PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
      );
    }
    _pump(worker);
  }

  void _kill(_PythonWorker worker, Process process) {
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {}
    _onProcessGone(worker, process);
  }

  /// 把本槽位队列头派给空闲 worker；其他槽位的请求不抢占，
  /// 保同站实例亲和。worker 忙或队列无本槽请求时无操作。
  void _pump(_PythonWorker worker) {
    if (_disposed || worker.busy) return;
    final slot = _workers.indexOf(worker);
    final index = _queue.indexWhere((pending) => pending.slot == slot);
    if (index < 0) return;
    final pending = _queue.removeAt(index);
    _gate.leave();
    pending.dispatched = true;
    worker.current = pending;
    unawaited(_dispatch(worker, pending));
  }

  Future<void> _dispatch(_PythonWorker worker, _PendingRequest pending) async {
    try {
      await _ensureStarted(worker);
    } catch (failure) {
      if (identical(worker.current, pending)) worker.current = null;
      pending.timer?.cancel();
      _breaker.recordFailure(pending.breakerKey);
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(
          failure is PythonSpiderHostFailure
              ? failure
              : PythonSpiderHostFailure(tr('内置 Python 运行时启动失败，请重装应用后重试')),
        );
      }
      _pump(worker);
      return;
    }
    // 启动期间已超时被摘除/杀进程：不再往死进程写请求。
    if (!identical(worker.current, pending) ||
        pending.completer.isCompleted) {
      return;
    }
    final process = worker.process;
    if (process == null) {
      worker.current = null;
      pending.timer?.cancel();
      _breaker.recordFailure(pending.breakerKey);
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        );
      }
      _pump(worker);
      return;
    }
    try {
      process.stdin.writeln(jsonEncode(pending.payload));
      await process.stdin.flush();
    } catch (_) {
      if (identical(worker.current, pending)) worker.current = null;
      pending.timer?.cancel();
      _breaker.recordFailure(pending.breakerKey);
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        );
      }
      _kill(worker, process);
    }
  }

  void _onTimeout(_PendingRequest pending) {
    if (pending.completer.isCompleted) return;
    if (!pending.dispatched) {
      // 还在排队就过期是池子忙，不记站点的超时账。
      _queue.remove(pending);
      _gate.leave();
      _breaker.release(pending.breakerKey);
      pending.completer.completeError(
        PythonSpiderHostFailure(tr('Python 爬虫排队超时，已跳过该站点')),
      );
      return;
    }
    final worker = _workers[pending.slot];
    if (identical(worker.current, pending)) worker.current = null;
    _breaker.recordTimeout(pending.breakerKey);
    pending.completer.completeError(
      PythonSpiderHostFailure(tr('Python 爬虫执行超时，已跳过该站点')),
    );
    // 超时多半是爬虫死循环/长网络等待：只杀所在进程，
    // 同槽后续请求在新进程继续，其他槽完全不受影响。
    final process = worker.process;
    if (process != null) {
      _kill(worker, process);
    } else {
      _pump(worker);
    }
  }

  Future<Object?> request(
    String op, {
    String scriptPath = '',
    String ext = '',
    String method = '',
    List<Object?> args = const [],
    String siteKey = '',
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (_disposed) {
      return _guarded(
        Future.error(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        ),
      );
    }
    // validate 与正式调用分开熔断计数，同安卓口径。
    final affinityKey = siteKey.isEmpty ? scriptPath : '$siteKey|$scriptPath';
    final breakerKey = op == 'validate'
        ? 'validate|$scriptPath'
        : 'call|$affinityKey';
    if (!_breaker.tryAcquire(breakerKey)) {
      final waitSeconds =
          (_breaker.cooldownRemaining(breakerKey).inMilliseconds + 999) ~/
          1000;
      return _guarded(
        Future.error(
          PythonSpiderHostFailure(
            tr('该站点连续超时已暂时熔断，约 {0} 秒后自动重试', [waitSeconds]),
          ),
        ),
      );
    }
    if (!_gate.tryEnter()) {
      _breaker.release(breakerKey);
      return _guarded(
        Future.error(
          PythonSpiderHostFailure(tr('Python 爬虫执行队列已满，请稍后重试')),
        ),
      );
    }
    final id = _nextId++;
    final pending = _PendingRequest(
      id: id,
      slot: spiderAffinitySlot(affinityKey, _workers.length),
      breakerKey: breakerKey,
      payload: {
        'id': id,
        'op': op,
        'scriptPath': scriptPath,
        'ext': ext,
        'method': method,
        'args': args,
        'siteKey': siteKey,
      },
    );
    // 超时从入队起算（含排队）：排队过期快速失败不执行，
    // 执行超时只杀所在 worker 进程。
    pending.timer = Timer(timeout, () => _onTimeout(pending));
    _queue.add(pending);
    _pump(_workers[pending.slot]);
    return _guarded(pending.completer.future);
  }

  /// 调用方可能先并发等别的请求、之后才 await 本次结果（慢站与
  /// 快站并行是常态）：超时/熔断错误若在挂监听前就完成，zone 会
  /// 把它报成未处理异步错误。ignore() 只免除未处理报告，后挂的
  /// await 仍照常收到同一个错误，不吞错。
  Future<Object?> _guarded(Future<Object?> future) {
    future.ignore();
    return future;
  }

  Future<void> validate(String scriptPath) async {
    await request('validate', scriptPath: scriptPath);
  }

  /// 返回爬虫原始 JSON 字符串（与安卓通道 call 同契约）。
  Future<String> call(
    String scriptPath, {
    required String ext,
    required String method,
    required List<Object?> args,
    String siteKey = '',
  }) async {
    final result = await request(
      'call',
      scriptPath: scriptPath,
      ext: ext,
      method: method,
      args: args,
      siteKey: siteKey,
    );
    return result?.toString() ?? '';
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final pending in _queue) {
      pending.timer?.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        );
      }
    }
    _queue.clear();
    for (final worker in _workers) {
      final pending = worker.current;
      worker.current = null;
      pending?.timer?.cancel();
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.completeError(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        );
      }
      final process = worker.process;
      if (process != null) _kill(worker, process);
    }
  }
}

Object? _tryJson(String text) {
  try {
    return jsonDecode(text);
  } catch (_) {
    return null;
  }
}
