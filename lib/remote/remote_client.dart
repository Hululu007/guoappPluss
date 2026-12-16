import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_language.dart';
import '../lan_util.dart' show isPrivateIpv4;
import 'remote_protocol.dart';

/// 配对令牌失效（电视解除配对）：界面据此清记忆退回配对，
/// 不靠文案匹配（英文下子串不成立）。
class RemoteUnauthorized extends StateError {
  RemoteUnauthorized(super.message);
}

/// 手机端遥控客户端：发现电视、配对、轮询状态、发指令。
class RemoteClient {
  RemoteClient(this.device);

  final RemoteDevice device;
  String _token = '';
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 4);

  bool get paired => _token.isNotEmpty;
  String get token => _token;
  String pairedDeviceId = '';

  /// 恢复记住的配对令牌，免重复输码。
  void restoreToken(String token) => _token = token;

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
        if (datagram == null || datagram.data.length > 2048) return;
        final host = datagram.address.address;
        if (!isPrivateIpv4(host) && host != '127.0.0.1') return;
        try {
          final decoded = jsonDecode(utf8.decode(datagram.data));
          if (decoded is! Map || decoded['app'] != remoteAppTag) return;
          final port = (decoded['port'] as num?)?.toInt();
          if (port == null || port <= 0 || port > 65535) return;
          final rawName = decoded['name']?.toString().trim() ?? '';
          final rawId = decoded['id']?.toString() ?? '';
          final device = RemoteDevice(
            id: rawId.length > 64 ? rawId.substring(0, 64) : rawId,
            name: rawName.isEmpty
                ? tr('糖果电视')
                : rawName.substring(
                    0,
                    rawName.length > 64 ? 64 : rawName.length,
                  ),
            host: host,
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
    // 手动地址也只许局域网/回环，避免把配对码 POST 到公网地址。
    if (!isPrivateIpv4(parts[0]) && parts[0] != '127.0.0.1') return null;
    return RemoteDevice(name: tr('手动设备'), host: parts[0], port: port);
  }

  Future<RemoteState> pair(String pin) async {
    final body = await _post('/pair', {'pin': pin.trim()}, authorized: false);
    final token = body['token'] as String?;
    if (token == null || token.isEmpty) {
      throw StateError(tr('配对失败，请核对电视上的配对码'));
    }
    _token = token;
    pairedDeviceId = body['id']?.toString() ?? device.id;
    final state = body['state'];
    return state is Map
        ? RemoteState.fromJson(Map<String, dynamic>.from(state))
        : const RemoteState(idle: true);
  }

  Future<RemoteState> state() async {
    final request = await _http.getUrl(_uri('/state'));
    request.followRedirects = false;
    request.headers.set('x-remote-token', _token);
    final response = await request.close().timeout(const Duration(seconds: 8));
    final body = await _decode(response);
    return RemoteState.fromJson(body);
  }

  /// 一键同步到电视：接口配置 and/or 记录设置备份。
  Future<String> syncToTv({String? vodConfig, String? backup}) async {
    final body = await _post(
      '/sync',
      {
        if (vodConfig != null) 'vodConfig': vodConfig,
        if (backup != null) 'backup': backup,
      },
      authorized: true,
      timeout: const Duration(seconds: 180),
    );
    return body['message']?.toString() ?? tr('同步完成');
  }

  Future<RemoteState> send(RemoteRequest command) async {
    final body = await _post('/cmd', command.toJson(), authorized: true);
    return RemoteState.fromJson(body);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload, {
    required bool authorized,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final request = await _http.postUrl(_uri(path));
    // 不跟随重定向：防冒充电视把带令牌的请求转去第三方。
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    if (authorized) request.headers.set('x-remote-token', _token);
    request.write(jsonEncode(payload));
    final response = await request.close().timeout(timeout);
    return _decode(response, timeout: timeout);
  }

  Future<Map<String, dynamic>> _decode(
    HttpClientResponse response, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    // 限长读取：冒充设备返回超大响应不能撑爆内存。
    final bytes = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      bytes.addAll(chunk);
      if (bytes.length > 256 * 1024) {
        throw StateError(tr('遥控失败（{0}）', [response.statusCode]));
      }
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (response.statusCode == HttpStatus.unauthorized) {
      throw RemoteUnauthorized(tr('配对码不对或已失效，请重新配对'));
    }
    if (response.statusCode == HttpStatus.tooManyRequests) {
      throw StateError(tr('配对失败太多次，稍等一分钟再试'));
    }
    if (response.statusCode == HttpStatus.conflict) {
      throw StateError(tr('电视上还没有在播放，先推一部剧过去'));
    }
    if (response.statusCode != HttpStatus.ok) {
      final message = body['message']?.toString();
      throw StateError(
        message == null || message.isEmpty
            ? tr('遥控失败（{0}）', [response.statusCode])
            : message,
      );
    }
    return body;
  }

  void close() => _http.close(force: true);
}
