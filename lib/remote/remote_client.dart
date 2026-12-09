import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_language.dart';
import 'remote_protocol.dart';

/// 手机端遥控客户端：发现电视、配对、轮询状态、发指令。
class RemoteClient {
  RemoteClient(this.device);

  final RemoteDevice device;
  String _token = '';
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 4);

  bool get paired => _token.isNotEmpty;

  Uri _uri(String path) => Uri.parse('http://${device.address}$path');

  /// 监听电视广播 [timeout] 时长，收集同局域网可遥控设备。
  static Future<List<RemoteDevice>> discover({
    Duration timeout = const Duration(milliseconds: 3500),
  }) async {
    final found = <String, RemoteDevice>{};
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? subscription;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        remoteBeaconPort,
        reuseAddress: true,
        reusePort: true,
      );
      subscription = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket?.receive();
        if (datagram == null) return;
        try {
          final decoded = jsonDecode(utf8.decode(datagram.data));
          if (decoded is! Map || decoded['app'] != remoteAppTag) return;
          final port = (decoded['port'] as num?)?.toInt();
          if (port == null || port <= 0) return;
          final device = RemoteDevice(
            name: decoded['name']?.toString() ?? tr('糖果电视'),
            host: datagram.address.address,
            port: port,
          );
          found[device.address] = device;
        } catch (_) {}
      });
      await Future<void>.delayed(timeout);
    } catch (_) {
      // 广播被路由器隔离时靠手动填 IP:端口。
    } finally {
      await subscription?.cancel();
      socket?.close();
    }
    return found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  /// 手动地址解析：`192.168.1.8:48767`。
  static RemoteDevice? parseAddress(String input) {
    final parts = input.trim().split(':');
    if (parts.length != 2) return null;
    final port = int.tryParse(parts[1]);
    if (port == null || port <= 0 || port > 65535) return null;
    if (InternetAddress.tryParse(parts[0]) == null) return null;
    return RemoteDevice(name: tr('手动设备'), host: parts[0], port: port);
  }

  Future<RemoteState> pair(String pin) async {
    final body = await _post('/pair', {'pin': pin.trim()}, authorized: false);
    final token = body['token'] as String?;
    if (token == null || token.isEmpty) {
      throw StateError(tr('配对失败，请核对电视上的配对码'));
    }
    _token = token;
    final state = body['state'];
    return state is Map
        ? RemoteState.fromJson(Map<String, dynamic>.from(state))
        : const RemoteState(idle: true);
  }

  Future<RemoteState> state() async {
    final request = await _http.getUrl(_uri('/state'));
    request.headers.set('x-remote-token', _token);
    final response = await request.close();
    final body = await _decode(response);
    return RemoteState.fromJson(body);
  }

  Future<RemoteState> send(RemoteRequest command) async {
    final body = await _post('/cmd', command.toJson(), authorized: true);
    return RemoteState.fromJson(body);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload, {
    required bool authorized,
  }) async {
    final request = await _http.postUrl(_uri(path));
    request.headers.contentType = ContentType.json;
    if (authorized) request.headers.set('x-remote-token', _token);
    request.write(jsonEncode(payload));
    final response = await request.close();
    return _decode(response);
  }

  Future<Map<String, dynamic>> _decode(HttpClientResponse response) async {
    final text = await utf8.decoder.bind(response).join();
    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (response.statusCode == HttpStatus.unauthorized) {
      throw StateError(tr('配对码不对或已失效，请重新配对'));
    }
    if (response.statusCode == HttpStatus.tooManyRequests) {
      throw StateError(tr('配对失败太多次，稍等一分钟再试'));
    }
    if (response.statusCode == HttpStatus.conflict) {
      throw StateError(tr('电视上还没有在播放，先推一部剧过去'));
    }
    if (response.statusCode != HttpStatus.ok) {
      throw StateError(tr('遥控失败（{0}）', [response.statusCode]));
    }
    return body;
  }

  void close() => _http.close(force: true);
}
