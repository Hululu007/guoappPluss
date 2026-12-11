import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../current_playback.dart';
import '../lan_module_server.dart'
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

  HttpServer? _server;
  RawDatagramSocket? _beaconSocket;
  Timer? _beaconTimer;
  LocalStore? _store;
  Future<void> Function(Drama drama)? _openDrama;
  String _pin = '';
  String _token = '';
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

  /// 是否应该开启：手动设置优先，否则电视模式自动开。
  static bool shouldRun(LocalStore store, {required bool television}) =>
      store.preferences.getBool(enabledKey) ?? television;

  /// app 层接线入口：状态变化时调用，内部幂等。
  /// [openDrama] 负责把推过来的剧在电视上打开播放。
  Future<void> sync({
    required LocalStore? store,
    required bool television,
    required Future<void> Function(Drama drama)? openDrama,
  }) async {
    _store = store;
    _openDrama = openDrama;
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
      final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      if (!_desired) {
        await server.close(force: true);
        return;
      }
      _server = server;
      final random = Random.secure();
      _pin = List.generate(6, (_) => random.nextInt(10)).join();
      _token = List.generate(
        24,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
      ).join();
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
      await server?.close(force: true);
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _desired = false;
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
    _pairFailures.clear();
    _pairLockedUntil.clear();
    await server?.close(force: true);
    notifyListeners();
  }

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
        case ('POST', '/pair'):
          await _pair(request, remote);
        case ('GET', '/state'):
          if (!_authorized(request)) {
            await _respond(request, HttpStatus.unauthorized, {
              'error': 'pair first',
            });
            return;
          }
          await _respond(request, HttpStatus.ok, _snapshot().toJson());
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

  bool _authorized(HttpRequest request) =>
      _token.isNotEmpty &&
      lanTokenMatches(request.headers.value('x-remote-token') ?? '', _token);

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
      'state': _snapshot().toJson(),
    });
  }

  Future<void> _command(HttpRequest request) async {
    final body = await _readJson(request);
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

  Future<Map<String, dynamic>?> _readJson(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request.timeout(const Duration(seconds: 15))) {
      bytes.addAll(chunk);
      if (bytes.length > 64 * 1024) return null;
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
