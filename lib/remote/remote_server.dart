import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../current_playback.dart';
import '../lan_util.dart'
    show isPrivateIpv4, lanTokenMatches, localLanAddresses;
import '../local_store.dart';
import '../models.dart';
import 'remote_protocol.dart';

/// 电视端遥控接收器：局域网 HTTP 服务 + UDP 发现广播。
///
/// 电视模式下由 app 层自动开启（设置里可关），配对码显示在
/// 「我的 → 手机遥控」；手机配对后可控制当前播放（播放/暂停/
/// 选集/进度/音量/倍速），也可把一部剧推到电视上直接播。
/// 非电视设备也可在遥控页手动开启接收（手机遥控平板/电脑）。
class RemoteReceiver extends ChangeNotifier {
  RemoteReceiver._();

  static final RemoteReceiver instance = RemoteReceiver._();

  /// 偏好键：null=自动（电视开、其它关），true/false=手动指定。
  static const enabledKey = 'remoteReceiverEnabled';
  // 配对记忆：令牌与设备 id 持久化，手机配对一次后记住，
  // 电视重启/IP 变化免重复扫码输码；解除配对即轮换令牌。
  static const pairTokenKey = 'remotePairToken';
  static const deviceIdKey = 'remoteDeviceId';
  static const fixedPort = 48768;

  HttpServer? _server;
  RawDatagramSocket? _beaconSocket;
  Timer? _beaconTimer;
  LocalStore? _store;
  Future<void> Function(Drama drama)? _openDrama;
  Future<String> Function(String url)? _onConfigUrl;
  Future<String> Function({String? vodConfig, String? backup})? _onSync;
  String _deviceId = '';
  String _pin = '';
  String _token = '';
  // 扫码推送专用令牌（与遥控令牌分开）：二维码只给填配置
  // 页用，推送成功即轮换，拍下旧码不能反复改电视配置。
  String _configToken = '';
  // /config 与 /sync 共用忙锁：同一时刻只跑一个载入/同步，
  // 占位必须在读请求体前同步完成（见 _claimBusy）。
  var _configBusy = false;
  // 代次：解除配对/关接收/锁定即递增。在途请求读完请求体、
  // 真正执行前复查代次，变了就中止，不拿旧授权继续载入。
  var _generation = 0;
  var _wasLocked = false;
  String _configStatus = '';
  String _deviceName = '';
  List<String> _addresses = const [];
  String? _pairedHost;
  // 配对失败按来源分桶：一个来源猜码被锁不能连带锁死正常手机，
  // 正常手机配对成功也不能清掉攻击者的计数。
  final _pairFailures = <String, int>{};
  final _pairLockedUntil = <String, DateTime>{};
  var _starting = false;
  // 最近一次 sync 的期望状态：启动途中被关掉时，启动完成必须自关，
  // 否则已关闭/已锁定的接收器仍在局域网监听。
  var _desired = false;

  bool get running => _server != null;
  String get pin => _pin;
  int? get port => _server?.port;
  String? get pairedHost => _pairedHost;
  List<String> get endpoints => [
    for (final host in _addresses)
      if (port != null) '$host:$port',
  ];

  /// 扫码推送地址（二维码内容）：手机扫开填接口页。
  List<String> get configUrls => [
    for (final host in _addresses)
      if (port != null && _configToken.isNotEmpty)
        'http://$host:$port/config?t=$_configToken',
  ];

  /// 最近一次扫码推送结果（电视遥控页显示，傻瓜式不用猜）。
  String get configStatus => _configStatus;
  bool get configBusy => _configBusy;

  /// 是否应该开启：手动设置优先，否则电视模式自动开。
  static bool shouldRun(LocalStore store, {required bool television}) =>
      store.preferences.getBool(enabledKey) ?? television;

  /// app 层接线入口：状态变化时调用，内部幂等。
  /// [openDrama] 负责把推过来的剧在电视上打开播放。
  Future<void> sync({
    required LocalStore? store,
    required bool television,
    required Future<void> Function(Drama drama)? openDrama,
    Future<String> Function(String url)? onConfigUrl,
    Future<String> Function({String? vodConfig, String? backup})? onSync,
  }) async {
    _store = store;
    // 锁定瞬间作废在途任务的授权代次：已读完/正读请求体的
    // 同步与载入在执行前复查到代次变化即中止。只在转入
    // 锁定时递增，build 反复 sync 不误杀正常在途任务。
    final locked = store?.locked ?? false;
    if (locked && !_wasLocked) _generation++;
    _wasLocked = locked;
    // 遥控页手动开关不带回调：保留 app 层已接的，防开关
    // 一拨推剧/扫码推送就被清空。
    _openDrama = openDrama ?? _openDrama;
    _onConfigUrl = onConfigUrl ?? _onConfigUrl;
    _onSync = onSync ?? _onSync;
    final want = store != null && shouldRun(store, television: television);
    _desired = want;
    if (want && !running) {
      await _start();
    } else if (!want && running) {
      await stop();
    }
  }

  /// 遥控页手动开关：落盘偏好并立即启停。
  Future<void> setEnabled(
    LocalStore store, {
    required bool enabled,
    required bool television,
    Future<void> Function(Drama drama)? openDrama,
  }) async {
    await store.preferences.setBool(enabledKey, enabled);
    await sync(store: store, television: television, openDrama: openDrama);
  }

  Future<void> _start() async {
    if (_starting || running) return;
    _starting = true;
    try {
      _addresses = await localLanAddresses();
      HttpServer server;
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, fixedPort);
      } catch (_) {
        server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      }
      if (!_desired) {
        await server.close(force: true);
        return;
      }
      _server = server;
      final random = Random.secure();
      _pin = List.generate(6, (_) => random.nextInt(10)).join();
      final prefs = _store?.preferences;
      _token = prefs?.getString(pairTokenKey) ?? '';
      if (_token.length < 16) {
        _token = _newToken(random);
        await prefs?.setString(pairTokenKey, _token);
      }
      _deviceId = prefs?.getString(deviceIdKey) ?? '';
      if (_deviceId.isEmpty) {
        _deviceId = _newToken(random);
        await prefs?.setString(deviceIdKey, _deviceId);
      }
      _configToken = _newToken(random);
      _configStatus = '';
      _pairedHost = null;
      _pairFailures.clear();
      _pairLockedUntil.clear();
      final host = Platform.localHostname.trim();
      _deviceName = host.isEmpty ? tr('糖果电视') : host;
      server.listen(_handle, onError: (_, _) {});
      unawaited(_beacon());
      notifyListeners();
    } catch (_) {
      // 端口/网络不可用时静默失败，遥控页会显示未开启。
      // 已绑定的 socket 必须关掉，不能只丢引用留裸监听。
      final server = _server;
      _server = null;
      _pin = '';
      _token = '';
      _configToken = '';
      await server?.close(force: true);
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _desired = false;
    _generation++;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _beaconSocket?.close();
    _beaconSocket = null;
    final server = _server;
    _server = null;
    _pairedHost = null;
    // 停用即作废配对码与令牌，界面不再显示旧码、旧令牌不可复用。
    _pin = '';
    _token = '';
    _configToken = '';
    _configStatus = '';
    _pairFailures.clear();
    _pairLockedUntil.clear();
    await server?.close(force: true);
    notifyListeners();
  }

  /// 解除配对：轮换持久令牌，已记住的手机全部失效需重新配对。
  /// 扫码令牌与配对码一并轮换：拍下旧二维码/记下旧配对码
  /// 的人也不能再推送配置或重新配对。在途任务代次作废。
  Future<void> forgetPairing() async {
    final random = Random.secure();
    _generation++;
    _token = _newToken(random);
    await _store?.preferences.setString(pairTokenKey, _token);
    if (running) {
      _configToken = _newToken(random);
      _pin = List.generate(6, (_) => random.nextInt(10)).join();
    }
    _pairedHost = null;
    _configStatus = tr('已解除配对，手机需重新输入配对码');
    notifyListeners();
  }

  static String _newToken(Random random) => List.generate(
    24,
    (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
  ).join();

  Future<void> _beacon() async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      _beaconSocket = socket;
      socket.broadcastEnabled = true;
      void send() {
        if (!running) return;
        final packet = utf8.encode(
          jsonEncode({
            'app': remoteAppTag,
            'v': 1,
            'name': _deviceName,
            'port': port,
            'id': _deviceId,
          }),
        );
        try {
          socket.send(
            packet,
            InternetAddress('255.255.255.255'),
            remoteBeaconPort,
          );
        } catch (_) {}
      }

      send();
      _beaconTimer = Timer.periodic(const Duration(seconds: 2), (_) => send());
    } catch (_) {
      // 广播不可用时手机仍可手动填 IP:端口。
    }
  }

  RemoteState _snapshot() {
    final session = CurrentPlayback.session;
    if (session == null || !session.usable) {
      return const RemoteState(idle: true);
    }
    final state = session.player.state;
    return RemoteState(
      idle: false,
      title: session.detail.drama.title,
      dramaId: session.detail.drama.id,
      cover: session.detail.drama.cover,
      episodeLabel: session.episode.label,
      episodeIndex: session.index,
      episodeCount: session.detail.episodes.length,
      positionSeconds: session.currentPosition,
      durationSeconds: state.duration.inMilliseconds / 1000,
      playing: !session.paused && state.playing,
      volume: state.volume,
      speed: session.speed,
      listenOnly: session.listenOnly,
    );
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final remote = request.connectionInfo?.remoteAddress.address ?? '';
      if (!isPrivateIpv4(remote) && remote != '127.0.0.1') {
        await _respond(request, HttpStatus.forbidden, {'error': 'lan only'});
        return;
      }
      switch ((request.method, request.uri.path)) {
        case ('POST', '/verify'):
          await _verify(request);
        case ('POST', '/pair'):
          await _pair(request, remote);
        case ('GET', '/state'):
          if (!_authorized(request)) {
            await _respond(request, HttpStatus.unauthorized, {
              'error': 'pair first',
            });
            return;
          }
          // 配对记忆自动连不走 /pair：也记下已配对手机，
          // 电视页才不会显示没配对、手机却已连上。
          if (_pairedHost != remote) {
            _pairedHost = remote;
            notifyListeners();
          }
          await _respond(request, HttpStatus.ok, _snapshot().toJson());
        case ('GET', '/config'):
          if (!_configAuthorized(request)) {
            await _respond(request, HttpStatus.unauthorized, {
              'error': 'bad token',
            });
            return;
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(configPushPageHtml);
          await request.response.close();
        case ('POST', '/config'):
          await _pushConfig(request);
        case ('POST', '/sync'):
          if (!_authorized(request)) {
            await _respond(request, HttpStatus.unauthorized, {
              'error': 'pair first',
            });
            return;
          }
          await _syncFromPhone(request);
        case ('POST', '/cmd'):
          if (!_authorized(request)) {
            await _respond(request, HttpStatus.unauthorized, {
              'error': 'pair first',
            });
            return;
          }
          await _command(request);
        default:
          await _respond(request, HttpStatus.notFound, {'error': 'not found'});
      }
    } catch (_) {
      try {
        await _respond(request, HttpStatus.internalServerError, {
          'error': 'failed',
        });
      } catch (_) {}
    }
  }

  /// 自动连接身份挑战：手机发 nonce，本机回 HMAC 证明自己
  /// 持有配对令牌，手机验证通过才把令牌发过来。证明用连接
  /// 的 localAddress/localPort 计算（手机拨的目标 host:port），
  /// 攻击者伪造广播后把挑战转发到真电视，证明里的 host 是
  /// 真电视地址、与手机拨的攻击者地址不符，转发无效。
  /// 本端点不收令牌、不改状态，未配对者只能拿到 HMAC 输出。
  Future<void> _verify(HttpRequest request) async {
    final body = await _readJson(request);
    final nonce = body?['nonce'];
    final host = body?['host'];
    final claimedPort = body?['port'];
    final info = request.connectionInfo;
    if (host is String && !_addresses.contains(host)) {
      _addresses = await localLanAddresses();
    }
    if (_token.isEmpty ||
        _deviceId.isEmpty ||
        info == null ||
        nonce is! String ||
        nonce.length < 16 ||
        nonce.length > 128 ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(nonce) ||
        host is! String ||
        !_addresses.contains(host) ||
        claimedPort != info.localPort) {
      await _respond(request, HttpStatus.badRequest, {'error': 'bad nonce'});
      return;
    }
    await _respond(request, HttpStatus.ok, {
      'id': _deviceId,
      'epoch': remoteTokenEpoch(token: _token, deviceId: _deviceId),
      'proof': remoteVerifyProof(
        token: _token,
        nonce: nonce,
        deviceId: _deviceId,
        host: host,
        port: info.localPort,
      ),
    });
  }

  bool _authorized(HttpRequest request) =>
      _token.isNotEmpty &&
      lanTokenMatches(request.headers.value('x-remote-token') ?? '', _token);

  bool _configAuthorized(HttpRequest request) =>
      _configToken.isNotEmpty &&
      lanTokenMatches(
        request.uri.queryParameters['t'] ??
            request.headers.value('x-config-token') ??
            '',
        _configToken,
      );

  /// 原子占忙锁：检查与占位之间无 await，单 isolate 内
  /// 不会被并发请求插队。必须在读请求体前调用，否则两个
  /// 请求都能在读体期间通过「不忙」检查后同时执行。
  bool _claimBusy() {
    if (_configBusy) return false;
    _configBusy = true;
    return true;
  }

  void _releaseBusy() {
    _configBusy = false;
    notifyListeners();
  }

  /// 在途任务是否已被解除配对/关接收/锁定作废。
  bool _staleGeneration(int generation) =>
      generation != _generation || !running;

  /// 手机扫码页推送影视接口：校验地址后交 app 层载入，
  /// 结果回手机页并显示在电视遥控页；成功轮换令牌防旧码重放。
  Future<void> _pushConfig(HttpRequest request) async {
    if (!_configAuthorized(request)) {
      await _respond(request, HttpStatus.unauthorized, {
        'message': tr('二维码已失效，请重新扫电视上的二维码'),
      });
      return;
    }
    if (!_claimBusy()) {
      await _respond(request, HttpStatus.conflict, {
        'message': tr('电视正在载入上一个接口，请稍等'),
      });
      return;
    }
    final generation = _generation;
    try {
      final body = await _readJson(request);
      final url = body?['url'];
      if (url is! String || !isValidConfigPushUrl(url)) {
        await _respond(request, HttpStatus.badRequest, {
          'message': tr('接口地址不对，填 http 或 https 开头的 json 接口地址'),
        });
        return;
      }
      final store = _store;
      final load = _onConfigUrl;
      // 执行前复查：读体期间被解除配对（扫码令牌已轮换）/
      // 关接收/锁定/切到非管理员，旧授权一律中止不载入。
      if (_staleGeneration(generation) || !_configAuthorized(request)) {
        await _respond(request, HttpStatus.conflict, {
          'message': tr('电视状态已变化，本次推送已取消，请重新扫码'),
        });
        return;
      }
      if (store == null ||
          store.locked ||
          !store.profile.admin ||
          load == null) {
        await _respond(request, HttpStatus.forbidden, {
          'message': tr('电视当前不能载入接口'),
        });
        return;
      }
      _configStatus = tr('手机已推送接口，电视载入中…');
      notifyListeners();
      final message = await load(url.trim());
      // 载入期间被解除配对/关接收时令牌已轮换或清空，
      // 不再覆盖成新令牌让旧二维码复活。
      if (!_staleGeneration(generation)) {
        _configToken = _newToken(Random.secure());
      }
      _configStatus = message;
      notifyListeners();
      await _respond(request, HttpStatus.ok, {'message': message});
    } catch (failure) {
      _configStatus = tr('推送载入失败：{0}', [failure]);
      notifyListeners();
      await _respond(request, HttpStatus.badRequest, {
        'message': _configStatus,
      });
    } finally {
      _releaseBusy();
    }
  }

  /// 已配对手机一键同步：接口配置 and/or 记录设置备份。
  Future<void> _syncFromPhone(HttpRequest request) async {
    if (!_claimBusy()) {
      await _respond(request, HttpStatus.conflict, {
        'message': tr('电视正在处理上一个同步，请稍等'),
      });
      return;
    }
    final generation = _generation;
    try {
      // 备份上限 8MiB，嵌进 JSON 转义后还会变大：上限给足，
      // 否则大记录用户一键同步必失败（已配对+局域网才到这里）。
      final body = await _readJson(request, maxBytes: 20 * 1024 * 1024);
      final vod = body?['vodConfig'];
      final backup = body?['backup'];
      if ((vod != null && (vod is! String || !isValidConfigPushUrl(vod))) ||
          (backup != null && backup is! String) ||
          (vod == null && backup == null)) {
        await _respond(request, HttpStatus.badRequest, {
          'message': tr('同步内容不对'),
        });
        return;
      }
      final store = _store;
      final sync = _onSync;
      // 执行前复查：读体期间被解除配对（令牌已轮换）/关
      // 接收/锁定/切到非管理员，旧授权一律中止不同步。
      if (_staleGeneration(generation) || !_authorized(request)) {
        await _respond(request, HttpStatus.conflict, {
          'message': tr('电视状态已变化，本次同步已取消，请重新配对'),
        });
        return;
      }
      if (store == null ||
          store.locked ||
          !store.profile.admin ||
          sync == null) {
        await _respond(request, HttpStatus.forbidden, {
          'message': tr('电视当前不能同步（需管理员未锁定）'),
        });
        return;
      }
      _configStatus = tr('手机同步中…');
      notifyListeners();
      final message = await sync(
        vodConfig: vod as String?,
        backup: backup as String?,
      );
      _configStatus = message;
      notifyListeners();
      await _respond(request, HttpStatus.ok, {'message': message});
    } catch (failure) {
      _configStatus = tr('同步失败：{0}', [failure]);
      notifyListeners();
      await _respond(request, HttpStatus.badRequest, {
        'message': _configStatus,
      });
    } finally {
      _releaseBusy();
    }
  }

  bool _pairLocked(String remote) {
    final lockedUntil = _pairLockedUntil[remote];
    if (lockedUntil == null) return false;
    if (DateTime.now().isBefore(lockedUntil)) return true;
    _pairLockedUntil.remove(remote);
    return false;
  }

  Future<void> _pair(HttpRequest request, String remote) async {
    if (_pairLocked(remote)) {
      await _respond(request, HttpStatus.tooManyRequests, {'error': 'locked'});
      return;
    }
    final body = await _readJson(request);
    // 并发配对都在读 body 时通过了锁定检查：读完按同一来源复查，
    // 防在途请求绕过失败锁定批量猜 6 位 PIN。
    if (_pairLocked(remote)) {
      await _respond(request, HttpStatus.tooManyRequests, {'error': 'locked'});
      return;
    }
    // 只接受字符串 PIN（非法类型直接判错，不 toString 兜底），
    // 与令牌一样走常量时间比较。
    final submitted = body?['pin'];
    if (_pin.isEmpty ||
        submitted is! String ||
        !lanTokenMatches(submitted, _pin)) {
      // 分桶表防无界增长：来源数异常多时清掉未锁定的旧桶。
      if (!_pairFailures.containsKey(remote) && _pairFailures.length >= 128) {
        _pairFailures.removeWhere((host, _) => !_pairLocked(host));
      }
      final failures = (_pairFailures[remote] ?? 0) + 1;
      if (failures >= 5) {
        _pairFailures.remove(remote);
        _pairLockedUntil[remote] = DateTime.now().add(
          const Duration(seconds: 60),
        );
      } else {
        _pairFailures[remote] = failures;
      }
      await _respond(request, HttpStatus.unauthorized, {'error': 'bad pin'});
      return;
    }
    _pairFailures.remove(remote);
    _pairLockedUntil.remove(remote);
    _pairedHost = remote;
    notifyListeners();
    await _respond(request, HttpStatus.ok, {
      'token': _token,
      'name': _deviceName,
      'id': _deviceId,
      'state': _snapshot().toJson(),
    });
  }

  Future<void> _command(HttpRequest request) async {
    final body = await _readJson(request);
    // 读体期间解除配对/关接收已轮换或清空令牌：旧令牌
    // 指令不执行（入口授权检查只覆盖读体前）。
    if (!_authorized(request)) {
      await _respond(request, HttpStatus.unauthorized, {
        'error': 'pair first',
      });
      return;
    }
    final command = body == null ? null : RemoteRequest.fromJson(body);
    if (command == null) {
      await _respond(request, HttpStatus.badRequest, {'error': 'bad cmd'});
      return;
    }
    final store = _store;
    if (store == null || store.locked) {
      await _respond(request, HttpStatus.forbidden, {'error': 'locked'});
      return;
    }
    if (command.command == RemoteCommand.open) {
      // 推剧也要过当前用户的站源权限/开关，不能绕过本地限制。
      if (!store.allowsSource(command.drama!.source)) {
        await _respond(request, HttpStatus.forbidden, {'error': 'source'});
        return;
      }
      final open = _openDrama;
      if (open == null) {
        await _respond(request, HttpStatus.notImplemented, {
          'error': 'cannot open',
        });
        return;
      }
      await open(command.drama!);
      await _respond(request, HttpStatus.ok, _snapshot().toJson());
      return;
    }
    final session = CurrentPlayback.session;
    if (session == null || !session.usable) {
      await _respond(request, HttpStatus.conflict, {'error': 'idle'});
      return;
    }
    final value = command.value ?? 0;
    switch (command.command) {
      case RemoteCommand.play:
        session.setPlaying(true);
      case RemoteCommand.pause:
        session.pause();
      case RemoteCommand.toggle:
        session.togglePlayback();
      case RemoteCommand.next:
        unawaited(session.next());
      case RemoteCommand.previous:
        unawaited(session.previous());
      case RemoteCommand.seekBy:
        session.seekBy(value.round().clamp(-600, 600));
      case RemoteCommand.seekTo:
        unawaited(
          session.seekTo(Duration(seconds: value.round().clamp(0, 86400))),
        );
      case RemoteCommand.episode:
        final index = value.round();
        if (index >= 0 && index < session.detail.episodes.length) {
          unawaited(session.play(index));
        }
      case RemoteCommand.volume:
        session.setVolume(
          (session.player.state.volume + value).clamp(0, session.volumeMax),
        );
      case RemoteCommand.mute:
        session.setVolume(session.player.state.volume > 0 ? 0 : 100);
      case RemoteCommand.speed:
        unawaited(session.setSpeed(value.clamp(0.5, 3)));
      case RemoteCommand.open:
        break; // 上面已处理。
    }
    await _respond(request, HttpStatus.ok, _snapshot().toJson());
  }

  Future<Map<String, dynamic>?> _readJson(
    HttpRequest request, {
    int maxBytes = 64 * 1024,
  }) async {
    final bytes = <int>[];
    await for (final chunk in request.timeout(const Duration(seconds: 60))) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) return null;
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    Map<String, dynamic> body,
  ) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }
}
