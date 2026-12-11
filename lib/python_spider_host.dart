import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'app_language.dart';
import 'lan_module_server.dart'
    show
        bindLanHttpServer,
        isLanRemote,
        isPrivateIpv4,
        lanTokenMatches,
        localLanAddresses;

/// PC Python 爬虫子进程宿主 + iOS/iPad 同网借力引擎协议。
///
/// PC（Windows/macOS/Linux）：内置离线 Python 包随 App 分发
/// （scripts/build_python_runtime.py 生成 python-runtime/，含解释器、
/// bs4/Crypto/pyquery/lxml/requests/json5 依赖与 host/ 共享源码），
/// Dart 起子进程跑 desktop_host.py，stdin/stdout JSON-lines 通信，
/// 与安卓 Chaquopy 同一份 spider_runner/base.spider 协议。
///
/// iOS/iPad：无 Python 运行时，走同网借力——UDP 广播发现安卓/PC
/// 引擎服务（PythonEngineServer），HTTP 调用其 validate/call。
/// 无可用引擎时明确报错标注，不静默失败。
///
/// 安全：.py 是任意代码。PC 子进程以当前用户权限运行；借力服务
/// 只在局域网监听。6 位配对短码只在首次配对时用一次，换取
/// 256 位长 token（两端收进系统凭据库），后续调用只认长 token
/// + HMAC 签名（ts/nonce 防重放）；机主换配对码即撤销全部已发
/// 长 token。请求只带 siteKey，脚本一律从服务端本机已装模块取，
/// 不接受请求正文下发脚本。机主解冻短码后有 5 分钟配对窗口，
/// 窗口内可配多台，到期自动冻结；已配对设备可逐台撤销。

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
bool get isAppleMobilePlatform => Platform.isIOS;

/// 候选运行时根目录：环境变量覆盖 → 可执行文件旁 python-runtime →
/// macOS .app Resources/python-runtime → 应用支持目录（模块中心
/// 后装运行时落点，由调用方传入 supportDirectory）。
List<String> pythonRuntimeCandidates({String? supportDirectory}) {
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  return [
    if ((Platform.environment['CANDY_PYTHON_RUNTIME'] ?? '').isNotEmpty)
      Platform.environment['CANDY_PYTHON_RUNTIME']!,
    '$exeDir/python-runtime',
    '$exeDir/../Resources/python-runtime',
    if (supportDirectory != null && supportDirectory.isNotEmpty)
      '$supportDirectory/python-runtime',
  ];
}

PythonRuntimeLocation? locatePythonRuntime({String? supportDirectory}) {
  for (final root in pythonRuntimeCandidates(
    supportDirectory: supportDirectory,
  )) {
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
  // desktop_host.py 路径）。正式包不应走到这里，缺运行时应走
  // 模块中心安装，而不是悄悄用系统环境（依赖版本不可控）。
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

/// PC 子进程宿主客户端：单进程复用、请求 id 配对、崩溃自动重启
/// 一次、单次调用超时杀进程（爬虫死循环不能拖住 App）。
class DesktopPythonSpiderHost {
  DesktopPythonSpiderHost({
    String? supportDirectory,
    PythonRuntimeLocation? location,
  }) : _supportDirectory = supportDirectory,
       _location = location;

  final String? _supportDirectory;
  PythonRuntimeLocation? _location;
  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  final _pending = <int, Completer<Object?>>{};
  var _nextId = 1;
  Future<void>? _starting;

  bool get available =>
      (_location ??= locatePythonRuntime(
        supportDirectory: _supportDirectory,
      )) !=
      null;
  bool get bundled => _location?.bundled ?? false;

  Future<void> _ensureStarted() {
    if (_process != null) return Future.value();
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<void> _start() async {
    final location = _location ??= locatePythonRuntime(
      supportDirectory: _supportDirectory,
    );
    if (location == null) {
      throw PythonSpiderHostFailure(
        tr('本机缺少 Python 运行时，请在模块中心安装 Python 运行时后重试'),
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
      throw PythonSpiderHostFailure(tr('Python 运行时启动失败，请重装 Python 运行时模块'));
    }
    _process = process;
    final ready = Completer<void>();
    _stdoutSub = process.stdout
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
            final completer = _pending.remove(id);
            if (completer == null || completer.isCompleted) return;
            if (decoded['ok'] == true) {
              completer.complete(decoded['result']);
            } else {
              completer.completeError(
                PythonSpiderHostFailure(
                  decoded['error']?.toString() ?? tr('Python 爬虫执行失败'),
                ),
              );
            }
          },
          onDone: () => _onProcessGone(process),
          onError: (_) => _onProcessGone(process),
        );
    // 爬虫 print 与堆栈走 stderr，只留最近输出供排查，不进 UI。
    process.stderr.transform(utf8.decoder).listen((_) {}, onError: (_) {});
    unawaited(process.exitCode.then((_) => _onProcessGone(process)));
    await ready.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        _kill(process);
        throw PythonSpiderHostFailure(tr('Python 运行时启动超时，请重装 Python 运行时模块'));
      },
    );
  }

  void _onProcessGone(Process process) {
    if (!identical(_process, process)) return;
    _process = null;
    unawaited(_stdoutSub?.cancel());
    _stdoutSub = null;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(
          PythonSpiderHostFailure(tr('Python 运行时已退出，请重试')),
        );
      }
    }
  }

  void _kill(Process process) {
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {}
    _onProcessGone(process);
  }

  Future<Object?> request(
    String op, {
    String scriptPath = '',
    String ext = '',
    String method = '',
    List<Object?> args = const [],
    String siteKey = '',
    Duration timeout = const Duration(seconds: 60),
  }) async {
    await _ensureStarted();
    final process = _process;
    if (process == null) {
      throw PythonSpiderHostFailure(tr('Python 运行时已退出，请重试'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    process.stdin.writeln(
      jsonEncode({
        'id': id,
        'op': op,
        'scriptPath': scriptPath,
        'ext': ext,
        'method': method,
        'args': args,
        'siteKey': siteKey,
      }),
    );
    try {
      await process.stdin.flush();
    } catch (_) {
      _pending.remove(id);
      _kill(process);
      throw PythonSpiderHostFailure(tr('Python 运行时已退出，请重试'));
    }
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        // 超时多半是爬虫死循环/长网络等待：杀进程，下次调用重启，
        // 不让一个站拖死整个 Python 通道。
        _kill(process);
        throw PythonSpiderHostFailure(tr('Python 爬虫执行超时，已跳过该站点'));
      },
    );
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
    final process = _process;
    if (process == null) return;
    try {
      await request('dispose', timeout: const Duration(seconds: 5));
    } catch (_) {}
    _kill(process);
  }
}

Object? _tryJson(String text) {
  try {
    return jsonDecode(text);
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// 同网借力引擎（iOS/iPad 客户端 + 安卓/PC 服务端骨架）
// ---------------------------------------------------------------------------

/// 发现广播端口/组播组与同步信标错开，互不干扰。
const pythonEngineBeaconPort = 48767;
const pythonEngineMulticastGroup = '239.255.42.100';
const pythonEngineProtocolVersion = 1;

/// 解冻后的配对窗口：窗口内可多次配对，到期自动冻结短码。
const pythonEnginePairingWindow = Duration(minutes: 5);

class PythonEnginePeer {
  const PythonEnginePeer({
    required this.name,
    required this.host,
    required this.port,
    required this.platform,
  });
  final String name;
  final String host;
  final int port;
  final String platform;
  String get endpoint => 'http://$host:$port';
}

/// 借力调用执行器：服务端把请求交给本机引擎（安卓 MethodChannel
/// 或 PC 子进程宿主）。script 由服务端按 siteKey 从本机已装模块
/// 解析（见 [PythonEngineScriptResolver]），请求方无权下发脚本，
/// ext/method/args 与本地通道同契约。
typedef PythonEngineExecutor =
    Future<String> Function({
      required String op,
      required String script,
      required String ext,
      required String method,
      required List<Object?> args,
      required String siteKey,
    });

/// 按 siteKey 解析服务端本机已装模块的脚本内容；未装返回 null。
typedef PythonEngineScriptResolver = Future<String?> Function(String siteKey);

/// 借力请求签名：HMAC-SHA256(token, "ts.nonce.body")。
String pythonEngineSignature(
  String token,
  String ts,
  String nonce,
  String body,
) => Hmac(
  sha256,
  utf8.encode(token),
).convert(utf8.encode('$ts.$nonce.$body')).toString();

/// 借力最近调用记录（设置页自查用）：模块、时间、来源 IP、成败。
class PythonEngineCallRecord {
  const PythonEngineCallRecord({
    required this.module,
    required this.siteKey,
    required this.at,
    required this.remote,
    required this.ok,
  });

  final String module;
  final String siteKey;
  final DateTime at;
  final String remote;
  final bool ok;

  Map<String, Object?> toJson() => {
    'module': module,
    'siteKey': siteKey,
    'at': at.millisecondsSinceEpoch,
    'remote': remote,
    'ok': ok,
  };

  static PythonEngineCallRecord? fromJson(Object? value) {
    if (value is! Map) return null;
    final at = value['at'];
    if (at is! int) return null;
    return PythonEngineCallRecord(
      module: value['module']?.toString() ?? '',
      siteKey: value['siteKey']?.toString() ?? '',
      at: DateTime.fromMillisecondsSinceEpoch(at),
      remote: value['remote']?.toString() ?? '',
      ok: value['ok'] == true,
    );
  }
}

/// 已配对借力设备。id 是随机标识（设置页撤销用），token 是长凭据，
/// 只进系统凭据库，设置页不展示。name/platform 由借力端配对时自报，
/// remote/pairedAt/lastSeenAt 由服务端记录，机主据此分辨是哪台。
class PythonEnginePairedDevice {
  const PythonEnginePairedDevice({
    required this.id,
    required this.token,
    required this.name,
    required this.platform,
    required this.remote,
    required this.pairedAt,
    required this.lastSeenAt,
  });

  final String id;
  final String token;
  final String name;
  final String platform;
  final String remote;
  final DateTime pairedAt;
  final DateTime lastSeenAt;

  PythonEnginePairedDevice seen(String remote, DateTime at) =>
      PythonEnginePairedDevice(
        id: id,
        token: token,
        name: name,
        platform: platform,
        remote: remote,
        pairedAt: pairedAt,
        lastSeenAt: at,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'token': token,
    'name': name,
    'platform': platform,
    'remote': remote,
    'pairedAt': pairedAt.millisecondsSinceEpoch,
    'lastSeenAt': lastSeenAt.millisecondsSinceEpoch,
  };

  static PythonEnginePairedDevice? fromJson(Object? value) {
    if (value is! Map) return null;
    final token = value['token']?.toString() ?? '';
    if (token.isEmpty) return null;
    DateTime at(Object? raw) => raw is int
        ? DateTime.fromMillisecondsSinceEpoch(raw)
        : DateTime.fromMillisecondsSinceEpoch(0);
    final id = value['id']?.toString() ?? '';
    return PythonEnginePairedDevice(
      // 旧清单只有 token：用 token 摘要作稳定 id，迁移后可单独撤销。
      id: id.isEmpty
          ? sha256.convert(utf8.encode(token)).toString().substring(0, 16)
          : id,
      token: token,
      name: value['name']?.toString() ?? '',
      platform: value['platform']?.toString() ?? '',
      remote: value['remote']?.toString() ?? '',
      pairedAt: at(value['pairedAt']),
      lastSeenAt: at(value['lastSeenAt'] ?? value['pairedAt']),
    );
  }
}

/// 引擎服务端：局域网 HTTP + UDP 信标。6 位配对短码只用于
/// POST /v1/python/pair 首次配对换长 token；/call 与 /ping 只认
/// 已发长 token（请求头 x-candy-token 常量时间校验 +
/// x-candy-ts/nonce/sig 签名防重放 + 按来源失败限速）。
/// 无配对码不起服务；非局域网来源回 403，限速回 429，不混淆。
class PythonEngineServer {
  PythonEngineServer._(
    this._server,
    this._pairingCode,
    this._issuedDevices,
    this.addresses,
    this._name,
    this._pairingFrozen,
    this._pairingOpenUntil,
    this._pairingWindow, {
    this._onDevicesChanged,
    this._onPairingFrozenChanged,
    this._onCall,
  });

  final HttpServer _server;
  final String _pairingCode;
  final Map<String, PythonEnginePairedDevice> _issuedDevices;
  final List<String> addresses;
  final String _name;
  bool _pairingFrozen;
  DateTime? _pairingOpenUntil;
  final Duration _pairingWindow;
  Timer? _pairingTimer;
  final void Function(List<PythonEnginePairedDevice> devices)?
  _onDevicesChanged;
  final void Function(bool frozen, DateTime? openUntil)?
  _onPairingFrozenChanged;
  final void Function(String siteKey, String remote, bool ok)? _onCall;
  RawDatagramSocket? _beaconSocket;
  var _closed = false;
  final _seenNonces = <String, DateTime>{};
  final _failures = <String, List<DateTime>>{};

  int get port => _server.port;

  /// 已发长 token 数量（设置页展示已配对设备数，不暴露 token 本身）。
  int get pairedCount => _issuedDevices.length;

  /// 已配对设备（最新配对在前）。
  List<PythonEnginePairedDevice> get pairedDevices =>
      _issuedDevices.values.toList()
        ..sort((a, b) => b.pairedAt.compareTo(a.pairedAt));

  /// 短码是否冻结：冻结时拒绝新配对，已配对设备调用不受影响。
  /// 解冻窗口到期即冻结（定时器与读取时双重判定，不靠单点）。
  bool get pairingFrozen {
    _freezeIfWindowExpired();
    return _pairingFrozen;
  }

  /// 配对窗口截止时间；冻结时为 null。设置页据此显示剩余时间。
  DateTime? get pairingOpenUntil => pairingFrozen ? null : _pairingOpenUntil;

  /// 窗口剩余时长；冻结时为 null。
  Duration? get pairingRemaining {
    final until = pairingOpenUntil;
    if (until == null) return null;
    final left = until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  void _freezeIfWindowExpired() {
    if (_pairingFrozen) return;
    final until = _pairingOpenUntil;
    if (until != null && !until.isAfter(DateTime.now())) {
      setPairingFrozen(true);
    }
  }

  void _schedulePairingFreeze() {
    _pairingTimer?.cancel();
    _pairingTimer = null;
    final until = _pairingOpenUntil;
    if (_pairingFrozen || until == null) return;
    final delay = until.difference(DateTime.now());
    if (delay <= Duration.zero) {
      setPairingFrozen(true);
      return;
    }
    _pairingTimer = Timer(delay, () => setPairingFrozen(true));
  }

  /// 机主手动冻结/解冻短码。解冻开启一个配对窗口（默认 5 分钟），
  /// 窗口内可多次配对，到期自动冻结；重复解冻重新计时。
  /// [openUntil] 给定则按该截止时间恢复窗口（重启不重置剩余）。
  void setPairingFrozen(bool frozen, {DateTime? openUntil}) {
    if (frozen) {
      _pairingTimer?.cancel();
      _pairingTimer = null;
      final changed = !_pairingFrozen || _pairingOpenUntil != null;
      _pairingFrozen = true;
      _pairingOpenUntil = null;
      if (changed) _onPairingFrozenChanged?.call(true, null);
      return;
    }
    _pairingFrozen = false;
    _pairingOpenUntil = openUntil ?? DateTime.now().add(_pairingWindow);
    _schedulePairingFreeze();
    if (!_pairingFrozen) {
      _onPairingFrozenChanged?.call(false, _pairingOpenUntil);
    }
  }

  /// 单独撤销一台已配对设备，其长 token 立即失效，并连带冻结
  /// 短码：被撤销设备客户端遇 401 会拿手里的短码自动重配，
  /// 若机主正解冻给别台配对，撤销会被它绕回来。机主要再配
  /// 新设备时在设置页手动解冻即可。
  bool revokeDevice(String id) {
    if (_issuedDevices.remove(id) == null) return false;
    _onDevicesChanged?.call(pairedDevices);
    setPairingFrozen(true);
    return true;
  }

  static Future<PythonEngineServer> start({
    required String pairingCode,
    required PythonEngineExecutor executor,
    required PythonEngineScriptResolver scriptResolver,
    Set<String> issuedTokens = const {},
    List<PythonEnginePairedDevice> issuedDevices = const [],
    bool pairingFrozen = false,
    DateTime? pairingOpenUntil,
    Duration pairingWindow = pythonEnginePairingWindow,
    void Function(List<PythonEnginePairedDevice> devices)? onDevicesChanged,
    void Function(bool frozen, DateTime? openUntil)? onPairingFrozenChanged,
    void Function(String siteKey, String remote, bool ok)? onCall,
    String? name,
  }) async {
    if (pairingCode.trim().isEmpty) {
      throw PythonSpiderHostFailure(tr('借力引擎需要配对码，未启动'));
    }
    final addresses = await localLanAddresses();
    final server = await bindLanHttpServer();
    final host = Platform.localHostname.trim();
    final devices = <String, PythonEnginePairedDevice>{
      for (final device in issuedDevices) device.id: device,
    };
    for (final token in issuedTokens) {
      final device = PythonEnginePairedDevice.fromJson({'token': token});
      if (device != null) devices.putIfAbsent(device.id, () => device);
    }
    // 开放状态一律时间盒化：无截止时间按一个窗口起算，截止已过
    // 直接冻结（重启不把剩余时间重置回满格）。
    var frozen = pairingFrozen;
    DateTime? openUntil;
    if (!frozen) {
      openUntil = pairingOpenUntil ?? DateTime.now().add(pairingWindow);
      if (!openUntil.isAfter(DateTime.now())) {
        frozen = true;
        openUntil = null;
      }
    }
    final engine = PythonEngineServer._(
      server,
      pairingCode.trim(),
      devices,
      addresses,
      name ?? (host.isEmpty ? tr('糖果设备') : host),
      frozen,
      openUntil,
      pairingWindow,
      onDevicesChanged: onDevicesChanged,
      onPairingFrozenChanged: onPairingFrozenChanged,
      onCall: onCall,
    );
    engine._schedulePairingFreeze();
    // 把归一化后的冻结/截止状态回报上层落盘（首次开放补截止、
    // 过期开放转冻结），与传入一致时上层写同值无副作用。
    onPairingFrozenChanged?.call(frozen, openUntil);
    server.listen(
      (request) => engine._handle(request, executor, scriptResolver),
    );
    unawaited(engine._beacon());
    return engine;
  }

  Future<void> _beacon() async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      _beaconSocket = socket;
      if (_closed) {
        socket.close();
        return;
      }
      socket.broadcastEnabled = true;
      final packet = utf8.encode(
        jsonEncode({
          'app': 'candy-python-engine',
          'v': pythonEngineProtocolVersion,
          'name': _name,
          'port': port,
          'platform': Platform.operatingSystem,
        }),
      );
      final targets = <InternetAddress>{
        InternetAddress('255.255.255.255'),
        InternetAddress(pythonEngineMulticastGroup),
        for (final host in addresses)
          if (isPrivateIpv4(host))
            InternetAddress('${host.split('.').take(3).join('.')}.255'),
      };
      while (!_closed) {
        for (final target in targets) {
          try {
            socket.send(packet, target, pythonEngineBeaconPort);
          } catch (_) {}
        }
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
    } catch (_) {
      // 信标失败不影响手动填地址借力。
    }
  }

  PythonEnginePairedDevice? _deviceForToken(String presented) {
    PythonEnginePairedDevice? matched;
    for (final device in _issuedDevices.values) {
      // 全部比完不提前退出，耗时不随命中位置变化。
      if (lanTokenMatches(presented, device.token)) matched = device;
    }
    return matched;
  }

  void _touchDevice(PythonEnginePairedDevice device, String remote) {
    final now = DateTime.now();
    // 一分钟内同地址不重复落盘，来源变化或久未见才更新。
    if (device.remote == remote &&
        now.difference(device.lastSeenAt) < const Duration(minutes: 1)) {
      return;
    }
    _issuedDevices[device.id] = device.seen(remote, now);
    _onDevicesChanged?.call(pairedDevices);
  }

  Future<void> _handle(
    HttpRequest request,
    PythonEngineExecutor executor,
    PythonEngineScriptResolver scriptResolver,
  ) async {
    Future<void> reply(int status, Object body) async {
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
      await request.response.close();
    }

    final remote = request.connectionInfo?.remoteAddress.address ?? '';
    bool rateLimited() {
      final now = DateTime.now();
      final list = _failures[remote] ??= [];
      list.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
      return list.length >= 5;
    }

    void noteFailure() => (_failures[remote] ??= []).add(DateTime.now());

    try {
      if (!isLanRemote(request)) {
        await reply(403, {'ok': false, 'error': 'lan only'});
        return;
      }
      if (rateLimited()) {
        await reply(429, {'ok': false, 'error': 'rate limited'});
        return;
      }
      // 首次配对：短码换长 token。短码本身不能调用。
      if (request.uri.path == '/v1/python/pair' && request.method == 'POST') {
        final text = await utf8.decoder.bind(request).join();
        if (text.length > 4096) {
          await reply(413, {'ok': false, 'error': 'too large'});
          return;
        }
        if (pairingFrozen) {
          await reply(403, {'ok': false, 'error': 'pairing frozen'});
          return;
        }
        final decoded = _tryJson(text);
        final code = decoded is Map ? decoded['code']?.toString() ?? '' : '';
        if (!lanTokenMatches(code.trim(), _pairingCode)) {
          noteFailure();
          await reply(401, {'ok': false, 'error': 'bad pairing code'});
          return;
        }
        String clean(Object? value) {
          final text = value?.toString().trim() ?? '';
          return text.length > 64 ? text.substring(0, 64) : text;
        }

        final now = DateTime.now();
        final device = PythonEnginePairedDevice(
          id: newPythonEngineLongToken().substring(0, 16),
          token: newPythonEngineLongToken(),
          name: decoded is Map ? clean(decoded['name']) : '',
          platform: decoded is Map ? clean(decoded['platform']) : '',
          remote: remote,
          pairedAt: now,
          lastSeenAt: now,
        );
        _issuedDevices[device.id] = device;
        _onDevicesChanged?.call(pairedDevices);
        // 窗口内可继续配下一台，不因配对成功提前冻结；到期由
        // 定时器自动冻结，6 位码暴露面只在窗口这几分钟。
        final token = device.token;
        await reply(200, {
          'ok': true,
          'token': token,
          'name': _name,
          'platform': Platform.operatingSystem,
        });
        return;
      }
      final presented = request.headers.value('x-candy-token') ?? '';
      final device = _deviceForToken(presented);
      if (device == null) {
        noteFailure();
        await reply(401, {'ok': false, 'error': 'unauthorized'});
        return;
      }
      if (request.uri.path == '/v1/python/ping') {
        _touchDevice(device, remote);
        await reply(200, {
          'ok': true,
          'v': pythonEngineProtocolVersion,
          'name': _name,
          'platform': Platform.operatingSystem,
        });
        return;
      }
      if (request.uri.path != '/v1/python/call' || request.method != 'POST') {
        await reply(404, {'ok': false, 'error': 'not found'});
        return;
      }
      final text = await utf8.decoder.bind(request).join();
      if (text.length > 8 << 20) {
        await reply(413, {'ok': false, 'error': 'too large'});
        return;
      }
      final ts = request.headers.value('x-candy-ts') ?? '';
      final nonce = request.headers.value('x-candy-nonce') ?? '';
      final sig = request.headers.value('x-candy-sig') ?? '';
      final tsMs = int.tryParse(ts) ?? 0;
      final now = DateTime.now();
      _seenNonces.removeWhere(
        (_, at) => now.difference(at) > const Duration(minutes: 2),
      );
      if (nonce.isEmpty ||
          (now.millisecondsSinceEpoch - tsMs).abs() > 60000 ||
          _seenNonces.containsKey(nonce) ||
          !lanTokenMatches(
            sig,
            pythonEngineSignature(presented, ts, nonce, text),
          )) {
        noteFailure();
        await reply(401, {'ok': false, 'error': 'bad signature'});
        return;
      }
      _seenNonces[nonce] = now;
      _touchDevice(device, remote);
      final decoded = _tryJson(text);
      if (decoded is! Map) {
        await reply(400, {'ok': false, 'error': 'bad json'});
        return;
      }
      if (decoded.containsKey('script')) {
        await reply(400, {
          'ok': false,
          'error': 'script body not accepted; send siteKey only',
        });
        return;
      }
      final siteKey = decoded['siteKey']?.toString() ?? '';
      final script = siteKey.isEmpty ? null : await scriptResolver(siteKey);
      if (script == null || script.isEmpty) {
        _onCall?.call(siteKey, remote, false);
        await reply(404, {
          'ok': false,
          'error': 'module not installed on engine device',
        });
        return;
      }
      try {
        final result = await executor(
          op: decoded['op']?.toString() ?? 'call',
          script: script,
          ext: decoded['ext']?.toString() ?? '',
          method: decoded['method']?.toString() ?? '',
          args: decoded['args'] is List
              ? List<Object?>.from(decoded['args'] as List)
              : const [],
          siteKey: siteKey,
        );
        _onCall?.call(siteKey, remote, true);
        await reply(200, {'ok': true, 'result': result});
      } catch (error) {
        _onCall?.call(siteKey, remote, false);
        rethrow;
      }
    } catch (error) {
      try {
        await reply(500, {'ok': false, 'error': error.toString()});
      } catch (_) {}
    }
  }

  Future<void> close() async {
    _closed = true;
    _pairingTimer?.cancel();
    _beaconSocket?.close();
    await _server.close(force: true);
  }
}

/// 借力客户端：发现同网引擎并调用。首次用 6 位配对短码换长
/// token（[onPaired] 回调负责收进凭据库），之后只用长 token；
/// 长 token 被撤销（机主换码）时自动用短码重新配对一次，
/// 短码也失效才报错提示重新配对。
class PythonEngineBorrowClient {
  PythonEngineBorrowClient({
    required this.pairingCode,
    String longToken = '',
    this.onPaired,
  }) : _longToken = longToken.trim();

  /// 机主在引擎设备上显示的 6 位短码，只用于配对换 token。
  final String pairingCode;
  String _longToken;

  /// 配对/重新配对拿到新长 token 时回调（持久化到凭据库）。
  final void Function(String token)? onPaired;
  PythonEnginePeer? _peer;

  bool get paired => _longToken.isNotEmpty;

  /// UDP 监听信标收集引擎，超时返回已发现列表（可能为空）。
  Future<List<PythonEnginePeer>> discover({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final found = <String, PythonEnginePeer>{};
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        pythonEngineBeaconPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
      try {
        socket.joinMulticast(InternetAddress(pythonEngineMulticastGroup));
      } catch (_) {}
      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket?.receive();
        if (datagram == null) return;
        final decoded = _tryJson(utf8.decode(datagram.data));
        if (decoded is! Map || decoded['app'] != 'candy-python-engine') {
          return;
        }
        final port = decoded['port'];
        if (port is! int || port <= 0) return;
        final peer = PythonEnginePeer(
          name: decoded['name']?.toString() ?? '',
          host: datagram.address.address,
          port: port,
          platform: decoded['platform']?.toString() ?? '',
        );
        found['${peer.host}:${peer.port}'] = peer;
      });
      await Future<void>.delayed(timeout);
      await sub.cancel();
    } catch (_) {
      // 发现失败按无引擎处理，调用方明确标注。
    } finally {
      socket?.close();
    }
    return found.values.toList();
  }

  Future<PythonEnginePeer> _requirePeer() async {
    final cached = _peer;
    if (cached != null) return cached;
    final peers = await discover();
    if (peers.isEmpty) {
      throw PythonSpiderHostFailure(
        tr('未发现同网 Python 引擎：请在安卓/PC 糖果开启借力引擎并保持同一局域网，或本机跳过该站点'),
      );
    }
    return _peer = peers.first;
  }

  /// 短码换长 token。配对码不对抛可读失败，不静默。
  Future<void> _pair(PythonEnginePeer peer) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(
        Uri.parse('${peer.endpoint}/v1/python/pair'),
      );
      request.headers.contentType = ContentType.json;
      final host = Platform.localHostname.trim();
      request.write(
        jsonEncode({
          'code': pairingCode,
          'name': host.isEmpty ? tr('糖果设备') : host,
          'platform': Platform.operatingSystem,
        }),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final text = await utf8.decoder.bind(response).join();
      final decoded = _tryJson(text);
      final token = decoded is Map ? decoded['token']?.toString() ?? '' : '';
      if (response.statusCode == 200 && token.isNotEmpty) {
        _longToken = token;
        onPaired?.call(token);
        return;
      }
      if (response.statusCode == 403) {
        throw PythonSpiderHostFailure(tr('借力引擎配对已冻结，请在引擎设备上解冻后再配对'));
      }
      if (response.statusCode == 401) {
        throw PythonSpiderHostFailure(tr('借力引擎配对码不正确，请重新配对'));
      }
      throw PythonSpiderHostFailure(tr('借力引擎调用失败，请检查同网设备'));
    } on PythonSpiderHostFailure {
      rethrow;
    } on TimeoutException {
      _peer = null;
      throw PythonSpiderHostFailure(tr('借力引擎调用超时，请检查同网设备'));
    } catch (_) {
      _peer = null;
      throw PythonSpiderHostFailure(tr('无法连接借力引擎，请确认同网设备在线'));
    } finally {
      client.close(force: true);
    }
  }

  Future<(int, Object?)> _callOnce(PythonEnginePeer peer, String body) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(
        Uri.parse('${peer.endpoint}/v1/python/call'),
      );
      final ts = DateTime.now().millisecondsSinceEpoch.toString();
      final nonce = List.generate(
        16,
        (_) => Random.secure().nextInt(16).toRadixString(16),
      ).join();
      request.headers.set('x-candy-token', _longToken);
      request.headers.set('x-candy-ts', ts);
      request.headers.set('x-candy-nonce', nonce);
      request.headers.set(
        'x-candy-sig',
        pythonEngineSignature(_longToken, ts, nonce, body),
      );
      request.headers.contentType = ContentType.json;
      request.write(body);
      final response = await request.close().timeout(
        const Duration(seconds: 75),
      );
      final text = await utf8.decoder.bind(response).join();
      return (response.statusCode, _tryJson(text));
    } finally {
      client.close(force: true);
    }
  }

  Future<String> call({
    required String op,
    required String ext,
    required String method,
    required List<Object?> args,
    String siteKey = '',
  }) async {
    final peer = await _requirePeer();
    if (_longToken.isEmpty) await _pair(peer);
    final body = jsonEncode({
      'op': op,
      'ext': ext,
      'method': method,
      'args': args,
      'siteKey': siteKey,
    });
    try {
      var (status, decoded) = await _callOnce(peer, body);
      if (status == 401 && pairingCode.isNotEmpty) {
        // 长 token 已被撤销（机主换过配对码）：用当前短码重新
        // 配对一次再重试，短码也对不上时 _pair 直接报错。
        _longToken = '';
        await _pair(peer);
        (status, decoded) = await _callOnce(peer, body);
      }
      if (decoded is Map && decoded['ok'] == true) {
        return decoded['result']?.toString() ?? '';
      }
      if (status == 401) {
        throw PythonSpiderHostFailure(tr('借力引擎配对码不正确，请重新配对'));
      }
      throw PythonSpiderHostFailure(
        decoded is Map && decoded['error'] != null
            ? decoded['error'].toString()
            : tr('借力引擎调用失败，请检查同网设备'),
      );
    } on PythonSpiderHostFailure {
      rethrow;
    } on TimeoutException {
      _peer = null;
      throw PythonSpiderHostFailure(tr('借力引擎调用超时，请检查同网设备'));
    } catch (_) {
      _peer = null;
      throw PythonSpiderHostFailure(tr('无法连接借力引擎，请确认同网设备在线'));
    }
  }
}

/// 生成配对短码（服务端展示、借力端输入），6 位数字与同步码同习惯。
/// 短码只用于首次配对换长 token，不能直接调用。
String newPythonEngineToken() {
  final random = Random.secure();
  return List.generate(6, (_) => random.nextInt(10)).join();
}

/// 配对换取的长 token：256 位随机，两端收进系统凭据库。
String newPythonEngineLongToken() {
  final random = Random.secure();
  return List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}
