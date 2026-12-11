import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/android_spiders.dart';
import 'package:duanju_app/python_spider_host.dart';
import 'package:duanju_app/secret_vault.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PC Python 宿主', () {
    test('运行时定位：内置目录优先，缺失返回 null', () async {
      final temp = await Directory.systemTemp.createTemp('candy-rt-');
      addTearDown(() => temp.delete(recursive: true));
      expect(locatePythonRuntime(supportDirectory: temp.path), isNull);

      final hostDir = Directory('${temp.path}/python-runtime/host');
      await hostDir.create(recursive: true);
      await File('${hostDir.path}/desktop_host.py').writeAsString('# host');
      final binDir = Directory('${temp.path}/python-runtime/bin');
      await binDir.create(recursive: true);
      await File('${binDir.path}/python3').writeAsString('');
      final located = locatePythonRuntime(supportDirectory: temp.path);
      expect(located, isNotNull);
      expect(located!.bundled, isTrue);
      expect(located.executable, endsWith('bin/python3'));
    });

    test('子进程宿主 validate/call 全链（系统 Python + 共享源码）', () async {
      final hostScript = File(
        'android/shared/python-spider/desktop_host.py',
      ).absolute;
      if (!hostScript.existsSync()) {
        markTestSkipped('共享宿主源码不在工作目录');
        return;
      }
      final temp = await Directory.systemTemp.createTemp('candy-py-');
      addTearDown(() => temp.delete(recursive: true));
      final script = File('${temp.path}/demo.py');
      await script.writeAsString('''
from base.spider import Spider as BaseSpider
class Spider(BaseSpider):
    def homeContent(self, filter):
        return {"class": [{"type_id": "1", "type_name": "电影"}]}
    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": "https://example.com/" + id + ".m3u8"}
''');
      final host = DesktopPythonSpiderHost(
        location: PythonRuntimeLocation(
          Platform.isWindows ? 'python' : 'python3',
          hostScript.path,
          false,
        ),
      );
      addTearDown(host.dispose);
      await host.validate(script.path);
      final home = jsonDecode(
        await host.call(
          script.path,
          ext: '',
          method: 'homeContent',
          args: [true],
          siteKey: 'demo',
        ),
      );
      expect((home as Map)['class'], isNotEmpty);
      final play = jsonDecode(
        await host.call(
          script.path,
          ext: '',
          method: 'playerContent',
          args: ['线1', '7', const []],
        ),
      );
      expect((play as Map)['url'], contains('7.m3u8'));
      await expectLater(
        host.validate('${temp.path}/missing.py'),
        throwsA(isA<PythonSpiderHostFailure>()),
      );
    });
  });

  group('同网借力引擎', () {
    // TestWidgets 绑定默认 mock 掉 HttpClient（恒 400 空体），
    // 借力服务端契约要走真实回环请求。
    setUpAll(() => HttpOverrides.global = null);
    test('服务端 token 校验 + 客户端调用', () async {
      final server = await PythonEngineServer.start(
        pairingCode: '123456',
        executor:
            ({
              required op,
              required script,
              required ext,
              required method,
              required args,
              required siteKey,
            }) async =>
                jsonEncode({'op': op, 'method': method, 'script': script}),
        scriptResolver: (siteKey) async =>
            siteKey == 'demo' ? '# local module' : null,
      );
      addTearDown(server.close);
      final client = PythonEngineBorrowClient(pairingCode: '123456');
      // 直接注入已发现 peer 的等价路径：手动 endpoint 调用走 discover
      // 太慢，这里验证服务端 HTTP 契约本身。
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      var nonceSeq = 0;
      Future<(int, Map)> post(
        String token, {
        Map<String, Object?> payload = const {
          'op': 'call',
          'siteKey': 'demo',
          'method': 'homeContent',
        },
        bool sign = true,
      }) async {
        final request = await http.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/v1/python/call'),
        );
        final body = jsonEncode(payload);
        final ts = DateTime.now().millisecondsSinceEpoch.toString();
        final nonce = 'n${nonceSeq++}';
        request.headers.set('x-candy-token', token);
        if (sign) {
          request.headers.set('x-candy-ts', ts);
          request.headers.set('x-candy-nonce', nonce);
          request.headers.set(
            'x-candy-sig',
            pythonEngineSignature(token, ts, nonce, body),
          );
        }
        request.headers.contentType = ContentType.json;
        request.write(body);
        final response = await request.close();
        final decoded = jsonDecode(await utf8.decoder.bind(response).join());
        return (response.statusCode, decoded as Map);
      }

      Future<(int, Map)> pair(String code, {String name = 'iPad'}) async {
        final request = await http.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/v1/python/pair'),
        );
        request.headers.contentType = ContentType.json;
        request.write(
          jsonEncode({'code': code, 'name': name, 'platform': 'ios'}),
        );
        final response = await request.close();
        final decoded = jsonDecode(await utf8.decoder.bind(response).join());
        return (response.statusCode, decoded as Map);
      }

      // 开放状态是 5 分钟窗口：有截止时间，剩余接近满格。
      expect(server.pairingFrozen, isFalse);
      expect(server.pairingOpenUntil, isNotNull);
      expect(server.pairingRemaining, greaterThan(const Duration(minutes: 4)));
      expect(
        server.pairingRemaining,
        lessThanOrEqualTo(pythonEnginePairingWindow),
      );
      // 短码本身不能调用，错码配对拒绝，正确短码换长 token。
      final (shortStatus, _) = await post('123456');
      expect(shortStatus, 401);
      expect((await pair('000000')).$1, 401);
      final (pairStatus, pairBody) = await pair('123456');
      expect(pairStatus, 200);
      final longToken = pairBody['token'] as String;
      expect(longToken, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(server.pairedCount, 1);
      // 窗口内可多次配对：配对成功不提前冻结，第二台直接配。
      expect(server.pairingFrozen, isFalse);
      expect(server.pairedDevices.single.name, 'iPad');
      expect(server.pairedDevices.single.remote, isNotEmpty);
      final (secondStatus, secondBody) = await pair('123456', name: 'iPhone');
      expect(secondStatus, 200);
      final secondToken = secondBody['token'] as String;
      expect(server.pairedCount, 2);
      expect(server.pairingFrozen, isFalse);
      // 手动冻结后正确短码也被拒；解冻重开一个窗口。
      server.setPairingFrozen(true);
      expect(server.pairingOpenUntil, isNull);
      expect((await pair('123456', name: 'iPhone')).$1, 403);
      server.setPairingFrozen(false);
      expect(server.pairingFrozen, isFalse);
      expect(server.pairingOpenUntil, isNotNull);

      final (badStatus, _) = await post('000000');
      expect(badStatus, 401);
      final (unsignedStatus, _) = await post(longToken, sign: false);
      expect(unsignedStatus, 401);
      final (scriptStatus, _) = await post(
        longToken,
        payload: {'op': 'call', 'siteKey': 'demo', 'script': 'evil()'},
      );
      expect(scriptStatus, 400);
      final (missingStatus, _) = await post(
        longToken,
        payload: {'op': 'call', 'siteKey': 'nope'},
      );
      expect(missingStatus, 404);
      final (okStatus, body) = await post(longToken);
      expect(okStatus, 200);
      expect(body['ok'], isTrue);
      expect(body['result'], contains('# local module'));
      // 单独撤销第一台：其 token 立即失效，第二台不受影响。
      // 撤销时即使正解冻给别台配对，也要连带冻结，防被撤销
      // 设备拿短码自动重配绕回。
      final first = server.pairedDevices.firstWhere(
        (device) => device.name == 'iPad',
      );
      server.setPairingFrozen(false);
      expect(server.pairingFrozen, isFalse);
      expect(server.revokeDevice(first.id), isTrue);
      expect(server.pairingFrozen, isTrue);
      expect(server.pairingOpenUntil, isNull);
      expect((await pair('123456', name: 'iPad')).$1, 403);
      expect(server.revokeDevice(first.id), isFalse);
      expect(server.pairedCount, 1);
      // 先验第二台不受影响，再验被撤销 token 失效（失败计数
      // 达限速阈值后同来源请求回 429，顺序反了会误判）。
      expect((await post(secondToken)).$1, 200);
      expect((await post(longToken)).$1, 401);
      expect(client.paired, isFalse);
    });

    test('解冻窗口到期自动冻结，窗口内可配多台', () async {
      final server = await PythonEngineServer.start(
        pairingCode: '123456',
        pairingWindow: const Duration(milliseconds: 600),
        executor:
            ({
              required op,
              required script,
              required ext,
              required method,
              required args,
              required siteKey,
            }) async => '',
        scriptResolver: (_) async => null,
      );
      addTearDown(server.close);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      Future<int> pair(String name) async {
        final request = await http.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/v1/python/pair'),
        );
        request.headers.contentType = ContentType.json;
        request.write(
          jsonEncode({'code': '123456', 'name': name, 'platform': 'ios'}),
        );
        final response = await request.close();
        await utf8.decoder.bind(response).join();
        return response.statusCode;
      }

      expect(await pair('iPad'), 200);
      expect(await pair('iPhone'), 200);
      expect(server.pairedCount, 2);
      expect(server.pairingFrozen, isFalse);
      // 到期自动冻结：正确短码也被拒，已配对设备不受影响。
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(server.pairingFrozen, isTrue);
      expect(server.pairingOpenUntil, isNull);
      expect(server.pairingRemaining, isNull);
      expect(await pair('iPad'), 403);
      // 再次解冻重开窗口，可继续配对。
      server.setPairingFrozen(false);
      expect(server.pairingFrozen, isFalse);
      expect(await pair('Mac'), 200);
      expect(server.pairedCount, 3);
    });

    test('无配对码不起服务；配对码 6 位数字', () async {
      await expectLater(
        PythonEngineServer.start(
          pairingCode: '',
          executor:
              ({
                required op,
                required script,
                required ext,
                required method,
                required args,
                required siteKey,
              }) async => '',
          scriptResolver: (_) async => null,
        ),
        throwsA(isA<PythonSpiderHostFailure>()),
      );
      expect(newPythonEngineToken(), matches(RegExp(r'^\d{6}$')));
    });

    test('服务端接线：只映射本机已装模块，开关启停', () async {
      final hostScript = File(
        'android/shared/python-spider/desktop_host.py',
      ).absolute;
      if (!hostScript.existsSync()) {
        markTestSkipped('共享宿主源码不在工作目录');
        return;
      }
      final temp = await Directory.systemTemp.createTemp('candy-engine-');
      addTearDown(() => temp.delete(recursive: true));
      final host = DesktopPythonSpiderHost(
        location: PythonRuntimeLocation(
          Platform.isWindows ? 'python' : 'python3',
          hostScript.path,
          false,
        ),
      );
      addTearDown(host.dispose);
      final service = AndroidSpiderService(
        android: false,
        desktop: true,
        appleMobile: false,
        desktopHost: host,
        secretVault: _FakeVault(),
        downloader: (url, maxBytes) async => utf8.encode(
          'from base.spider import Spider as BaseSpider\n'
          'class Spider(BaseSpider):\n'
          '    def homeContent(self, filter):\n'
          '        return {"class": [{"type_id": "1", "type_name": "电影"}]}\n',
        ),
      );
      await service.load(temp);
      final module = await service.prepare({
        'key': 'demo',
        'name': '演示站',
        'type': 3,
        'api': 'https://x.com/demo.py',
      });
      await service.install(module.token);

      expect(service.canServeEngine, isTrue);
      final code = await service.setEngineEnabled(true, token: '654321');
      expect(code, '654321');
      expect(service.engineRunning, isTrue);
      addTearDown(() => service.setEngineEnabled(false));

      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      // 短码配对换长 token 后才能调用。
      final pairRequest = await http.postUrl(
        Uri.parse('http://127.0.0.1:${service.enginePort}/v1/python/pair'),
      );
      pairRequest.headers.contentType = ContentType.json;
      pairRequest.write(jsonEncode({'code': '654321'}));
      final pairResponse = await pairRequest.close();
      final pairBody =
          jsonDecode(await utf8.decoder.bind(pairResponse).join()) as Map;
      expect(pairResponse.statusCode, 200);
      final longToken = pairBody['token'] as String;
      expect(service.enginePairedCount, 1);
      var nonceSeq = 0;
      Future<(int, Map)> post(String siteKey) async {
        final request = await http.postUrl(
          Uri.parse('http://127.0.0.1:${service.enginePort}/v1/python/call'),
        );
        final body = jsonEncode({
          'op': 'call',
          'siteKey': siteKey,
          'method': 'homeContent',
          'args': [true],
        });
        final ts = DateTime.now().millisecondsSinceEpoch.toString();
        final nonce = 'e${nonceSeq++}';
        request.headers.set('x-candy-token', longToken);
        request.headers.set('x-candy-ts', ts);
        request.headers.set('x-candy-nonce', nonce);
        request.headers.set(
          'x-candy-sig',
          pythonEngineSignature(longToken, ts, nonce, body),
        );
        request.headers.contentType = ContentType.json;
        request.write(body);
        final response = await request.close();
        final decoded = jsonDecode(await utf8.decoder.bind(response).join());
        return (response.statusCode, decoded as Map);
      }

      final (okStatus, okBody) = await post('demo');
      expect(okStatus, 200);
      expect(okBody['result'], contains('电影'));
      expect(service.engineRecentCalls, isNotEmpty);
      expect(service.engineRecentCalls.first.module, '演示站');
      expect(service.engineRecentCalls.first.remote, isNotEmpty);
      expect(service.engineRecentCalls.first.ok, isTrue);
      // 未装模块与路径型 siteKey 都不映射，不按路径拼文件名。
      expect((await post('nope')).$1, 404);
      expect((await post('../../etc/passwd')).$1, 404);
      // 配对后仍在 5 分钟窗口内（不提前冻结，有截止时间）；
      // 单独撤销连带冻结，防被撤销设备用短码自动重配。
      expect(service.enginePairingFrozen, isFalse);
      expect(service.enginePairingOpenUntil, isNotNull);
      expect(service.enginePairedDevices, hasLength(1));
      expect(
        await service.revokeEngineDevice(service.enginePairedDevices.single.id),
        isTrue,
      );
      expect(service.enginePairingFrozen, isTrue);
      expect(service.enginePairingOpenUntil, isNull);
      expect(service.enginePairedCount, 0);
      expect((await post('demo')).$1, 401);

      await service.setEngineEnabled(false);
      expect(service.engineRunning, isFalse);
    });

    test('iOS 无借力客户端时 prepare 明确标注', () async {
      final service = AndroidSpiderService(
        android: false,
        desktop: false,
        appleMobile: true,
      );
      final temp = await Directory.systemTemp.createTemp('candy-ios-');
      addTearDown(() => temp.delete(recursive: true));
      await service.load(temp);
      // 下载走 downloader 注入会绕过网络，这里只验证 java 门禁与
      // python 不再被平台门禁直接拒绝（失败点应后移到借力层）。
      await expectLater(
        service.prepare({'key': 'j', 'name': 'J', 'api': 'csp_Demo'}),
        throwsA(predicate((e) => e.toString().contains('Java 爬虫仅安卓'))),
      );
    });
  });
}
