import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'app_language.dart';
import 'lan_module_server.dart' show isPrivateIpv4, localLanAddresses;
import 'local_store.dart';
import 'webdav_sync_data.dart';

/// 全端免注册同步码。
///
/// 一台设备生成同步码，其他设备输入同一码即配对（TV 遥控可输：
/// 10 位大写字母数字、去掉易混字符，分两组显示）。同步内容复用
/// [SyncSnapshot]（历史/追剧收藏/搜索 + 删除墓碑），合并复用
/// [mergeSyncSnapshots]：冲突以新者为准，删除靠墓碑传播、防误删。
///
/// 通道两条，任选其一或同时：
/// - 局域网：同码设备 UDP 广播发现（只广播房间号前缀，不广播码本身），
///   HTTP 双向交换快照，一次会话两边收敛；
/// - 中继（可选）：用户自填中继地址，按房间号 GET/PUT 快照，
///   适合不在同一网络的设备。中继只存快照，凭同步码派生的令牌鉴权。
///
/// 同步码是共享密钥：知道码就能读写该房间记录，请勿外传。
/// 配置存当前用户 settings（不进备份白名单、不进 WebDAV）。
const syncCodeBeaconPort = 48766;
const _maxPayloadBytes = 8 * 1024 * 1024;
const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'; // 32 字符，无 I/L/O/U
const _codeLength = 10; // 50 bit 熵

String generateSyncCode() {
  final random = Random.secure();
  return List.generate(
    _codeLength,
    (_) => _alphabet[random.nextInt(_alphabet.length)],
  ).join();
}

/// 归一化用户输入：去分隔符/空格、转大写、易混字符纠正（O→0、I/L→1）。
/// 不合法返回 null。
String? normalizeSyncCode(String input) {
  final cleaned = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-_]'), '')
      .replaceAll('O', '0')
      .replaceAll('I', '1')
      .replaceAll('L', '1');
  if (cleaned.length != _codeLength) return null;
  if (!cleaned.split('').every(_alphabet.contains)) return null;
  return cleaned;
}

String formatSyncCode(String code) =>
    '${code.substring(0, 5)}-${code.substring(5)}';

String _digest(String label, String code) =>
    sha256.convert(utf8.encode('candy-sync-$label:$code')).toString();

/// 房间号：中继路径与局域网发现用，不可逆推同步码。
String syncRoomId(String code) => _digest('room', code);

/// 鉴权令牌：交换快照时证明持有同步码。
String syncAuthToken(String code) => _digest('auth', code);

bool _tokenMatches(String submitted, String expected) {
  if (submitted.length != expected.length) return false;
  var difference = 0;
  for (var i = 0; i < submitted.length; i++) {
    difference |= submitted.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return difference == 0;
}

class SyncCodeConfig {
  const SyncCodeConfig({
    this.code = '',
    this.relayUrl = '',
    this.lastSyncAt = 0,
  });

  final String code;
  final String relayUrl;
  final int lastSyncAt;

  bool get paired => code.isNotEmpty;

  SyncCodeConfig copyWith({String? code, String? relayUrl, int? lastSyncAt}) =>
      SyncCodeConfig(
        code: code ?? this.code,
        relayUrl: relayUrl ?? this.relayUrl,
        lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      );

  Map<String, dynamic> toJson() => {
    'code': code,
    'relayUrl': relayUrl,
    'lastSyncAt': lastSyncAt,
  };

  factory SyncCodeConfig.fromJson(Object? raw) {
    if (raw is! Map) return const SyncCodeConfig();
    final code = raw['code'] is String
        ? normalizeSyncCode(raw['code'] as String) ?? ''
        : '';
    return SyncCodeConfig(
      code: code,
      relayUrl: raw['relayUrl'] is String ? raw['relayUrl'] as String : '',
      lastSyncAt: raw['lastSyncAt'] is int ? raw['lastSyncAt'] as int : 0,
    );
  }
}

class SyncCodeResult {
  const SyncCodeResult({
    required this.peers,
    required this.relayUsed,
    required this.localChanged,
  });

  final int peers;
  final bool relayUsed;
  final bool localChanged;
}

/// 局域网监听端：同码设备连入交换快照。交换回调负责合并并落盘，
/// 返回合并后快照给对方，两边一次收敛。
class SyncCodeServer {
  SyncCodeServer._(
    this._server,
    this._code,
    this.addresses,
    this._onExchange,
    this._deviceName,
  ) {
    _server.listen(_handle, onError: (_, _) {});
    unawaited(_beacon());
  }

  final HttpServer _server;
  final String _code;
  final List<String> addresses;
  final Future<SyncSnapshot> Function(SyncSnapshot remote) _onExchange;
  final String _deviceName;
  RawDatagramSocket? _beaconSocket;
  var _closed = false;
  var _failures = 0;

  int get port => _server.port;
  List<String> get endpoints => [for (final host in addresses) '$host:$port'];

  static Future<SyncCodeServer> start({
    required String code,
    required Future<SyncSnapshot> Function(SyncSnapshot remote) onExchange,
    String? deviceName,
    InternetAddress? bindAddress,
  }) async {
    final addresses = await localLanAddresses();
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
    );
    final host = Platform.localHostname.trim();
    return SyncCodeServer._(
      server,
      code,
      addresses,
      onExchange,
      deviceName ?? (host.isEmpty ? tr('糖果设备') : host),
    );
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
      final packet = utf8.encode(
        jsonEncode({
          'app': 'candy-sync',
          'v': 1,
          'room': syncRoomId(_code).substring(0, 16),
          'name': _deviceName,
          'port': port,
        }),
      );
      while (!_closed) {
        try {
          socket.send(
            packet,
            InternetAddress('255.255.255.255'),
            syncCodeBeaconPort,
          );
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    } catch (_) {
      // 广播不可用时仍可手动填 IP:端口。
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _beaconSocket?.close();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final remote = request.connectionInfo?.remoteAddress.address ?? '';
      if (!isPrivateIpv4(remote) && remote != '127.0.0.1') {
        await _respond(request, HttpStatus.forbidden, tr('仅限局域网内使用'));
        return;
      }
      if (request.method != 'POST' || request.uri.path != '/sync') {
        await _respond(request, HttpStatus.notFound, tr('页面不存在'));
        return;
      }
      if (_failures >= 10) {
        await _respond(request, HttpStatus.tooManyRequests, tr('尝试次数过多'));
        return;
      }
      final bytes = await _readLimited(request, _maxPayloadBytes);
      if (bytes == null) {
        await _respond(request, HttpStatus.requestEntityTooLarge, tr('同步数据过大'));
        return;
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map ||
          decoded['auth'] is! String ||
          !_tokenMatches(decoded['auth'] as String, syncAuthToken(_code))) {
        _failures++;
        await _respond(request, HttpStatus.forbidden, tr('同步码不正确'));
        return;
      }
      final remoteSnapshot = SyncSnapshot.decode(
        jsonEncode(decoded['snapshot']),
      );
      final merged = await _onExchange(remoteSnapshot);
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..write(jsonEncode({'snapshot': jsonDecode(merged.encode())}));
      await request.response.close();
    } catch (_) {
      try {
        await _respond(request, HttpStatus.internalServerError, tr('处理失败，请重试'));
      } catch (_) {}
    }
  }

  Future<List<int>?> _readLimited(HttpRequest request, int limit) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  Future<void> _respond(HttpRequest request, int status, String body) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.text
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(body);
    await request.response.close();
  }
}

class SyncCodePeer {
  const SyncCodePeer({
    required this.name,
    required this.host,
    required this.port,
  });
  final String name;
  final String host;
  final int port;
  String get address => '$host:$port';
}

/// 发现同一局域网内同码正在监听的设备。
Future<List<SyncCodePeer>> discoverSyncCodePeers({
  required String code,
  Duration timeout = const Duration(milliseconds: 3500),
}) async {
  final room = syncRoomId(code).substring(0, 16);
  final found = <String, SyncCodePeer>{};
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      syncCodeBeaconPort,
      reuseAddress: true,
      reusePort: true,
    );
  } catch (_) {
    return const [];
  }
  final done = Completer<void>();
  final timer = Timer(timeout, () {
    if (!done.isCompleted) done.complete();
  });
  final subscription = socket.listen((event) {
    if (event != RawSocketEvent.read) return;
    final datagram = socket!.receive();
    if (datagram == null || datagram.data.length > 2048) return;
    try {
      final decoded = jsonDecode(utf8.decode(datagram.data));
      if (decoded is! Map ||
          decoded['app'] != 'candy-sync' ||
          decoded['room'] != room) {
        return;
      }
      final port = decoded['port'];
      if (port is! int || port <= 0 || port > 65535) return;
      final host = datagram.address.address;
      if (!isPrivateIpv4(host) && host != '127.0.0.1') return;
      final name = decoded['name'] is String
          ? (decoded['name'] as String).trim()
          : '';
      found['$host:$port'] = SyncCodePeer(
        name: name.isEmpty ? host : name,
        host: host,
        port: port,
      );
    } catch (_) {}
  }, onError: (_) {});
  await done.future;
  timer.cancel();
  await subscription.cancel();
  socket.close();
  return found.values.toList();
}

/// 与一台同码设备双向交换：发本机快照，收合并后快照。
Future<SyncSnapshot> exchangeWithPeer({
  required String code,
  required String host,
  required int port,
  required SyncSnapshot local,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final request = await client
        .post(host, port, '/sync')
        .timeout(const Duration(seconds: 8));
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'auth': syncAuthToken(code),
        'snapshot': jsonDecode(local.encode()),
      }),
    );
    final response = await request.close().timeout(const Duration(seconds: 20));
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (buffer.length + chunk.length > _maxPayloadBytes) {
        throw StateError(tr('同步数据过大'));
      }
      buffer.add(chunk);
    }
    final body = utf8.decode(buffer.takeBytes());
    if (response.statusCode != HttpStatus.ok) {
      throw StateError(body.trim().isEmpty ? tr('同步失败') : body.trim());
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw StateError(tr('同步数据无效'));
    return SyncSnapshot.decode(jsonEncode(decoded['snapshot']));
  } on StateError {
    rethrow;
  } catch (_) {
    throw StateError(tr('连接对方设备失败，请确认两台设备在同一 Wi-Fi'));
  } finally {
    client.close(force: true);
  }
}

/// 中继通道：GET 房间快照合并后 PUT 回去。中继协议极简：
/// `GET {relay}/room/{roomId}`（404 视为尚无数据）、
/// `PUT {relay}/room/{roomId}`，均带 `Authorization: Bearer <令牌>`。
Uri _relayRoomUri(String relayUrl, String code) {
  final parsed = Uri.tryParse(relayUrl.trim());
  // 回环 http 不出本机，与局域网私网地址同等放行。
  final loopback =
      parsed != null &&
      (parsed.host == '127.0.0.1' ||
          parsed.host == '::1' ||
          parsed.host == 'localhost');
  if (parsed == null ||
      (parsed.scheme != 'https' &&
          !(parsed.scheme == 'http' &&
              (loopback || isPrivateIpv4(parsed.host)))) ||
      parsed.host.isEmpty) {
    throw FormatException(tr('中继地址需为 https:// 开头（局域网可用 http://）'));
  }
  final segments = [
    ...parsed.pathSegments.where((s) => s.isNotEmpty),
    'room',
    syncRoomId(code),
  ];
  return parsed.replace(pathSegments: segments);
}

Future<SyncSnapshot?> fetchRelaySnapshot({
  required String relayUrl,
  required String code,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .getUrl(_relayRoomUri(relayUrl, code))
        .timeout(const Duration(seconds: 10));
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${syncAuthToken(code)}',
    );
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      return null;
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (buffer.length + chunk.length > _maxPayloadBytes) {
        throw StateError(tr('同步数据过大'));
      }
      buffer.add(chunk);
    }
    if (response.statusCode != HttpStatus.ok) {
      throw StateError(tr('中继读取失败（{0}）', [response.statusCode]));
    }
    return SyncSnapshot.decode(utf8.decode(buffer.takeBytes()));
  } finally {
    client.close(force: true);
  }
}

Future<void> pushRelaySnapshot({
  required String relayUrl,
  required String code,
  required SyncSnapshot snapshot,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .putUrl(_relayRoomUri(relayUrl, code))
        .timeout(const Duration(seconds: 10));
    request.headers
      ..contentType = ContentType.json
      ..set(HttpHeaders.authorizationHeader, 'Bearer ${syncAuthToken(code)}');
    request.write(snapshot.encode());
    final response = await request.close().timeout(const Duration(seconds: 20));
    await response.drain<void>();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(tr('中继写入失败（{0}）', [response.statusCode]));
    }
  } finally {
    client.close(force: true);
  }
}

/// 同步编排：合并一律走 [mergeSyncSnapshots] 并经 LocalStore 落盘，
/// epoch 守卫防切用户串数据。
class SyncCodeService {
  SyncCodeService(this.store);

  final LocalStore store;
  SyncCodeServer? _server;

  bool get listening => _server != null;
  List<String> get endpoints => _server?.endpoints ?? const [];

  Future<SyncSnapshot> _mergeAndApply(SyncSnapshot remote) async {
    final epoch = store.profileEpoch;
    final local = await store.exportSyncSnapshot();
    final merged = mergeSyncSnapshots(local, remote);
    if (merged.localChanged) {
      await store.applySyncSnapshot(merged.merged, epoch: epoch);
    }
    return merged.merged;
  }

  /// 开始局域网监听（打开同步页时调用），同码设备可主动连入。
  Future<void> startListening() async {
    final config = store.syncCodeConfig;
    if (!config.paired || _server != null) return;
    _server = await SyncCodeServer.start(
      code: config.code,
      onExchange: _mergeAndApply,
    );
  }

  Future<void> stopListening() async {
    await _server?.close();
    _server = null;
  }

  /// 立即同步：发现局域网同码设备逐台交换；配了中继再走中继。
  Future<SyncCodeResult> syncNow({String? manualHost, int? manualPort}) async {
    final config = store.syncCodeConfig;
    if (!config.paired) throw StateError(tr('请先生成或输入同步码'));
    var peers = 0;
    var localChanged = false;
    var relayUsed = false;
    final targets = <SyncCodePeer>[
      if (manualHost != null && manualPort != null)
        SyncCodePeer(name: manualHost, host: manualHost, port: manualPort),
      ...await discoverSyncCodePeers(code: config.code),
    ];
    final seen = <String>{};
    for (final peer in targets) {
      if (!seen.add(peer.address)) continue;
      // 跳过连自己（本机监听端点）。
      if (endpoints.contains(peer.address)) continue;
      final local = await store.exportSyncSnapshot();
      final merged = await exchangeWithPeer(
        code: config.code,
        host: peer.host,
        port: peer.port,
        local: local,
      );
      final epoch = store.profileEpoch;
      final result = mergeSyncSnapshots(local, merged);
      if (result.localChanged) {
        localChanged = true;
        await store.applySyncSnapshot(result.merged, epoch: epoch);
      }
      peers++;
    }
    if (config.relayUrl.trim().isNotEmpty) {
      final remote = await fetchRelaySnapshot(
        relayUrl: config.relayUrl,
        code: config.code,
      );
      final local = await store.exportSyncSnapshot();
      final result = mergeSyncSnapshots(local, remote ?? SyncSnapshot.empty());
      if (result.localChanged) {
        localChanged = true;
        await store.applySyncSnapshot(result.merged, epoch: store.profileEpoch);
      }
      if (result.remoteChanged || remote == null) {
        await pushRelaySnapshot(
          relayUrl: config.relayUrl,
          code: config.code,
          snapshot: result.merged,
        );
      }
      relayUsed = true;
    }
    if (peers == 0 && !relayUsed) {
      throw StateError(tr('没找到同码设备：请在另一台设备打开同步页，或填写中继地址'));
    }
    await store.setSyncCodeConfig(
      config.copyWith(lastSyncAt: DateTime.now().millisecondsSinceEpoch),
    );
    return SyncCodeResult(
      peers: peers,
      relayUsed: relayUsed,
      localChanged: localChanged,
    );
  }
}
