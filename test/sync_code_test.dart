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
    expect(code.length, 10);
    expect(normalizeSyncCode(code), code);
    expect(normalizeSyncCode(formatSyncCode(code)), code);
    expect(normalizeSyncCode(code.toLowerCase()), code);
    expect(normalizeSyncCode('ABCDE-FGHJK'), 'ABCDEFGHJK');
    expect(normalizeSyncCode('OIL00-00000'), '0110000000');
    expect(normalizeSyncCode('short'), isNull);
    expect(normalizeSyncCode('ABCDE-FGHJU'), isNull); // U 不在字母表
    expect(syncRoomId(code), isNot(contains(code)));
    expect(syncRoomId(code), isNot(syncAuthToken(code)));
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
    expect(stored, contains('"v":2'));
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

  test('中继密文信封：往返一致、篡改被拦、旧明文可读', () {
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
    expect(
      decryptRelaySnapshot(code, snapshot.encode()).history.single.drama.id,
      'hongguo:1',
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
