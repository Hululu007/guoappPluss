import 'dart:convert';
import 'dart:ffi';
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
      expect(
        locatePythonRuntime(candidates: ['${temp.path}/python-runtime']),
        isNull,
      );

      final hostDir = Directory('${temp.path}/python-runtime/host');
      await hostDir.create(recursive: true);
      await File('${hostDir.path}/desktop_host.py').writeAsString('# host');
      final binDir = Directory('${temp.path}/python-runtime/bin');
      await binDir.create(recursive: true);
      await File('${binDir.path}/python3').writeAsString('');
      final located = locatePythonRuntime(
        candidates: ['${temp.path}/python-runtime'],
      );
      expect(located, isNotNull);
      expect(located!.bundled, isTrue);
      expect(located.executable, endsWith('bin/python3'));
    });

    test('macOS 双架构按进程架构选运行时目录，无后缀兜底在后', () {
      final arm = pythonRuntimeCandidates(
        exeDir: '/app/MacOS',
        abi: Abi.macosArm64,
      ).where((c) => c.startsWith('/app/')).toList();
      expect(arm, [
        '/app/MacOS/python-runtime-arm64',
        '/app/MacOS/../Resources/python-runtime-arm64',
        '/app/MacOS/python-runtime',
        '/app/MacOS/../Resources/python-runtime',
      ]);
      final x64 = pythonRuntimeCandidates(
        exeDir: '/app/MacOS',
        abi: Abi.macosX64,
      );
      expect(x64, contains('/app/MacOS/../Resources/python-runtime-x64'));
      expect(
        x64,
        isNot(contains('/app/MacOS/../Resources/python-runtime-arm64')),
      );
      // 非 macOS 不带架构目录。
      final win = pythonRuntimeCandidates(
        exeDir: r'C:\app',
        abi: Abi.windowsX64,
      ).where((c) => c.startsWith(r'C:\app')).toList();
      expect(win, [
        r'C:\app/python-runtime',
        r'C:\app/../Resources/python-runtime',
      ]);
      expect(pythonRuntimeArchSuffix(Abi.linuxX64), isNull);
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

  group('iOS 无 Python 运行时', () {
    test('python 站点 prepare 明确标注不支持，java 已不支持', () async {
      final service = AndroidSpiderService(android: false, desktop: false);
      final temp = await Directory.systemTemp.createTemp('candy-ios-');
      addTearDown(() => temp.delete(recursive: true));
      await service.load(temp);
      await expectLater(
        service.prepare({
          'key': 'demo',
          'name': '演示站',
          'type': 3,
          'api': 'https://x.com/demo.py',
        }),
        throwsA(predicate((e) => e.toString().contains('本机不支持 Python'))),
      );
      await expectLater(
        service.prepare({'key': 'j', 'name': 'J', 'api': 'csp_Demo'}),
        throwsA(predicate((e) => e.toString().contains('Java 爬虫（csp_）已不支持'))),
      );
    });
  });
}
