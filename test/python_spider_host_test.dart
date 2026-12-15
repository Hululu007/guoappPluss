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

  group('爬虫执行隔离', () {
    test('熔断状态机：连续超时打开、冷却单探针、成功恢复', () {
      var now = DateTime(2026, 12, 15);
      final breaker = SpiderCircuitBreaker(
        threshold: 3,
        cooldown: const Duration(seconds: 60),
        clock: () => now,
      );
      breaker.recordTimeout('a');
      breaker.recordTimeout('a');
      expect(breaker.tryAcquire('a'), isTrue);
      breaker.recordSuccess('a');
      breaker.recordTimeout('a');
      breaker.recordTimeout('a');
      expect(breaker.tryAcquire('a'), isTrue, reason: '成功应清零计数');
      breaker.recordTimeout('a');
      expect(breaker.tryAcquire('a'), isFalse, reason: '第三次超时打开熔断');
      expect(breaker.cooldownRemaining('a'), const Duration(seconds: 60));
      now = now.add(const Duration(seconds: 61));
      expect(breaker.tryAcquire('a'), isTrue, reason: '冷却后放探针');
      expect(breaker.tryAcquire('a'), isFalse, reason: '只放一个探针');
      breaker.recordFailure('a');
      expect(breaker.tryAcquire('a'), isFalse, reason: '探针失败重新打开');
      now = now.add(const Duration(seconds: 61));
      expect(breaker.tryAcquire('a'), isTrue);
      breaker.release('a');
      expect(breaker.tryAcquire('a'), isTrue, reason: '释放探针名额可再放');
      breaker.recordSuccess('a');
      expect(breaker.tryAcquire('a'), isTrue);
      expect(breaker.tryAcquire('b'), isTrue);
    });

    test('有界队列门与亲和槽位', () {
      final gate = SpiderQueueGate(2);
      expect(gate.tryEnter(), isTrue);
      expect(gate.tryEnter(), isTrue);
      expect(gate.tryEnter(), isFalse, reason: '队列满快速失败');
      gate.leave();
      expect(gate.tryEnter(), isTrue);
      for (var i = 0; i < 50; i++) {
        final slot = spiderAffinitySlot('site-$i|/x.py', 3);
        expect(slot, inInclusiveRange(0, 2));
        expect(spiderAffinitySlot('site-$i|/x.py', 3), slot);
      }
    });

    test('慢站超时只杀所在进程，快站不受连坐；熔断后快速失败', () async {
      final hostScript = File(
        'android/shared/python-spider/desktop_host.py',
      ).absolute;
      if (!hostScript.existsSync()) {
        markTestSkipped('共享宿主源码不在工作目录');
        return;
      }
      final temp = await Directory.systemTemp.createTemp('candy-iso-');
      addTearDown(() => temp.delete(recursive: true));
      final slow = File('${temp.path}/slow.py');
      await slow.writeAsString(
        'import time\n'
        'from base.spider import Spider as BaseSpider\n'
        'class Spider(BaseSpider):\n'
        '    def homeContent(self, filter):\n'
        '        time.sleep(30)\n'
        '        return {"class": []}\n',
      );
      final fast = File('${temp.path}/fast.py');
      await fast.writeAsString(
        'from base.spider import Spider as BaseSpider\n'
        'class Spider(BaseSpider):\n'
        '    def homeContent(self, filter):\n'
        '        return {"class": [{"type_id": "1", "type_name": "电影"}]}\n',
      );
      var slowKey = 'slow';
      var fastKey = 'fast';
      for (var i = 0; i < 100; i++) {
        slowKey = 'slow-$i';
        fastKey = 'fast-$i';
        if (spiderAffinitySlot('$slowKey|${slow.path}', 2) !=
            spiderAffinitySlot('$fastKey|${fast.path}', 2)) {
          break;
        }
      }
      final host = DesktopPythonSpiderHost(
        location: PythonRuntimeLocation(
          Platform.isWindows ? 'python' : 'python3',
          hostScript.path,
          false,
        ),
        workerCount: 2,
        circuitBreaker: SpiderCircuitBreaker(
          threshold: 2,
          cooldown: const Duration(milliseconds: 400),
        ),
      );
      addTearDown(host.dispose);

      Future<Object?> slowCall() => host.request(
        'call',
        scriptPath: slow.path,
        method: 'homeContent',
        args: [true],
        siteKey: slowKey,
        timeout: const Duration(milliseconds: 700),
      );

      final watch = Stopwatch()..start();
      final slowFuture = slowCall();
      // 先挂错误监听再等快站：CI 冷启动快站可能慢于慢站 700ms
      // 超时，错误先完成且无人监听会被报未处理异步错误。
      final slowExpectation = expectLater(
        slowFuture,
        throwsA(isA<PythonSpiderHostFailure>()),
      );
      final fastResult = await host.call(
        fast.path,
        ext: '',
        method: 'homeContent',
        args: [true],
        siteKey: fastKey,
      );
      expect(fastResult, contains('电影'));
      // 快站冷启动含 Python 进程拉起，CI 负载下放宽到 10 秒；
      // 慢站睡 30 秒，10 秒内返回仍证明未被连坐阻塞。
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      await slowExpectation;
      await expectLater(slowCall(), throwsA(isA<PythonSpiderHostFailure>()));
      final circuitWatch = Stopwatch()..start();
      await expectLater(
        slowCall(),
        throwsA(predicate((e) => e.toString().contains('熔断'))),
      );
      expect(circuitWatch.elapsed, lessThan(const Duration(milliseconds: 500)));
      expect(
        await host.call(
          fast.path,
          ext: '',
          method: 'homeContent',
          args: [true],
          siteKey: fastKey,
        ),
        contains('电影'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await expectLater(
        slowCall(),
        throwsA(predicate((e) => e.toString().contains('执行超时'))),
      );
    });

    test('等待队列满快速失败', () async {
      final hostScript = File(
        'android/shared/python-spider/desktop_host.py',
      ).absolute;
      if (!hostScript.existsSync()) {
        markTestSkipped('共享宿主源码不在工作目录');
        return;
      }
      final temp = await Directory.systemTemp.createTemp('candy-q-');
      addTearDown(() => temp.delete(recursive: true));
      final slow = File('${temp.path}/slow.py');
      await slow.writeAsString(
        'import time\n'
        'from base.spider import Spider as BaseSpider\n'
        'class Spider(BaseSpider):\n'
        '    def homeContent(self, filter):\n'
        '        time.sleep(30)\n'
        '        return {"class": []}\n',
      );
      final host = DesktopPythonSpiderHost(
        location: PythonRuntimeLocation(
          Platform.isWindows ? 'python' : 'python3',
          hostScript.path,
          false,
        ),
        workerCount: 1,
        queueCapacity: 1,
      );
      addTearDown(host.dispose);
      Future<Object?> call() => host.request(
        'call',
        scriptPath: slow.path,
        method: 'homeContent',
        args: [true],
        siteKey: 'slow',
        timeout: const Duration(milliseconds: 900),
      );
      final first = call();
      final second = call();
      // 同慢站用例：先挂监听，避免超时错误先于 expectLater 完成。
      final firstExpectation = expectLater(
        first,
        throwsA(isA<PythonSpiderHostFailure>()),
      );
      final secondExpectation = expectLater(
        second,
        throwsA(isA<PythonSpiderHostFailure>()),
      );
      await expectLater(
        call(),
        throwsA(predicate((e) => e.toString().contains('队列已满'))),
      );
      await firstExpectation;
      await secondExpectation;
    });
  });
}
