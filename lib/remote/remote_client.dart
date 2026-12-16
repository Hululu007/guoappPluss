import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../app_language.dart';
import '../lan_util.dart' show isPrivateIpv4;
import 'remote_protocol.dart';

/// 配对令牌失效（电视解除配对）：界面据此清记忆退回配对，
/// 不靠文案匹配（英文下子串不成立）。
class RemoteUnauthorized extends StateError {
  RemoteUnauthorized(super.message);
}

/// 自动连接前身份验证结果。
enum RemoteVerifyResult {
  /// 对端证明了持有记住的令牌，可以带令牌连接。
  ok,

  /// 对端设备 id 与记住的一致，但令牌代次已变（电视解除
  /// 配对轮换过令牌）：记忆已失效。注意广播可伪造 id，
  /// 调用方只能对记住的 host:port 主动探测结果据此清记忆。
  staleToken,

  /// 证明对不上：伪造广播、转发挑战或对端不是记住的电视。
  /// 不清记忆、不发令牌。
  mismatch,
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

  /// 手动地址解析：`192.168.1.8:48768`。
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

  /// 自动连接前验证对端身份：只发随机 nonce，不发令牌。
  /// 对端须回 HMAC(令牌, nonce+设备id+目标host:port)，
  /// 伪造广播/转发挑战都算不出。网络错误原样抛，调用方
  /// 当作连不上跳过；旧版电视无 /verify 会抛 StateError。
  Future<RemoteVerifyResult> verifyRemembered(String expectedId) async {
    final random = Random.secure();
    final nonce = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final body = await _post('/verify', {'nonce': nonce, 'host': device.host, 'port': device.port}, authorized: false);
    final id = body['id']?.toString() ?? '';
    final proof = body['proof']?.toString() ?? '';
    final epoch = body['epoch']?.toString() ?? '';
    // 记住的 id 为空（旧记忆）时用对端自报 id 验算：攻击者
    // 不持有令牌仍算不出证明，host 绑定防转发不变。
    final deviceId = expectedId.isNotEmpty ? expectedId : id;
    if (deviceId.isEmpty || (expectedId.isNotEmpty && id != expectedId)) {
      return RemoteVerifyResult.mismatch;
    }
    final expectedProof = remoteVerifyProof(
      token: _token,
      nonce: nonce,
      deviceId: deviceId,
      host: device.host,
      port: device.port,
    );
    if (remoteProofMatches(proof, expectedProof)) {
      pairedDeviceId = deviceId;
      return RemoteVerifyResult.ok;
    }
    // id 对得上但令牌代次变了：真电视解除过配对。广播候选
    // 的 id 可伪造，是否清记忆由调用方按候选来源决定。
    if (expectedId.isNotEmpty &&
        epoch.isNotEmpty &&
        !remoteProofMatches(
          epoch,
          remoteTokenEpoch(token: _token, deviceId: deviceId),
        )) {
      return RemoteVerifyResult.staleToken;
    }
    return RemoteVerifyResult.mismatch;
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
      // 409 不止「没在播放」：同步/载入忙锁也是 409 且带
      // 服务端文案，必须透传，不能误报成没播放。
      final message = body['message']?.toString();
      if (message != null && message.isNotEmpty) {
        throw StateError(message);
      }
      if (body['error'] == 'idle') {
        throw StateError(tr('电视上还没有在播放，先推一部剧过去'));
      }
      throw StateError(tr('遥控失败（{0}）', [response.statusCode]));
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
