import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/diary_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native stream events are shown as readable lines', () async {
    final directory = await Directory.systemTemp.createTemp('diary');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/app.log';
    final time = DateTime(2026, 10, 22, 9, 5, 7, 300);
    await File(path).writeAsString(
      [
        {
          'time': time.toUtc().toIso8601String(),
          'level': 'warning',
          'event': 'stream.upstream_status',
          'host': 'cdn.test',
          'httpStatus': 403,
          'message': 'session=abc asset=segment path=/a.ts',
        },
        {
          'time': time.toUtc().toIso8601String(),
          'level': 'error',
          'event': 'cover_failed',
          'message': 'ignored',
        },
        {
          'time': time.toUtc().toIso8601String(),
          'level': 'error',
          'event': 'background_panic',
          'message': 'cover-scan: index out of range',
        },
      ].map(jsonEncode).join('\n'),
    );
    DiaryService.nativeLogPath = path;
    addTearDown(() => DiaryService.nativeLogPath = null);

    await DiaryService.refreshNativeLogs();

    // background_panic 放行进日记（诊断页/导出可见），
    // cover_failed 等其余事件照旧过滤。
    expect(DiaryService.entries, [
      '[09:05:07.3] [Stream] upstream_status cdn.test HTTP 403 '
          'session=abc asset=segment path=/a.ts',
      '[09:05:07.3] [Crash] background_panic '
          'cover-scan: index out of range',
    ]);

    await DiaryService.clear();
    await DiaryService.refreshNativeLogs();

    expect(DiaryService.entries, isEmpty);
    expect(File(path).existsSync(), isFalse);
  });

  test('addThrottled 同一 key 一分钟内只记一条', () async {
    await DiaryService.clear();
    DiaryService.addThrottled('write-a', '[存储] 落盘失败 A');
    DiaryService.addThrottled('write-a', '[存储] 落盘失败 A');
    DiaryService.addThrottled('write-b', '[存储] 落盘失败 B');
    expect(DiaryService.entries.length, 2);
    expect(DiaryService.entries.first, contains('落盘失败 A'));
    expect(DiaryService.entries.last, contains('落盘失败 B'));
    await DiaryService.clear();
    expect(DiaryService.entries, isEmpty);
  });
}
