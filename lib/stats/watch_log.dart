import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

/// 每日观看日志：从功能上线起按天累计实际推进的播放秒数。
///
/// 历史记录每部剧只保留最新一条，无法还原过去每天看了多久；
/// 因此统计页的历史总量用进度估算，日历与近 7/30 天用这里的
/// 真实日志（上线前的日子为空，页面会如实标注）。
///
/// 数据只存本机 SharedPreferences，按用户隔离，保留最近 400 天。
class WatchLog {
  WatchLog(this._preferences, {required this.profileId});

  final SharedPreferences _preferences;
  final String profileId;

  static const _keepDays = 400;

  String get _key => 'watchLog.v1.$profileId';

  static String dayKey(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }

  /// 全部日志：`yyyy-MM-dd -> 秒数`。
  Map<String, int> get days {
    final raw = _preferences.getString(_key);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is num)
            entry.key as String: (entry.value as num).round(),
      };
    } catch (_) {
      return const {};
    }
  }

  int secondsOn(DateTime day) => days[dayKey(day)] ?? 0;

  /// 最近 [count] 天（含今天）每天的秒数，旧到新。
  List<({DateTime day, int seconds})> recentDays(int count, {DateTime? now}) {
    final today = now ?? DateTime.now();
    final base = DateTime(today.year, today.month, today.day);
    final all = days;
    return [
      for (var offset = count - 1; offset >= 0; offset--)
        (
          day: base.subtract(Duration(days: offset)),
          seconds: all[dayKey(base.subtract(Duration(days: offset)))] ?? 0,
        ),
    ];
  }

  int get totalSeconds => days.values.fold(0, (sum, value) => sum + value);

  int get activeDays => days.values.where((value) => value > 0).length;

  /// 连续观看天数：从今天（今天还没看则从昨天）往前数。
  int streak({DateTime? now}) {
    final today = now ?? DateTime.now();
    var cursor = DateTime(today.year, today.month, today.day);
    final all = days;
    if ((all[dayKey(cursor)] ?? 0) <= 0) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    var count = 0;
    while ((all[dayKey(cursor)] ?? 0) > 0) {
      count++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return count;
  }

  Future<void> add(int seconds, {DateTime? at}) async {
    if (seconds <= 0) return;
    final all = Map<String, int>.of(days);
    final key = dayKey(at ?? DateTime.now());
    all[key] = (all[key] ?? 0) + seconds;
    if (all.length > _keepDays) {
      final keys = all.keys.toList()..sort();
      for (final old in keys.take(all.length - _keepDays)) {
        all.remove(old);
      }
    }
    await _preferences.setString(_key, jsonEncode(all));
  }

  /// 由一次进度落盘估算本次真实推进的秒数。
  ///
  /// 同集位置前进计差值；跳到下一集计上一集剩余 + 本集已播；
  /// 快进/拖动会虚高，单次封顶 180 秒（落盘间隔约 30 秒，
  /// 正常推进远低于封顶）。回退、换剧、首次记录不计。
  static int deltaSeconds(WatchEntry? previous, WatchEntry next) {
    if (previous == null || previous.drama.id != next.drama.id) return 0;
    double delta;
    if (next.episode == previous.episode) {
      delta = next.position - previous.position;
    } else if (next.episode == previous.episode + 1) {
      final remaining = previous.duration > previous.position
          ? previous.duration - previous.position
          : 0.0;
      delta = remaining + next.position;
    } else {
      return 0;
    }
    if (delta <= 0) return 0;
    return delta.clamp(0, 180).round();
  }
}
