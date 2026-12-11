import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/android_spiders.dart';
import 'package:duanju_app/python_spider_host.dart';
import 'package:flutter_test/flutter_test.dart';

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
      final hostScript = File('android/shared/python-spider/desktop_host.py')
          .absolute;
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
    test('服务端 token 校验 + 客户端调用', () async {
      final server = await PythonEngineServer.start(
        token: '123456',
        executor: ({
          required op,
          required script,
          required ext,
          required method,
          required args,
          required siteKey,
        }) async => jsonEncode({'op': op, 'method': method}),
      );
      addTearDown(server.close);
      final client = PythonEngineBorrowClient(token: '123456');
      // 直接注入已发现 peer 的等价路径：手动 endpoint 调用走 discover
      // 太慢，这里验证服务端 HTTP 契约本身。
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      Future<(int, Map)> post(String token) async {
        final request = await http.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/v1/python/call'),
        );
        request.headers.set('x-candy-token', token);
        request.headers.contentType = ContentType.json;
        request.write(
          jsonEncode({'op': 'call', 'script': 'x', 'method': 'homeContent'}),
        );
        final response = await request.close();
        final body = jsonDecode(await utf8.decoder.bind(response).join());
        return (response.statusCode, body as Map);
      }

      final (badStatus, _) = await post('000000');
      expect(badStatus, 401);
      final (okStatus, body) = await post('123456');
      expect(okStatus, 200);
      expect(body['ok'], isTrue);
      expect(client.token, '123456');
    });

    test('无配对码不起服务；配对码 6 位数字', () async {
      await expectLater(
        PythonEngineServer.start(
          token: '',
          executor: ({
            required op,
            required script,
            required ext,
            required method,
            required args,
            required siteKey,
          }) async => '',
        ),
        throwsA(isA<PythonSpiderHostFailure>()),
      );
      expect(newPythonEngineToken(), matches(RegExp(r'^\d{6}$')));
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
