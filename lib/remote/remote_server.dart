import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../current_playback.dart';
import '../lan_module_server.dart' show isPrivateIpv4, localLanAddresses;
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
  var _pairFailures = 0;
  DateTime? _pairLockedUntil;
  var _starting = false;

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
      _server = server;
      final random = Random.secure();
      _pin = List.generate(4, (_) => random.nextInt(10)).join();
      _token = List.generate(
        24,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
      ).join();
      _pairedHost = null;
      _pairFailures = 0;
      _pairLockedUntil = null;
      final host = Platform.localHostname.trim();
      _deviceName = host.isEmpty ? tr('糖果电视') : host;
      server.listen(_handle, onError: (_, _) {});
      unawaited(_beacon());
      notifyListeners();
    } catch (_) {
      // 端口/网络不可用时静默失败，遥控页会显示未开启。
      _server = null;
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _beaconSocket?.close();
    _beaconSocket = null;
    final server = _server;
    _server = null;
    _pairedHost = null;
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
      _token.isNotEmpty && request.headers.value('x-remote-token') == _token;

  Future<void> _pair(HttpRequest request, String remote) async {
    final lockedUntil = _pairLockedUntil;
    if (lockedUntil != null && DateTime.now().isBefore(lockedUntil)) {
      await _respond(request, HttpStatus.tooManyRequests, {'error': 'locked'});
      return;
    }
    final body = await _readJson(request);
    if (body?['pin']?.toString() != _pin) {
      _pairFailures++;
      if (_pairFailures >= 5) {
        _pairFailures = 0;
        _pairLockedUntil = DateTime.now().add(const Duration(seconds: 60));
      }
      await _respond(request, HttpStatus.unauthorized, {'error': 'bad pin'});
      return;
    }
    _pairFailures = 0;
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
        unawaited(session.seekTo(Duration(seconds: value.round())));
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
    await for (final chunk in request) {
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
