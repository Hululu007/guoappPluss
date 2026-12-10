import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;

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
/// 通道两条，自动选路（见 docs/sync-architecture.md）：
/// - 局域网优先：同码设备 UDP 广播/组播发现（只广播房间号前缀，
///   不广播码本身），HTTP 双向交换快照，一次会话两边收敛；
/// - 中继兜底：跨网（手机流量、异地电视）走中继，按房间号 GET/PUT，
///   快照端到端加密后才上传，中继只存密文、凭派生令牌鉴权，
///   ETag 条件写防并发覆盖。
/// 配对后由 [SyncCodeController] 全端自动同步（启动/回前台/数据变更
/// 防抖/定时/局域网被连入），不再要求用户打开同步页手动点。
///
/// 同步码是共享密钥：知道码就能读写该房间记录，请勿外传。
/// 配置存当前用户 settings（不进备份白名单、不进 WebDAV）。
const syncCodeBeaconPort = 48766;
const syncCodeMulticastGroup = '239.255.42.99';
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

/// 配对载荷：电视大屏二维码与复制粘贴共用同一格式，手机扫码/粘贴
/// 一次带齐同步码与中继地址，电视端不用遥控逐字输中继 URL。
/// 形如 `candy-sync://pair?v=2&code=ABCDE-FGHJK&relay=https%3A%2F%2F...`
String syncPairingPayload({required String code, String relayUrl = ''}) {
  final query = <String, String>{
    'v': '2',
    'code': formatSyncCode(code),
    if (relayUrl.trim().isNotEmpty) 'relay': relayUrl.trim(),
  };
  return Uri(
    scheme: 'candy-sync',
    host: 'pair',
    queryParameters: query,
  ).toString();
}

/// 解析配对载荷或裸同步码；无法识别返回 null。
({String code, String relayUrl})? parseSyncPairing(String input) {
  final text = input.trim();
  final bare = normalizeSyncCode(text);
  if (bare != null) return (code: bare, relayUrl: '');
  final uri = Uri.tryParse(text);
  if (uri == null || uri.scheme != 'candy-sync') return null;
  final code = normalizeSyncCode(uri.queryParameters['code'] ?? '');
  if (code == null) return null;
  return (code: code, relayUrl: uri.queryParameters['relay']?.trim() ?? '');
}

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
    this.autoSync = true,
  });

  final String code;
  final String relayUrl;
  final int lastSyncAt;

  /// 配对后自动同步（启动/回前台/变更/定时/常驻监听）；关掉只保留手动。
  final bool autoSync;

  bool get paired => code.isNotEmpty;

  SyncCodeConfig copyWith({
    String? code,
    String? relayUrl,
    int? lastSyncAt,
    bool? autoSync,
  }) => SyncCodeConfig(
    code: code ?? this.code,
    relayUrl: relayUrl ?? this.relayUrl,
    lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    autoSync: autoSync ?? this.autoSync,
  );

  Map<String, dynamic> toJson() => {
    'code': code,
    'relayUrl': relayUrl,
    'lastSyncAt': lastSyncAt,
    'autoSync': autoSync,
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
      autoSync: raw['autoSync'] is bool ? raw['autoSync'] as bool : true,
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
      // 全网广播在部分路由器/AP 隔离下被丢，子网广播与组播各补一条路；
      // 电视有线 + 手机 Wi-Fi 同网段时子网广播最稳。
      final targets = <InternetAddress>{
        InternetAddress('255.255.255.255'),
        InternetAddress(syncCodeMulticastGroup),
        for (final host in addresses)
          if (isPrivateIpv4(host))
            InternetAddress('${host.split('.').take(3).join('.')}.255'),
      };
      while (!_closed) {
        for (final target in targets) {
          try {
            socket.send(packet, target, syncCodeBeaconPort);
          } catch (_) {}
        }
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
    try {
      socket.joinMulticast(InternetAddress(syncCodeMulticastGroup));
    } catch (_) {}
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

/// 中继密文信封 v2：同步码派生密钥，HMAC-SHA256 流加密 +
/// encrypt-then-MAC。中继（含自建服务器）只见密文与房间号，
/// 读不到观看记录；篡改会被 MAC 拦下。旧版明文快照仍可读，
/// 下一次写入自动升级为密文。
List<int> _keyBytes(String label, String code) =>
    sha256.convert(utf8.encode('candy-sync-$label:$code')).bytes;

List<int> _xorKeystream(List<int> key, List<int> nonce, List<int> data) {
  final out = List<int>.filled(data.length, 0);
  var offset = 0;
  var counter = 0;
  while (offset < data.length) {
    final block = Hmac(sha256, key).convert([
      ...nonce,
      counter >> 24 & 0xff,
      counter >> 16 & 0xff,
      counter >> 8 & 0xff,
      counter & 0xff,
    ]).bytes;
    for (var i = 0; i < block.length && offset < data.length; i++) {
      out[offset] = data[offset] ^ block[i];
      offset++;
    }
    counter++;
  }
  return out;
}

String encryptRelaySnapshot(String code, SyncSnapshot snapshot) {
  final random = Random.secure();
  final nonce = List<int>.generate(16, (_) => random.nextInt(256));
  final plain = utf8.encode(snapshot.encode());
  final cipher = _xorKeystream(_keyBytes('enc', code), nonce, plain);
  final mac = Hmac(
    sha256,
    _keyBytes('mac', code),
  ).convert([...nonce, ...cipher]).bytes;
  return jsonEncode({
    'v': 2,
    'nonce': base64Encode(nonce),
    'data': base64Encode(cipher),
    'mac': base64Encode(mac),
  });
}

SyncSnapshot decryptRelaySnapshot(String code, String body) {
  final decoded = jsonDecode(body);
  if (decoded is Map && decoded['v'] == 2) {
    final nonce = base64Decode(decoded['nonce'] as String);
    final cipher = base64Decode(decoded['data'] as String);
    final mac = base64Decode(decoded['mac'] as String);
    final expected = Hmac(
      sha256,
      _keyBytes('mac', code),
    ).convert([...nonce, ...cipher]).bytes;
    var difference = mac.length ^ expected.length;
    for (var i = 0; i < mac.length && i < expected.length; i++) {
      difference |= mac[i] ^ expected[i];
    }
    if (difference != 0) throw StateError(tr('同步数据无效'));
    final plain = _xorKeystream(_keyBytes('enc', code), nonce, cipher);
    return SyncSnapshot.decode(utf8.decode(plain));
  }
  // 旧版明文（v1）兼容读。
  return SyncSnapshot.decode(body);
}

/// 中继条件写冲突：另一台设备刚写过，需重新拉取合并再写。
class SyncRelayConflict implements Exception {
  const SyncRelayConflict();
}

class RelaySnapshot {
  const RelaySnapshot(this.snapshot, this.etag);
  final SyncSnapshot? snapshot;
  final String? etag;
}

Future<RelaySnapshot> fetchRelay({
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
      return const RelaySnapshot(null, null);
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
    return RelaySnapshot(
      decryptRelaySnapshot(code, utf8.decode(buffer.takeBytes())),
      response.headers.value(HttpHeaders.etagHeader),
    );
  } finally {
    client.close(force: true);
  }
}

Future<SyncSnapshot?> fetchRelaySnapshot({
  required String relayUrl,
  required String code,
}) async => (await fetchRelay(relayUrl: relayUrl, code: code)).snapshot;

Future<String?> pushRelaySnapshot({
  required String relayUrl,
  required String code,
  required SyncSnapshot snapshot,
  String? ifMatch,
  bool ifNoneMatch = false,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .putUrl(_relayRoomUri(relayUrl, code))
        .timeout(const Duration(seconds: 10));
    request.headers
      ..contentType = ContentType.json
      ..set(HttpHeaders.authorizationHeader, 'Bearer ${syncAuthToken(code)}');
    if (ifMatch != null) {
      request.headers.set(HttpHeaders.ifMatchHeader, ifMatch);
    } else if (ifNoneMatch) {
      request.headers.set(HttpHeaders.ifNoneMatchHeader, '*');
    }
    request.write(encryptRelaySnapshot(code, snapshot));
    final response = await request.close().timeout(const Duration(seconds: 20));
    await response.drain<void>();
    if (response.statusCode == HttpStatus.preconditionFailed) {
      throw const SyncRelayConflict();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(tr('中继写入失败（{0}）', [response.statusCode]));
    }
    return response.headers.value(HttpHeaders.etagHeader);
  } finally {
    client.close(force: true);
  }
}

/// 同步编排：合并一律走 [mergeSyncSnapshots] 并经 LocalStore 落盘，
/// epoch 守卫防切用户串数据。
class SyncCodeService {
  SyncCodeService(this.store);

  /// 全端共用一个服务实例：自动同步控制器与同步页不能各开一个监听端。
  static final _shared = Expando<SyncCodeService>('syncCodeService');
  factory SyncCodeService.shared(LocalStore store) =>
      _shared[store] ??= SyncCodeService(store);

  final LocalStore store;
  SyncCodeServer? _server;
  String _listeningCode = '';
  Future<void> _tail = Future.value();

  /// 串行化同步会话：自动触发与手动点击撞车时排队，不并发交换。
  Future<T> _exclusive<T>(Future<T> Function() task) {
    final run = _tail.then((_) => task());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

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

  /// 局域网常驻监听：配对后一直开着（电视尤其重要——没人会去电视上
  /// 点同步，手机连入即双向收敛）。换码/解绑/切用户时自动重启。
  Future<void> startListening() async {
    final config = store.syncCodeConfig;
    if (!config.paired || store.locked) {
      await stopListening();
      return;
    }
    if (_server != null && _listeningCode == config.code) return;
    await stopListening();
    _listeningCode = config.code;
    _server = await SyncCodeServer.start(
      code: config.code,
      onExchange: (remote) => _exclusive(() => _mergeAndApply(remote)),
    );
  }

  Future<void> stopListening() async {
    await _server?.close();
    _server = null;
    _listeningCode = '';
  }

  /// 立即同步：局域网优先逐台交换，配了中继再走中继兜底。
  /// [quiet] 为自动同步用：没找到设备不算失败，静默等下个触发点。
  Future<SyncCodeResult> syncNow({
    String? manualHost,
    int? manualPort,
    bool quiet = false,
  }) => _exclusive(
    () =>
        _syncNow(manualHost: manualHost, manualPort: manualPort, quiet: quiet),
  );

  Future<SyncCodeResult> _syncNow({
    String? manualHost,
    int? manualPort,
    bool quiet = false,
  }) async {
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
      // ETag 条件写：并发设备刚写过就重拉重合并，最多三轮，不丢数据。
      for (var attempt = 0; ; attempt++) {
        final fetched = await fetchRelay(
          relayUrl: config.relayUrl,
          code: config.code,
        );
        final local = await store.exportSyncSnapshot();
        final result = mergeSyncSnapshots(
          local,
          fetched.snapshot ?? SyncSnapshot.empty(),
        );
        if (result.localChanged) {
          localChanged = true;
          await store.applySyncSnapshot(
            result.merged,
            epoch: store.profileEpoch,
          );
        }
        if (!result.remoteChanged && fetched.snapshot != null) break;
        try {
          await pushRelaySnapshot(
            relayUrl: config.relayUrl,
            code: config.code,
            snapshot: result.merged,
            ifMatch: fetched.etag,
            ifNoneMatch: fetched.snapshot == null,
          );
          break;
        } on SyncRelayConflict {
          if (attempt >= 2) rethrow;
        }
      }
      relayUsed = true;
    }
    if (peers == 0 && !relayUsed && !quiet) {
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

/// 全端自动同步控制器：配对一次，之后不用再打开同步页。
///
/// 触发点（手机/平板/PC/电视同一套）：
/// - 启动后、回前台（冷却 60 秒）：拉别人刚看的进度；
/// - 本机记录变更防抖 8 秒、切后台：把自己刚看的推出去；
/// - 定时 5 分钟：电视常开不切前台也靠它 + 局域网常驻监听收敛；
/// - 局域网监听常开：同码设备连入即双向交换（电视零操作）。
/// 跨网设备没有局域网路时走中继；两条路都通时局域网先、中继补。
class SyncCodeController {
  SyncCodeController(
    this.store, {
    this.startDelay = const Duration(seconds: 3),
    this.debounceDelay = const Duration(seconds: 8),
    this.resumeCooldown = const Duration(seconds: 60),
    this.periodicInterval = const Duration(minutes: 5),
  }) : _service = SyncCodeService.shared(store) {
    _signature = _currentSignature();
    store.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    if (_enabled) {
      unawaited(_service.startListening());
      _schedule(startDelay);
      _startPeriodic();
    }
  }

  final LocalStore store;
  final Duration startDelay;
  final Duration debounceDelay;
  final Duration resumeCooldown;
  final Duration periodicInterval;
  final SyncCodeService _service;
  Timer? _timer;
  Timer? _periodic;
  var _dirty = false;
  var _syncing = false;
  var _disposed = false;
  DateTime? _lastRunAt;
  DateTime? _suppressDirtyUntil;
  String _signature = '';

  bool get _enabled {
    final config = store.syncCodeConfig;
    return !_disposed && !store.locked && config.paired && config.autoSync;
  }

  String _currentSignature() {
    final config = store.syncCodeConfig;
    return '${store.profileEpoch}|${store.locked}|${config.code}|'
        '${config.relayUrl}|${config.autoSync}';
  }

  void _onStoreChanged() {
    if (_disposed) return;
    final next = _currentSignature();
    if (next == _signature) return;
    _signature = next;
    _timer?.cancel();
    _periodic?.cancel();
    if (_enabled) {
      unawaited(_service.startListening());
      _schedule(startDelay);
      _startPeriodic();
    } else {
      // 解绑/锁定/关自动：监听也停，不留裸奔端口。
      unawaited(_service.stopListening());
    }
  }

  void _onSyncDataChanged(bool immediate) {
    if (_disposed || !_enabled) return;
    final suppress = _suppressDirtyUntil;
    if (suppress != null && DateTime.now().isBefore(suppress)) return;
    _dirty = true;
    if (immediate) _schedule(debounceDelay);
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(_run()));
  }

  void _startPeriodic() {
    _periodic?.cancel();
    _periodic = Timer.periodic(periodicInterval, (_) {
      if (_enabled) unawaited(_run());
    });
  }

  void onResumed() {
    if (!_enabled) return;
    unawaited(_service.startListening());
    final last = _lastRunAt;
    if (_dirty ||
        last == null ||
        DateTime.now().difference(last) >= resumeCooldown) {
      unawaited(_run());
    }
  }

  void onPaused() {
    if (_enabled && _dirty) unawaited(_run());
  }

  Future<void> _run() async {
    if (_syncing || !_enabled) return;
    _syncing = true;
    try {
      await _service.startListening();
      await _service.syncNow(quiet: true);
      _dirty = false;
      _lastRunAt = DateTime.now();
      // 刚合并进来的远端数据不算本机新变更，防自触发循环。
      _suppressDirtyUntil = DateTime.now().add(const Duration(seconds: 2));
    } catch (_) {
      // 自动同步失败静默：下个触发点/定时再试，手动同步会报具体错。
    } finally {
      _syncing = false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _periodic?.cancel();
    store.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    unawaited(_service.stopListening());
  }
}
