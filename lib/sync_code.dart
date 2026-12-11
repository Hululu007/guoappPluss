import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'app_language.dart';
import 'diary_service.dart';
import 'lan_module_server.dart' show isPrivateIpv4, localLanAddresses;
import 'local_store.dart';
import 'webdav_sync_data.dart';

/// 全端免注册同步码。
///
/// 一台设备生成同步码，其他设备输入同一码即配对（TV 遥控可输：
/// 13 位大写字母数字、去掉易混字符，分组显示）。同步内容复用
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
const _codeLength = 13; // 新码 65 bit 熵
const _legacyCodeLength = 10; // 旧码 50 bit，仅兼容已配对设备读/互通
const _kdfIterations = 100000; // PBKDF2-HMAC-SHA256（新码）

/// 旧 10 位码兼容到期日：此后只接受 13 位新码（输入/配对均拒绝旧码），
/// 给已配对设备留足迁移窗口。同步页旧码提示带此日期。
final legacySyncCodeSunset = DateTime.utc(2027, 6, 9);

bool legacySyncCodeExpired([DateTime? now]) =>
    !(now ?? DateTime.now()).toUtc().isBefore(legacySyncCodeSunset);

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
  // 旧 10 位码到期前继续可输入（已配对设备不丢配对与数据），
  // 新生成一律 13 位；到期后只收 13 位，见 [legacySyncCodeSunset]。
  if (cleaned.length == _legacyCodeLength && legacySyncCodeExpired()) {
    return null;
  }
  if (cleaned.length != _codeLength && cleaned.length != _legacyCodeLength) {
    return null;
  }
  if (!cleaned.split('').every(_alphabet.contains)) return null;
  return cleaned;
}

String formatSyncCode(String code) => code.length == _codeLength
    ? '${code.substring(0, 5)}-${code.substring(5, 9)}-${code.substring(9)}'
    : '${code.substring(0, 5)}-${code.substring(5)}';

/// 旧版 10 位码：强度较低（50 bit + 单次 SHA256 派生），
/// 建议换新码迁移；新码走 PBKDF2 派生与 v3 信封。
bool isLegacySyncCode(String code) => code.length == _legacyCodeLength;

/// 配对载荷：电视大屏二维码与复制粘贴共用同一格式，手机扫码/粘贴
/// 一次带齐同步码与中继地址，电视端不用遥控逐字输中继 URL。
/// 形如 `candy-sync://pair?v=2&code=ABCDE-FGHJ-KMNP&relay=https%3A%2F%2F...`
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

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 新码主密钥：PBKDF2-HMAC-SHA256 十万轮，之后按用途 HMAC 分域
/// （room/auth/enc/mac 互不相同）。旧码保持单次 SHA256 派生，
/// 保证与未升级设备/旧中继房间继续互通——派生方案由码长决定，
/// 不存在同一码两种房间号的静默分裂。
List<int> _deriveMasterKey(String code) {
  final prf = Hmac(sha256, utf8.encode(code));
  var value = prf.convert([...utf8.encode('candy-sync-v3'), 0, 0, 0, 1]).bytes;
  final result = List<int>.from(value);
  for (var i = 1; i < _kdfIterations; i++) {
    value = prf.convert(value).bytes;
    for (var j = 0; j < result.length; j++) {
      result[j] ^= value[j];
    }
  }
  return result;
}

// 单条目缓存：同一进程内派生只付一次（十万轮纯 Dart 约数百毫秒，
// 电视盒更慢）；换码即覆盖，不囤积多个码的密钥。
String? _cachedMasterCode;
List<int>? _cachedMasterKey;

List<int> _masterKey(String code) {
  final cached = _cachedMasterKey;
  if (cached != null && _cachedMasterCode == code) return cached;
  final derived = _deriveMasterKey(code);
  _cachedMasterCode = code;
  _cachedMasterKey = derived;
  return derived;
}

/// 提前在后台 Isolate 派生并缓存主密钥，避免首次同步/启动监听
/// 时在 UI 线程同步跑十万轮。失败不抛：真正使用时同步派生兜底。
Future<void> warmSyncCodeKeys(String code) async {
  if (code.length != _codeLength || _cachedMasterCode == code) return;
  try {
    final derived = await Isolate.run(() => _deriveMasterKey(code));
    _cachedMasterCode = code;
    _cachedMasterKey = derived;
  } catch (_) {
    // Isolate 不可用时 _masterKey 同步派生，功能不受影响。
  }
}

List<int> _labelKey(String label, String code) =>
    Hmac(sha256, _masterKey(code)).convert(utf8.encode(label)).bytes;

/// 房间号：中继路径与局域网发现用，不可逆推同步码。
String syncRoomId(String code) => code.length == _codeLength
    ? _hex(_labelKey('room', code))
    : _digest('room', code);

/// 鉴权令牌：交换快照时证明持有同步码。
String syncAuthToken(String code) => code.length == _codeLength
    ? _hex(_labelKey('auth', code))
    : _digest('auth', code);

class SyncCodeConfig {
  const SyncCodeConfig({
    this.code = '',
    this.relayUrl = '',
    this.lastSyncAt = 0,
    this.autoSync = true,
    this.lastErrorAt = 0,
    this.lastError = '',
  });

  final String code;
  final String relayUrl;
  final int lastSyncAt;

  /// 上次同步失败（时间 + 原因）：自动同步失败不再只进日志，
  /// 同步页直接可见；下次成功后清除。
  final int lastErrorAt;
  final String lastError;

  /// 配对后自动同步（启动/回前台/变更/定时/常驻监听）；关掉只保留手动。
  final bool autoSync;

  bool get paired => code.isNotEmpty;

  SyncCodeConfig copyWith({
    String? code,
    String? relayUrl,
    int? lastSyncAt,
    bool? autoSync,
    int? lastErrorAt,
    String? lastError,
  }) => SyncCodeConfig(
    code: code ?? this.code,
    relayUrl: relayUrl ?? this.relayUrl,
    lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    autoSync: autoSync ?? this.autoSync,
    lastErrorAt: lastErrorAt ?? this.lastErrorAt,
    lastError: lastError ?? this.lastError,
  );

  Map<String, dynamic> toJson() => {
    'code': code,
    'relayUrl': relayUrl,
    'lastSyncAt': lastSyncAt,
    'autoSync': autoSync,
    'lastErrorAt': lastErrorAt,
    'lastError': lastError,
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
      lastErrorAt: raw['lastErrorAt'] is int ? raw['lastErrorAt'] as int : 0,
      lastError: raw['lastError'] is String ? raw['lastError'] as String : '',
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
    _server.listen(
      _handle,
      onError: (Object error) => DiaryService.add('[同步码] 局域网监听出错：$error'),
    );
    unawaited(_beacon());
  }

  final HttpServer _server;
  final String _code;
  final List<String> addresses;
  final Future<SyncSnapshot> Function(SyncSnapshot remote) _onExchange;
  final String _deviceName;
  RawDatagramSocket? _beaconSocket;
  var _closed = false;
  var _activeRequests = 0;
  // 按来源 IP 限速且到期自动解锁：旧实现全局计数满 10 次永久 429，
  // 局域网里任何人发 10 个坏包就能把同步监听锁死到重启。
  final _failuresByIp = <String, ({int count, DateTime expiresAt})>{};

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
      if (_closed) {
        socket.close();
        return;
      }
      socket.broadcastEnabled = true;
      final packet = utf8.encode(
        jsonEncode({
          'app': 'candy-sync',
          // v2 = 局域网信封带时间戳防重放；旧对端据此可被明确
          // 识别为需升级，而不是试了才失败/静默降级。
          'v': 2,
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
    } catch (error) {
      // 广播不可用时仍可手动填 IP:端口，但要留日志可查。
      DiaryService.add('[同步码] 局域网信标广播失败（可手动填地址同步）：$error');
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _beaconSocket?.close();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    if (_activeRequests >= 4) {
      try {
        await _respond(request, HttpStatus.tooManyRequests, tr('尝试次数过多'));
      } catch (_) {}
      return;
    }
    _activeRequests++;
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
      final failure = _failuresByIp[remote];
      if (failure != null &&
          failure.count >= 10 &&
          DateTime.now().isBefore(failure.expiresAt)) {
        await _respond(request, HttpStatus.tooManyRequests, tr('尝试次数过多'));
        return;
      }
      final bytes = await _readLimited(
        request,
        _maxPayloadBytes,
      ).timeout(const Duration(seconds: 20));
      if (bytes == null) {
        await _respond(request, HttpStatus.requestEntityTooLarge, tr('同步数据过大'));
        return;
      }
      final body = utf8.decode(bytes);
      // 只接受加密信封（与中继同一套）：快照与令牌都不上明文，
      // MAC 即持有同步码的证明。旧版明文 auth 不再兼容——它把
      // 可重放的令牌与观看记录明文过局域网，嗅探一次即可冒充
      // 同码设备注入伪造快照/墓碑。
      // 局域网信封还必须带 MAC 覆盖的时间戳且 nonce 未用过：
      // 嗅探到的信封 60 秒外/重复发送一律拒绝，防重放旧快照。
      // 旧对端（无时间戳）明确回 426 提示升级，不静默降级兼容。
      final SyncSnapshot remoteSnapshot;
      try {
        remoteSnapshot = decryptRelaySnapshot(
          _code,
          body,
          replayGuard: _lanReplayGuard,
        );
      } on SyncEnvelopeException catch (error) {
        _noteFailure(remote);
        DiaryService.add('[同步码] 局域网同步请求被拒（$remote）：${error.message}');
        await _respond(
          request,
          error.kind == SyncEnvelopeError.legacy
              ? HttpStatus.upgradeRequired
              : HttpStatus.forbidden,
          error.message,
        );
        return;
      } catch (_) {
        _noteFailure(remote);
        await _respond(request, HttpStatus.forbidden, tr('同步码不正确'));
        return;
      }
      _failuresByIp.remove(remote);
      final merged = await _onExchange(remoteSnapshot);
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..write(
          encryptRelaySnapshot(
            _code,
            merged,
            timestampMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      await request.response.close();
    } catch (error) {
      DiaryService.add('[同步码] 局域网同步处理失败：$error');
      try {
        await _respond(request, HttpStatus.internalServerError, tr('处理失败，请重试'));
      } catch (_) {}
    } finally {
      _activeRequests--;
    }
  }

  void _noteFailure(String remote) {
    final now = DateTime.now();
    final previous = _failuresByIp[remote];
    // 60 秒窗口内累计，满 10 次后窗口内拒绝；窗口过期自动清零。
    final count = (previous == null || now.isAfter(previous.expiresAt))
        ? 1
        : previous.count + 1;
    _failuresByIp[remote] = (
      count: count,
      expiresAt: now.add(const Duration(seconds: 60)),
    );
    if (_failuresByIp.length > 64) {
      _failuresByIp.removeWhere((_, v) => now.isAfter(v.expiresAt));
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
    this.legacy = false,
  });
  final String name;
  final String host;
  final int port;

  /// 信标版本过旧（局域网信封无防重放时间戳）：明确提示升级，
  /// 不尝试交换、更不降级成旧协议。
  final bool legacy;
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
  } catch (error) {
    DiaryService.add('[同步码] 局域网设备发现失败：$error');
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
        legacy: decoded['v'] is! int || (decoded['v'] as int) < 2,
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
  // 手动填写的对端也只许局域网/回环：否则同步码快照会被 POST
  // 到任意公网地址（SSRF/记录外发），发现路径已有此校验。
  if ((!isPrivateIpv4(host) && host != '127.0.0.1') ||
      port <= 0 ||
      port > 65535) {
    throw StateError(tr('连接对方设备失败，请确认两台设备在同一 Wi-Fi'));
  }
  await warmSyncCodeKeys(code);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final request = await client
        .post(host, port, '/sync')
        .timeout(const Duration(seconds: 8));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    // 与中继同一加密信封 + 时间戳防重放：令牌与快照都不明文过网。
    request.write(
      encryptRelaySnapshot(
        code,
        local,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
      ),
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
    // 只接受带新鲜时间戳的加密信封响应：明文/旧版/重放响应
    // 无法证明对方持有同步码且是当前会话，冒充信标者可借此
    // 注入伪造快照（含未来墓碑删数据）。旧对端明确报错升级。
    return decryptRelaySnapshot(code, body, replayGuard: _lanReplayGuard);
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
      parsed.userInfo.isNotEmpty ||
      parsed.hasQuery ||
      parsed.hasFragment ||
      (parsed.scheme != 'https' &&
          !(parsed.scheme == 'http' &&
              (loopback || isPrivateIpv4(parsed.host)))) ||
      parsed.host.isEmpty) {
    throw FormatException(tr('中继地址需为 https:// 开头（局域网可用 http://）'));
  }
  // userinfo/query/fragment 直接拒绝：它们会被存进配置并随
  // 配对二维码外发，嵌入的凭据等于明文泄漏。
  return Uri(
    scheme: parsed.scheme,
    host: parsed.host,
    port: parsed.hasPort ? parsed.port : null,
    pathSegments: [
      ...parsed.pathSegments.where((s) => s.isNotEmpty),
      'room',
      syncRoomId(code),
    ],
  );
}

/// 密文信封：同步码派生密钥，HMAC-SHA256 流加密 + encrypt-then-MAC。
/// 中继（含自建服务器）只见密文与房间号，读不到观看记录；
/// 篡改会被 MAC 拦下。局域网交换复用同一信封并加时间戳防重放。
///
/// 版本由码长决定写入：新 13 位码写 v3（PBKDF2 派生），
/// 旧 10 位码写 v2（单次 SHA256 派生，与未升级设备互通）。
/// 读取 v2/v3 都认（旧密文不丢）；无 MAC 的旧明文快照一律拒绝。
List<int> _keyBytes(String label, String code, int version) => version == 3
    ? _labelKey(label, code)
    : sha256.convert(utf8.encode('candy-sync-$label:$code')).bytes;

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

List<int> _timestampBytes(int timestampMs) => [
  for (var shift = 56; shift >= 0; shift -= 8) timestampMs >> shift & 0xff,
];

/// 信封校验失败分类：旧对端/过期重放要给用户明确可行动的提示，
/// 不能与「同步码不正确」混为一谈，更不能静默降级。
enum SyncEnvelopeError { invalid, legacy, stale }

class SyncEnvelopeException extends StateError {
  SyncEnvelopeException(this.kind, super.message);
  final SyncEnvelopeError kind;
}

/// 局域网防重放：记住已用信封 nonce，60 秒窗口外或重复 nonce 拒绝。
/// 只在 MAC 验过后登记，伪造包烧不掉正常 nonce 也填不满缓存。
class SyncReplayGuard {
  final _seen = <String, int>{}; // nonce -> 时间戳 ms

  /// 登记 nonce；重复返回 false。顺带清理过期条目并限容。
  bool record(String nonce, int timestampMs, int nowMs) {
    _seen.removeWhere((_, ts) => nowMs - ts > 120000);
    if (_seen.containsKey(nonce)) return false;
    if (_seen.length >= 512) _seen.remove(_seen.keys.first);
    _seen[nonce] = timestampMs;
    return true;
  }
}

// 请求与响应共用一份：信封 nonce 随机 16 字节，两方向不会 legit 碰撞。
final _lanReplayGuard = SyncReplayGuard();

/// [timestampMs] 非空时写入 MAC 覆盖的时间戳（局域网防重放）；
/// 中继存储信封不带时间戳（要长期保存），靠 MAC + ETag 防篡改。
String encryptRelaySnapshot(
  String code,
  SyncSnapshot snapshot, {
  int? timestampMs,
}) {
  final version = code.length == _codeLength ? 3 : 2;
  final random = Random.secure();
  final nonce = List<int>.generate(16, (_) => random.nextInt(256));
  final plain = utf8.encode(snapshot.encode());
  final cipher = _xorKeystream(_keyBytes('enc', code, version), nonce, plain);
  final mac = Hmac(sha256, _keyBytes('mac', code, version)).convert([
    ...nonce,
    ...cipher,
    if (timestampMs != null) ..._timestampBytes(timestampMs),
  ]).bytes;
  return jsonEncode({
    'v': version,
    'nonce': base64Encode(nonce),
    'data': base64Encode(cipher),
    'mac': base64Encode(mac),
    if (timestampMs != null) 'ts': timestampMs,
  });
}

/// [replayGuard] 非空（局域网）时强制新鲜度：必须带时间戳、
/// 与本机时钟差 ≤60 秒、nonce 未用过；缺时间戳即旧对端，
/// 明确抛 [SyncEnvelopeError.legacy] 提示升级，不降级兼容。
SyncSnapshot decryptRelaySnapshot(
  String code,
  String body, {
  SyncReplayGuard? replayGuard,
  int? nowMs,
}) {
  SyncEnvelopeException invalid() =>
      SyncEnvelopeException(SyncEnvelopeError.invalid, tr('同步数据无效'));
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    throw invalid();
  }
  // 只认 v2/v3 密文信封。旧版明文快照不再兼容读：中继（含被攻陷的
  // 自建服务器）可借明文通道注入伪造快照与未来时间墓碑，
  // 跨设备删数据；无 MAC 的内容一律视为不可信。
  if (decoded is! Map || (decoded['v'] != 2 && decoded['v'] != 3)) {
    throw invalid();
  }
  final version = decoded['v'] as int;
  final nonceRaw = decoded['nonce'];
  final dataRaw = decoded['data'];
  final macRaw = decoded['mac'];
  final timestampRaw = decoded['ts'];
  if (nonceRaw is! String ||
      dataRaw is! String ||
      macRaw is! String ||
      (timestampRaw != null && timestampRaw is! int)) {
    throw invalid();
  }
  final List<int> nonce;
  final List<int> cipher;
  final List<int> mac;
  try {
    nonce = base64Decode(nonceRaw);
    cipher = base64Decode(dataRaw);
    mac = base64Decode(macRaw);
  } catch (_) {
    throw invalid();
  }
  if (nonce.length != 16 ||
      mac.length != 32 ||
      cipher.length > _maxPayloadBytes) {
    throw invalid();
  }
  // 时间戳进 MAC：剥掉/改掉 ts 都会让 MAC 验不过，
  // 旧信封无法靠补一个新 ts 冒充新鲜请求。
  final expected = Hmac(sha256, _keyBytes('mac', code, version)).convert([
    ...nonce,
    ...cipher,
    if (timestampRaw is int) ..._timestampBytes(timestampRaw),
  ]).bytes;
  var difference = mac.length ^ expected.length;
  for (var i = 0; i < mac.length && i < expected.length; i++) {
    difference |= mac[i] ^ expected[i];
  }
  if (difference != 0) throw invalid();
  if (replayGuard != null) {
    if (timestampRaw is! int) {
      throw SyncEnvelopeException(
        SyncEnvelopeError.legacy,
        tr('对方设备版本过旧，请将两台设备都升级到最新版后再同步'),
      );
    }
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if ((now - timestampRaw).abs() > 60000 ||
        !replayGuard.record(nonceRaw, timestampRaw, now)) {
      throw SyncEnvelopeException(
        SyncEnvelopeError.stale,
        tr('同步请求已过期，请确认两台设备时间准确后重试'),
      );
    }
  }
  final plain = _xorKeystream(_keyBytes('enc', code, version), nonce, cipher);
  try {
    return SyncSnapshot.decode(utf8.decode(plain));
  } catch (_) {
    throw invalid();
  }
}

/// 中继条件写冲突：另一台设备刚写过，需重新拉取合并再写。
class SyncRelayConflict implements Exception {
  const SyncRelayConflict();
}

class RelaySnapshot {
  const RelaySnapshot(this.snapshot, this.etag, {this.untrusted = false});
  final SyncSnapshot? snapshot;
  final String? etag;

  /// 房间里有内容但验不过 MAC（旧明文/被篡改）：内容不可信，
  /// 调用方应忽略它并以 ETag 条件写用本机快照覆盖。
  final bool untrusted;
}

Future<RelaySnapshot> fetchRelay({
  required String relayUrl,
  required String code,
}) async {
  await warmSyncCodeKeys(code);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .getUrl(_relayRoomUri(relayUrl, code))
        .timeout(const Duration(seconds: 10));
    // 不跟随重定向：防中继把带令牌的请求 302 到第三方。
    request.followRedirects = false;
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
    final etag = response.headers.value(HttpHeaders.etagHeader);
    try {
      return RelaySnapshot(
        decryptRelaySnapshot(code, utf8.decode(buffer.takeBytes())),
        etag,
      );
    } on StateError {
      return RelaySnapshot(null, etag, untrusted: true);
    }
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
  await warmSyncCodeKeys(code);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .putUrl(_relayRoomUri(relayUrl, code))
        .timeout(const Duration(seconds: 10));
    request.followRedirects = false;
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
  Future<void> _listenTail = Future.value();

  /// 串行化同步会话：自动触发与手动点击撞车时排队，不并发交换。
  Future<T> _exclusive<T>(Future<T> Function() task) {
    final run = _tail.then((_) => task());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  bool get listening => _server != null;
  List<String> get endpoints => _server?.endpoints ?? const [];

  Future<SyncSnapshot> _mergeAndApply(
    SyncSnapshot remote, {
    required String code,
  }) async {
    final epoch = store.profileEpoch;
    final local = await store.exportSyncSnapshot();
    // 交换途中切了用户/换了码：旧房间数据绝不能落进新用户。
    if (epoch != store.profileEpoch || store.syncCodeConfig.code != code) {
      throw StateError(tr('同步失败'));
    }
    final merged = mergeSyncSnapshots(local, remote);
    if (merged.localChanged) {
      await store.applySyncSnapshot(merged.merged, epoch: epoch);
    }
    return merged.merged;
  }

  /// 局域网常驻监听：配对后一直开着（电视尤其重要——没人会去电视上
  /// 点同步，手机连入即双向收敛）。换码/解绑/切用户时自动重启。
  // 启停串行化：构造/回前台/定时/切用户并发调用时不互相覆盖
  // _server 导致监听 socket 与信标泄漏、旧码端口残留。
  Future<void> startListening() {
    final run = _listenTail.then((_) => _startListening());
    _listenTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> stopListening() {
    final run = _listenTail.then((_) => _stopListening());
    _listenTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _startListening() async {
    final config = store.syncCodeConfig;
    if (!config.paired || store.locked) {
      await _stopListening();
      return;
    }
    if (_server != null && _listeningCode == config.code) return;
    await _stopListening();
    _listeningCode = config.code;
    final code = config.code;
    await warmSyncCodeKeys(code);
    _server = await SyncCodeServer.start(
      code: code,
      onExchange: (remote) => _exclusive(() async {
        try {
          return await _mergeAndApply(remote, code: code);
        } catch (error) {
          // 被连入交换失败（含本地落盘失败）也要落日志并在
          // 同步页可见，不能只给对方回一个 500 就没了。
          DiaryService.add('[同步码] 局域网被连入同步失败：$error');
          await _recordFailure(code, error);
          rethrow;
        }
      }),
    );
  }

  Future<void> _stopListening() async {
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
  }) => _exclusive(() async {
    // 先记下本轮的码：途中切用户/换码时，旧失败不能记到新配对头上。
    final code = store.syncCodeConfig.code;
    try {
      return await _syncNow(
        manualHost: manualHost,
        manualPort: manualPort,
        quiet: quiet,
      );
    } catch (error) {
      // 手动/自动失败统一落日志 + 持久化到同步页（上次失败），
      // 自动同步不再静默吞掉；原错误照常抛给调用方。
      DiaryService.add('[同步码] 同步失败：$error');
      await _recordFailure(code, error);
      rethrow;
    }
  });

  /// 把失败原因写进同步配置供同步页展示。换码/解绑后旧失败
  /// 不得写回新配对；记录本身失败只落日志、不掩盖原错误。
  Future<void> _recordFailure(String code, Object error) async {
    if (code.isEmpty || store.syncCodeConfig.code != code) return;
    final message = '$error';
    try {
      await store.setSyncCodeConfig(
        store.syncCodeConfig.copyWith(
          lastErrorAt: DateTime.now().millisecondsSinceEpoch,
          lastError: message.length > 200 ? message.substring(0, 200) : message,
        ),
      );
    } catch (recordError) {
      DiaryService.add('[同步码] 记录同步失败原因时落盘失败：$recordError');
    }
  }

  Future<SyncCodeResult> _syncNow({
    String? manualHost,
    int? manualPort,
    bool quiet = false,
  }) async {
    final config = store.syncCodeConfig;
    if (!config.paired) throw StateError(tr('请先生成或输入同步码'));
    final epoch = store.profileEpoch;
    bool stillCurrent() =>
        epoch == store.profileEpoch &&
        store.syncCodeConfig.code == config.code &&
        store.syncCodeConfig.relayUrl == config.relayUrl;
    var peers = 0;
    Object? peerError;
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
      if (peer.legacy) {
        // 旧对端明确提示升级，不试交换、不降级旧协议；
        // 中继（如已配置）仍可继续兜底同步。
        peerError ??= StateError(tr('对方设备版本过旧，请将两台设备都升级到最新版后再同步'));
        DiaryService.add('[同步码] 跳过旧版本设备 ${peer.address}，需升级后同步');
        continue;
      }
      // 单台对端失败（过期信标/冒充信标/旧版本）不能拖垮整轮：
      // 跳过它继续其余对端与中继，否则一个坏信标即可永久阻断同步。
      try {
        final local = await store.exportSyncSnapshot();
        final merged = await exchangeWithPeer(
          code: config.code,
          host: peer.host,
          port: peer.port,
          local: local,
        );
        if (!stillCurrent()) throw StateError(tr('同步失败'));
        final result = mergeSyncSnapshots(local, merged);
        if (result.localChanged) {
          localChanged = true;
          await store.applySyncSnapshot(result.merged, epoch: epoch);
        }
        peers++;
      } catch (error) {
        peerError ??= error;
        DiaryService.add('[同步码] 与设备 ${peer.address} 同步失败：$error');
        if (!stillCurrent()) rethrow;
      }
    }
    if (config.relayUrl.trim().isNotEmpty) {
      // ETag 条件写：并发设备刚写过就重拉重合并，最多三轮，不丢数据。
      for (var attempt = 0; ; attempt++) {
        final fetched = await fetchRelay(
          relayUrl: config.relayUrl,
          code: config.code,
        );
        final local = await store.exportSyncSnapshot();
        if (!stillCurrent()) throw StateError(tr('同步失败'));
        final result = mergeSyncSnapshots(
          local,
          fetched.snapshot ?? SyncSnapshot.empty(),
        );
        if (result.localChanged) {
          localChanged = true;
          await store.applySyncSnapshot(result.merged, epoch: epoch);
        }
        // 不可信内容（旧明文/篡改）必须被本机快照条件写覆盖，
        // 不能因为合并结果与本机一致就把毒数据留在房间里。
        if (!fetched.untrusted &&
            !result.remoteChanged &&
            fetched.snapshot != null) {
          break;
        }
        try {
          await pushRelaySnapshot(
            relayUrl: config.relayUrl,
            code: config.code,
            snapshot: result.merged,
            ifMatch: fetched.etag,
            ifNoneMatch: fetched.snapshot == null && !fetched.untrusted,
          );
          break;
        } on SyncRelayConflict {
          if (attempt >= 2) rethrow;
        }
      }
      relayUsed = true;
    }
    if (peers == 0 && !relayUsed && !quiet) {
      if (peerError != null) throw peerError!;
      throw StateError(tr('没找到同码设备：请在另一台设备打开同步页，或填写中继地址'));
    }
    // 途中切用户/换码时不能把旧配置写回（覆盖新用户的配对）。
    if (stillCurrent()) {
      // 整体成功清掉上次失败；但局域网一台都没通、只靠中继时，
      // 把对端失败原因留给同步页，避免「显示成功却没直连」无从查。
      final partialFailure = peerError != null && peers == 0;
      await store.setSyncCodeConfig(
        store.syncCodeConfig.copyWith(
          lastSyncAt: DateTime.now().millisecondsSinceEpoch,
          lastErrorAt: partialFailure
              ? DateTime.now().millisecondsSinceEpoch
              : 0,
          lastError: partialFailure ? '$peerError' : '',
        ),
      );
    }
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
  var _dirtyGeneration = 0;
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
    // applySyncSnapshot 不发 sync 通知，远端合并不会自触发；
    // 这里收到的都是本机真变更，同步进行中发生的也不能吞掉。
    _dirty = true;
    _dirtyGeneration++;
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
    final generation = _dirtyGeneration;
    try {
      try {
        await _service.startListening();
      } catch (error) {
        DiaryService.add('[同步码] 局域网监听启动失败：$error');
      }
      await _service.syncNow(quiet: true);
      _lastRunAt = DateTime.now();
      if (_dirtyGeneration == generation) {
        _dirty = false;
      } else {
        // 同步途中又有本机变更（快照导出之后发生的）：再补一轮，
        // 否则要等 5 分钟定时才推得出去。
        _schedule(debounceDelay);
      }
    } catch (_) {
      // 自动同步失败下个触发点/定时再试；原因已由服务层落日志
      // 并记到同步页（上次失败），这里不再重复记。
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
