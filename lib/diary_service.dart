import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class DiaryService {
  static final List<String> _entries = <String>[];
  static const int maxEntries = 500;
  static String? nativeLogPath;
  static String _nativeText = '';
  static int _clears = 0;
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static void add(String message) {
    final entry = '[${_clock(DateTime.now())}] $message';
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    revision.value++;
    debugPrint('[Diary] $message');
  }

  static final Map<String, DateTime> _throttledAt = {};

  /// 同一 key 一分钟内只记一条。落盘失败这类可能被串行队列反复触发
  /// 的静默异常用它落日志：既不再无声无息，也不会把 500 条日记刷满。
  static void addThrottled(String key, String message) {
    final now = DateTime.now();
    final last = _throttledAt[key];
    if (last != null && now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _throttledAt[key] = now;
    add(message);
  }

  static List<String> get entries => List<String>.unmodifiable([
    ..._entries,
    if (_nativeText.isNotEmpty) ..._nativeText.split('\n'),
  ]);

  static Future<void> clear() async {
    _entries.clear();
    _throttledAt.clear();
    _nativeText = '';
    _clears++;
    revision.value++;
    final path = nativeLogPath;
    if (path == null) return;
    for (final name in [path, '$path.1', '$path.2']) {
      try {
        await File(name).delete();
      } on FileSystemException {
        continue;
      }
    }
  }

  static String get fullText => [_entries.join('\n'), _nativeText].join('\n');

  static Future<void> refreshNativeLogs() async {
    final path = nativeLogPath;
    if (path == null) return;
    final clears = _clears;
    final lines = <String>[];
    for (final name in ['$path.1', path]) {
      RandomAccessFile? file;
      try {
        file = await File(name).open();
        final size = await file.length();
        final start = size > 128 * 1024 ? size - 128 * 1024 : 0;
        await file.setPosition(start);
        final text = utf8.decode(
          await file.read(size - start),
          allowMalformed: true,
        );
        for (final line in text.split('\n').skip(start > 0 ? 1 : 0)) {
          try {
            final event = jsonDecode(line) as Map<String, dynamic>;
            final name = event['event'] as String? ?? '';
            if (name.startsWith('stream.')) {
              lines.add(_nativeLine(event, name.substring('stream.'.length)));
            } else if (name == 'video.decoder') {
              final time = DateTime.parse(event['time'] as String).toLocal();
              lines.add('[${_clock(time)}] [Video] ${event['message']}');
            } else if (name == 'background_panic') {
              // Go safeGo 后台 panic：此前被这里的事件白名单挡掉，
              // 诊断页/导出看不到。message 在 Go 侧已脱敏，导出时
              // Dart 侧再脱敏一遍。只放行这一类，其余事件照旧过滤
              // （cover_failed 等量大且含源信息，不进日记）。
              final time = DateTime.parse(event['time'] as String).toLocal();
              final message = event['message'] as String? ?? '';
              lines.add('[${_clock(time)}] [Crash] background_panic $message');
            }
          } catch (_) {}
        }
      } on FileSystemException {
        continue;
      } finally {
        await file?.close();
      }
    }
    if (clears != _clears) return;
    final text = lines
        .skip(lines.length > 500 ? lines.length - 500 : 0)
        .join('\n');
    if (text == _nativeText) return;
    _nativeText = text;
    // 原生日志是异步读回来的，不 bump revision 诊断页父级不会
    // 重建，background_panic 要等下一条日记才露面。
    revision.value++;
  }

  static String _nativeLine(Map<String, dynamic> event, String name) {
    final time = DateTime.parse(event['time'] as String).toLocal();
    final status = event['httpStatus'];
    return [
      '[${_clock(time)}] [Stream] $name',
      event['host'],
      if (status != null) 'HTTP $status',
      event['responseType'],
      event['message'],
    ].whereType<String>().where((part) => part.isNotEmpty).join(' ');
  }

  static String _clock(DateTime time) =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}.${time.millisecond ~/ 100}';
}
