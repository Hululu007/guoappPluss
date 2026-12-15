import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/crash_evidence.dart';
import 'package:duanju_app/crash_reporter.dart';
import 'package:duanju_app/diagnostics_report.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/diagnostics_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

CrashRecordSummary summary(Map<String, Object?> payload) =>
    CrashRecordSummary.fromPayload({
      'version': '2.5.59+253',
      'platform': 'android',
      'time': '2026-12-15T14:00:00Z',
      ...payload,
    });

void main() {
  group('原因人话', () {
    test('退出原因逐类映射，带信号/子进程/内存', () {
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-low-memory',
          'message':
              'reason=low-memory status=0 pssKb=524288 rssKb=600000 '
              'process=main importance=100 description=',
        }).reason,
        contains('低内存'),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-low-memory',
          'message':
              'reason=low-memory status=0 pssKb=524288 '
              'process=main importance=100',
        }).reason,
        contains('512 MB'),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-crash-native',
          'message': 'reason=crash-native status=11 process=:spider',
        }).reason,
        allOf(contains('原生层崩溃'), contains('子进程 :spider')),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-signaled',
          'message': 'reason=signaled status=9 process=main',
        }).reason,
        contains('SIGKILL'),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-anr',
          'message': 'reason=anr status=0 process=main',
        }).reason,
        contains('ANR'),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-permission-change',
          'message': 'reason=permission-change status=0 process=main',
        }).reason,
        contains('非崩溃'),
      );
      expect(
        summary({
          'source': 'android-exit',
          'type': 'process-exit-dependency-died',
          'message': 'reason=dependency-died status=0 process=main',
        }).reason,
        contains('依赖进程'),
      );
    });

    test('各来源映射与一行摘要含时间/版本', () {
      final uncaught = summary({
        'source': 'android-uncaught',
        'type': 'java.lang.OutOfMemoryError',
        'message': 'Failed to allocate',
      });
      expect(uncaught.reason, contains('OutOfMemoryError'));
      expect(uncaught.formatLine(), contains('版本 2.5.59+253'));
      expect(
        summary({
          'source': 'go-core',
          'type': 'panic',
          'context': 'cover-scan',
          'message': 'index out of range',
          'version': '',
        }).formatLine(),
        allOf(contains('后台任务异常已恢复（cover-scan）'), contains('版本未知')),
      );
      expect(
        summary({
          'source': 'spider-bridge',
          'type': 'java.lang.StackOverflowError',
        }).reason,
        contains('爬虫桥层'),
      );
    });
  });

  group('mergeCrashSummaries', () {
    test('同指纹同时刻去重，倒序，Java 崩溃双证据只留一条', () {
      final uncaught = summary({
        'source': 'android-uncaught',
        'type': 'java.lang.RuntimeException',
        'fingerprint': 'aaa',
        'time': '2026-12-15T14:00:05Z',
      });
      final exitCrash = summary({
        'source': 'android-exit',
        'type': 'process-exit-crash',
        'fingerprint': 'bbb',
        'time': '2026-12-15T14:00:06Z',
        'message': 'reason=crash status=0 process=main',
      });
      final lowMemory = summary({
        'source': 'android-exit',
        'type': 'process-exit-low-memory',
        'fingerprint': 'ccc',
        'time': '2026-12-15T15:00:00Z',
        'message': 'reason=low-memory status=0 process=main',
      });
      final merged = mergeCrashSummaries([
        uncaught,
        uncaught,
        exitCrash,
        lowMemory,
      ]);
      expect(merged.length, 2);
      expect(merged.first.type, 'process-exit-low-memory');
      expect(merged.last.source, 'android-uncaught');
    });

    test('同因退出反复发生（指纹含时刻）不被吞', () {
      final merged = mergeCrashSummaries([
        summary({
          'source': 'android-exit',
          'type': 'process-exit-low-memory',
          'fingerprint': 't1',
          'time': '2026-12-15T14:00:00Z',
          'message': 'reason=low-memory process=main',
        }),
        summary({
          'source': 'android-exit',
          'type': 'process-exit-low-memory',
          'fingerprint': 't2',
          'time': '2026-12-15T16:00:00Z',
          'message': 'reason=low-memory process=main',
        }),
      ]);
      expect(merged.length, 2);
    });
  });

  group('归档与读取', () {
    test('待报删除后历史仍可读，摘要不带堆栈', () async {
      final dir = await Directory.systemTemp.createTemp('crash-evidence');
      addTearDown(() => dir.delete(recursive: true));
      final pending = File('${dir.path}/pending-1-abc.json');
      await pending.writeAsString(
        jsonEncode({
          'version': '2.5.59+253',
          'platform': 'android',
          'source': 'android-exit',
          'type': 'process-exit-crash-native',
          'message': 'reason=crash-native status=11 process=main',
          'stack': 'secret stack frames',
          'fingerprint': 'abc',
          'time': '2026-12-15T14:00:00Z',
        }),
      );
      expect(CrashReporter.recentCrashesFrom(dir).length, 1);

      CrashReporter.archiveSummaries(dir, [
        Map<String, Object?>.from(
          jsonDecode(await pending.readAsString()) as Map,
        ),
      ]);
      await pending.delete();

      final history = CrashReporter.recentCrashesFrom(dir);
      expect(history.length, 1);
      expect(history.single.reason, contains('原生层崩溃'));
      final raw = await File('${dir.path}/history.json').readAsString();
      expect(raw, isNot(contains('secret stack')));
    });
  });

  group('诊断导出', () {
    test('报告含脱敏崩溃摘要，不带地址/token/路径', () {
      final report = buildDiagnosticsReport(
        version: '2.5.59+253',
        platform: 'android 14',
        sourceName: '红果',
        proxyStatus: '关（直连）',
        entries: const ['[10:00:00.0] 启动完成'],
        crashes: [
          summary({
            'source': 'go-core',
            'type': 'panic',
            'context': 'cover-scan',
            'message':
                'GET https://api.example.com/vod?token=secret9 failed '
                '/storage/emulated/0/Download/Candy/py/x.py',
          }),
          summary({
            'source': 'android-exit',
            'type': 'process-exit-low-memory',
            'message':
                'reason=low-memory status=0 pssKb=524288 '
                'process=main description=token=secret8',
          }),
        ],
      );
      expect(report, contains('最近崩溃（2 条）：'));
      expect(report, contains('后台任务异常已恢复（cover-scan）'));
      expect(report, contains('低内存'));
      expect(report, contains('版本 2.5.59+253'));
      for (final secret in ['api.example.com', 'secret9', 'secret8', 'x.py']) {
        expect(report, isNot(contains(secret)), reason: secret);
      }
    });

    test('无崩溃时如实标注，background_panic 归因崩溃', () {
      final report = buildDiagnosticsReport(
        version: '2.5.59+253',
        platform: 'android 14',
        sourceName: '',
        proxyStatus: '关（直连）',
        entries: const ['[10:00:00.0] 启动完成'],
      );
      expect(report, contains('最近崩溃：暂无崩溃记录'));
      expect(
        humanizeRecentError(const [
          '[10:01:00.0] [Crash] background_panic cover-scan: boom',
        ]),
        contains('崩溃'),
      );
    });
  });

  testWidgets('诊断页展示结构化崩溃记录（时间/原因/版本）', (tester) async {
    final dir = Directory.systemTemp.createTempSync('crash-view');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/pending-1-abc.json').writeAsStringSync(
      jsonEncode({
        'version': '2.5.59+253',
        'platform': 'android',
        'source': 'android-exit',
        'type': 'process-exit-low-memory',
        'message': 'reason=low-memory status=0 pssKb=524288 process=main',
        'stack': '',
        'fingerprint': 'abc',
        'time': DateTime.now().toUtc().toIso8601String(),
      }),
    );
    CrashReporter.setDirectoryForTesting(dir);
    addTearDown(() => CrashReporter.setDirectoryForTesting(null));
    final store = await openStore();
    final repository = FakeRepository()
      ..resource = const ResourceSettings(proxyMode: 'direct');
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        version: '2.5.59+253',
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: Scaffold(body: DiagnosticsView(store: store)),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.scrollUntilVisible(find.text('崩溃记录'), 200);
    await tester.pump();
    expect(find.textContaining('低内存'), findsOneWidget);
    expect(find.textContaining('版本 2.5.59+253'), findsWidgets);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
