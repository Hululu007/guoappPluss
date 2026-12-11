import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/sync_code.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(String id) =>
    Drama(id: 'hongguo:$id', source: 'hongguo', sourceId: id, title: '剧$id');

WatchEntry watch(String id, int ms) => WatchEntry(
  drama: drama(id),
  episode: 3,
  position: 120,
  duration: 600,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(ms),
);

void main() {
  const now = 1700000000000;

  test('同步码生成与归一化（TV 易输、纠混淆字符）', () {
    final code = generateSyncCode();
    expect(code.length, 13); // 新码 65 bit 熵
    expect(isLegacySyncCode(code), isFalse);
    expect(normalizeSyncCode(code), code);
    expect(normalizeSyncCode(formatSyncCode(code)), code);
    expect(formatSyncCode('ABCDEFGHJKMNP'), 'ABCDE-FGHJ-KMNP');
    expect(normalizeSyncCode(code.toLowerCase()), code);
    // 旧 10 位码继续可输入（已配对设备迁移不丢配对）。
    expect(normalizeSyncCode('ABCDE-FGHJK'), 'ABCDEFGHJK');
    expect(isLegacySyncCode('ABCDEFGHJK'), isTrue);
    expect(formatSyncCode('ABCDEFGHJK'), 'ABCDE-FGHJK');
    expect(normalizeSyncCode('OIL00-00000'), '0110000000');
    expect(normalizeSyncCode('short'), isNull);
    expect(normalizeSyncCode('ABCDE-FGHJU'), isNull); // U 不在字母表
    expect(syncRoomId(code), isNot(contains(code)));
    expect(syncRoomId(code), isNot(syncAuthToken(code)));
  });

  test('派生方案已知向量：新码 PBKDF2、旧码保持旧派生互通', () {
    // 新 13 位码：PBKDF2-HMAC-SHA256 十万轮 + 分域 HMAC。
    expect(
      syncRoomId('ABCDEFGHJKMNP'),
      '69c4b1910dfb3b8f8de174b468697365d8762ab0d5008ba933e3b8579b3bb53b',
    );
    expect(
      syncAuthToken('ABCDEFGHJKMNP'),
      'addcdccf35c2be0c980fef6b94e16b6a35e8f81e43419df748d3f0a870a838a6',
    );
    // 旧 10 位码：单次 SHA256 派生不变，旧中继房间/未升级设备继续互通。
    expect(
      syncRoomId('ABCDEFGHJK'),
      '88f651bc565298bad169e59ed29a0bb820902f964acfb78aa7bd3620401efd5f',
    );
    expect(
      syncAuthToken('ABCDEFGHJK'),
      '909ccb1742108ec82adf7c07b3dce819b4c3c40ca84a3ce865ee0a0a34efeca3',
    );
  });

  test('旧 v2 密文信封可读（迁移不丢数据），新码写 v3、旧码写 v2', () {
    // 旧版算法生成的固定信封（空快照），新版必须仍能解。
    const legacyEnvelope =
        '{"v":2,"nonce":"AAECAwQFBgcICQoLDA0ODw==",'
        '"data":"sUTCJtgTcaKVPJpQjG7tEb3ypX1kJ1LT3PIJHXWHIvVM0ac7H+FpKqEMcq/Jt4gezc9rKqfYA+mwTNyaY++fLKuIewDc3YYdZGgDURR7gMKZEp/0pYytvahS4ONw9wpZ6LPZ3KXnGJzq1RhW+4YiXHCw5VSl2gqjn7Q2DS6jF0Q6G4YjZScdkruvijJ9VdSc4hwF4OMSQJSzNKX7KLhmhxDfDhgA8w9QQeTwYmM855Amh5LkPktL4r8OEvJ6/ymf3/dZC6ipd/g08CdzcDE1qr6HcR+7g1mJbLbha5hDQefsusg/OotenNATy0Qc8l/tW2NHitt2DuXSiFSC/f7KwUihNNotw2FvmLWpJwaR0cP5PsQNhlw9s/Qamjj2Kl8rDUJ5U/TefUXi",'
        '"mac":"pnEDJBzVxrr2dzwgLalBcVzdtN0g0RDMKEsHjsqQ6uc="}';
    final decoded = decryptRelaySnapshot('ABCDEFGHJK', legacyEnvelope);
    expect(decoded.history, isEmpty);
    expect(
      encryptRelaySnapshot('ABCDEFGHJK', SyncSnapshot.empty()),
      contains('"v":2'),
    );
    expect(
      encryptRelaySnapshot('ABCDEFGHJKMNP', SyncSnapshot.empty()),
      contains('"v":3'),
    );
  });

  test('局域网信封防重放：新鲜可用、重复/过期/无时间戳拒绝', () {
    final code = generateSyncCode();
    final guard = SyncReplayGuard();
    final fresh = encryptRelaySnapshot(
      code,
      SyncSnapshot.empty(),
      timestampMs: now,
    );
    decryptRelaySnapshot(code, fresh, replayGuard: guard, nowMs: now);
    // 同一信封重放：nonce 已用过。
    expect(
      () => decryptRelaySnapshot(code, fresh, replayGuard: guard, nowMs: now),
      throwsA(
        isA<SyncEnvelopeException>().having(
          (e) => e.kind,
          'kind',
          SyncEnvelopeError.stale,
        ),
      ),
    );
    // 60 秒外的时间戳拒绝（两个方向）。
    final stale = encryptRelaySnapshot(
      code,
      SyncSnapshot.empty(),
      timestampMs: now - 61000,
    );
    expect(
      () => decryptRelaySnapshot(code, stale, replayGuard: guard, nowMs: now),
      throwsA(isA<SyncEnvelopeException>()),
    );
    // 无时间戳（旧对端/中继信封）进局域网：明确 legacy，不降级。
    final noTimestamp = encryptRelaySnapshot(code, SyncSnapshot.empty());
    expect(
      () => decryptRelaySnapshot(
        code,
        noTimestamp,
        replayGuard: guard,
        nowMs: now,
      ),
      throwsA(
        isA<SyncEnvelopeException>().having(
          (e) => e.kind,
          'kind',
          SyncEnvelopeError.legacy,
        ),
      ),
    );
    // 中继读取不带守卫：无时间戳信封照常可读。
    decryptRelaySnapshot(code, noTimestamp);
    // 篡改时间戳：MAC 覆盖 ts，验不过。
    final tampered = fresh.replaceFirst('"ts":$now', '"ts":${now + 1000}');
    expect(tampered, isNot(fresh));
    expect(
      () => decryptRelaySnapshot(
        code,
        tampered,
        replayGuard: guard,
        nowMs: now,
      ),
      throwsA(
        isA<SyncEnvelopeException>().having(
          (e) => e.kind,
          'kind',
          SyncEnvelopeError.invalid,
        ),
      ),
    );
  });

  test('同步配置上次失败可持久化往返', () {
    const config = SyncCodeConfig(
      code: 'ABCDEFGHJKMNP',
      lastErrorAt: now,
      lastError: '中继读取失败（500）',
    );
    final restored = SyncCodeConfig.fromJson(config.toJson());
    expect(restored.code, config.code);
    expect(restored.lastErrorAt, now);
    expect(restored.lastError, '中继读取失败（500）');
    // 旧配置无失败字段：默认空，不丢配对。
    final legacy = SyncCodeConfig.fromJson({'code': 'ABCDEFGHJK'});
    expect(legacy.code, 'ABCDEFGHJK');
    expect(legacy.lastError, '');
  });

  test('局域网双向交换：并集、新者为准、墓碑删两边', () async {
    final code = generateSyncCode();
    // 设备 B（监听端）：有剧1旧进度、剧2；删过剧3（墓碑）。
    var bSnapshot = SyncSnapshot(
      history: [watch('1', now - 5000), watch('2', now - 1000)],
      favorites: [drama('2')],
      followStates: const {},
      meta: SyncMeta(
        favoriteUpdatedAt: {'hongguo:2': now - 1000},
        historyDeletedAt: {'hongguo:3': now - 500},
      ),
    );
    final server = await SyncCodeServer.start(
      code: code,
      bindAddress: InternetAddress.loopbackIPv4,
      onExchange: (remote) async {
        final merged = mergeSyncSnapshots(bSnapshot, remote);
        bSnapshot = merged.merged;
        return merged.merged;
      },
    );
    addTearDown(server.close);

    // 设备 A：剧1新进度、剧3（已被 B 删除）、收藏剧4。
    final aSnapshot = SyncSnapshot(
      history: [watch('1', now), watch('3', now - 9000)],
      favorites: [drama('4')],
      followStates: const {},
      meta: SyncMeta(favoriteUpdatedAt: {'hongguo:4': now}),
    );
    final merged = await exchangeWithPeer(
      code: code,
      host: '127.0.0.1',
      port: server.port,
      local: aSnapshot,
    );

    final historyIds = merged.history.map((e) => e.drama.id).toSet();
    expect(historyIds, {'hongguo:1', 'hongguo:2'}); // 剧3 墓碑生效
    final ep1 = merged.history.firstWhere((e) => e.drama.id == 'hongguo:1');
    expect(ep1.updatedAt.millisecondsSinceEpoch, now); // 新者为准
    expect(merged.favorites.map((d) => d.id).toSet(), {
      'hongguo:2',
      'hongguo:4',
    });
    // 监听端同样收敛。
    expect(bSnapshot.history.map((e) => e.drama.id).toSet(), historyIds);
    expect(bSnapshot.favorites.map((d) => d.id).toSet(), {
      'hongguo:2',
      'hongguo:4',
    });
  });

  test('错误同步码被拒', () async {
    final server = await SyncCodeServer.start(
      code: generateSyncCode(),
      bindAddress: InternetAddress.loopbackIPv4,
      onExchange: (remote) async => remote,
    );
    addTearDown(server.close);
    expect(
      () => exchangeWithPeer(
        code: generateSyncCode(),
        host: '127.0.0.1',
        port: server.port,
        local: SyncSnapshot.empty(),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('局域网明文旧协议被拒（不降级）', () async {
    final code = generateSyncCode();
    final server = await SyncCodeServer.start(
      code: code,
      bindAddress: InternetAddress.loopbackIPv4,
      onExchange: (remote) async => remote,
    );
    addTearDown(server.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.post('127.0.0.1', server.port, '/sync');
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'auth': syncAuthToken(code),
        'snapshot': jsonDecode(SyncSnapshot.empty().encode()),
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    expect(response.statusCode, HttpStatus.forbidden);
  });

  test('局域网旧对端无时间戳信封被拒并提示升级（426，不降级）', () async {
    const code = 'ABCDEFGHJK'; // 旧码旧对端：v2 信封无 ts
    final server = await SyncCodeServer.start(
      code: code,
      bindAddress: InternetAddress.loopbackIPv4,
      onExchange: (remote) async => remote,
    );
    addTearDown(server.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    Future<int> post(String body) async {
      final request = await client.post('127.0.0.1', server.port, '/sync');
      request.headers.contentType = ContentType.json;
      request.write(body);
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    }

    expect(
      await post(encryptRelaySnapshot(code, SyncSnapshot.empty())),
      HttpStatus.upgradeRequired,
    );
    // 新鲜信封可通，同一信封重放被拒。
    final fresh = encryptRelaySnapshot(
      code,
      SyncSnapshot.empty(),
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    expect(await post(fresh), HttpStatus.ok);
    expect(await post(fresh), HttpStatus.forbidden);
  });

  test('中继往返：404 为空、PUT 后 GET 一致、鉴权头正确', () async {
    final code = generateSyncCode();
    String? stored;
    String? seenAuth;
    final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => relay.close(force: true));
    relay.listen((request) async {
      seenAuth = request.headers.value(HttpHeaders.authorizationHeader);
      expect(request.uri.path, '/room/${syncRoomId(code)}');
      if (request.method == 'GET') {
        if (stored == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.write(stored);
        }
      } else if (request.method == 'PUT') {
        stored = await utf8.decoder.bind(request).join();
      }
      await request.response.close();
    });
    final relayUrl = 'http://127.0.0.1:${relay.port}';

    expect(await fetchRelaySnapshot(relayUrl: relayUrl, code: code), isNull);
    final snapshot = SyncSnapshot(
      history: [watch('1', now)],
      favorites: [drama('2')],
      followStates: const {},
      meta: SyncMeta(favoriteUpdatedAt: {'hongguo:2': now}),
    );
    await pushRelaySnapshot(relayUrl: relayUrl, code: code, snapshot: snapshot);
    final fetched = await fetchRelaySnapshot(relayUrl: relayUrl, code: code);
    expect(fetched?.history.single.drama.id, 'hongguo:1');
    expect(fetched?.favorites.single.id, 'hongguo:2');
    expect(seenAuth, 'Bearer ${syncAuthToken(code)}');
    // 上传的是密文信封，中继看不到剧名。
    expect(stored, isNot(contains('剧1')));
    expect(stored, contains('"v":3')); // 新码中继信封 v3
  });

  test('配对载荷：电视二维码带齐同步码与中继，裸码也能解析', () {
    final payload = syncPairingPayload(
      code: 'ABCDEFGHJK',
      relayUrl: 'https://relay.example.com',
    );
    final parsed = parseSyncPairing(payload);
    expect(parsed?.code, 'ABCDEFGHJK');
    expect(parsed?.relayUrl, 'https://relay.example.com');
    expect(parseSyncPairing('abcde-fghjk')?.code, 'ABCDEFGHJK');
    expect(parseSyncPairing('https://example.com'), isNull);
  });

  test('中继密文信封：往返一致、篡改与旧明文都被拦', () {
    final code = generateSyncCode();
    final snapshot = SyncSnapshot(
      history: [watch('1', now)],
      favorites: const [],
      followStates: const {},
      meta: const SyncMeta(),
    );
    final sealed = encryptRelaySnapshot(code, snapshot);
    expect(sealed, isNot(contains('剧1')));
    expect(
      decryptRelaySnapshot(code, sealed).history.single.drama.id,
      'hongguo:1',
    );
    final tampered = sealed.replaceFirst(
      RegExp(r'"data":"[A-Za-z0-9+/]'),
      '"data":"A',
    );
    // 首字符恰为 A 时改第二个字符，确保真篡改。
    final body = tampered == sealed
        ? sealed.replaceFirst('"mac":"', '"mac":"A')
        : tampered;
    expect(() => decryptRelaySnapshot(code, body), throwsStateError);
    // 无 MAC 的旧明文一律拒绝：中继可借明文通道注入伪造墓碑。
    expect(
      () => decryptRelaySnapshot(code, snapshot.encode()),
      throwsStateError,
    );
  });

  test('中继条件写：ETag 对上才写，冲突抛 SyncRelayConflict', () async {
    final code = generateSyncCode();
    String? stored;
    final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => relay.close(force: true));
    relay.listen((request) async {
      if (request.method == 'GET') {
        if (stored == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
          request.response.write(stored);
        }
      } else if (request.method == 'PUT') {
        final ifMatch = request.headers.value(HttpHeaders.ifMatchHeader);
        final ifNone = request.headers.value(HttpHeaders.ifNoneMatchHeader);
        await request.drain<void>();
        if ((ifNone == '*' && stored != null) ||
            (ifMatch != null && ifMatch != '"v1"')) {
          request.response.statusCode = HttpStatus.preconditionFailed;
        } else {
          stored = 'x';
          request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        }
      }
      await request.response.close();
    });
    final relayUrl = 'http://127.0.0.1:${relay.port}';
    final empty = SyncSnapshot.empty();
    await pushRelaySnapshot(
      relayUrl: relayUrl,
      code: code,
      snapshot: empty,
      ifNoneMatch: true,
    );
    expect(
      () => pushRelaySnapshot(
        relayUrl: relayUrl,
        code: code,
        snapshot: empty,
        ifNoneMatch: true,
      ),
      throwsA(isA<SyncRelayConflict>()),
    );
    await pushRelaySnapshot(
      relayUrl: relayUrl,
      code: code,
      snapshot: empty,
      ifMatch: '"v1"',
    );
  });

  test('中继地址校验：公网 http 拒绝', () {
    expect(
      () => fetchRelaySnapshot(
        relayUrl: 'http://relay.example.com',
        code: generateSyncCode(),
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
