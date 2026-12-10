import 'models.dart';

/// 排行榜 / 追剧日历的纯逻辑：上线日期解析、周历分组、新剧排序。
/// 只用站源真实给的 onlineDate / 预约预计日期，不编造上新时间。

/// 解析 onlineDate：支持 2026-12-10、2026-12-10 00:04、2026/12/10、
/// 20261210 等形态；解析不出返回 null（该剧不进日历）。
DateTime? parseOnlineDate(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final direct = DateTime.tryParse(text.replaceAll('/', '-'));
  if (direct != null) return direct;
  final digits = text.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 8) {
    final year = int.tryParse(digits.substring(0, 4));
    final month = int.tryParse(digits.substring(4, 6));
    final day = int.tryParse(digits.substring(6, 8));
    if (year != null && month != null && day != null) {
      final date = DateTime(year, month, day);
      if (date.year == year && date.month == month && date.day == day) {
        return date;
      }
    }
  }
  return null;
}

DateTime dayOnly(DateTime date) => DateTime(date.year, date.month, date.day);

/// 本周一到周日（截图周历条）。
List<DateTime> weekDays(DateTime anchor) {
  final day = dayOnly(anchor);
  final monday = day.subtract(Duration(days: day.weekday - 1));
  return [for (var i = 0; i < 7; i++) monday.add(Duration(days: i))];
}

/// 一条日历条目：剧 + 日期 + 是否来自预约账本（预计上线）。
class CalendarEntry {
  const CalendarEntry(this.drama, this.date, {this.reserved = false});
  final Drama drama;
  final DateTime date;
  final bool reserved;
}

/// 按天分组（键为当天零点），同剧同天只留一条，预约条目优先标注。
Map<DateTime, List<CalendarEntry>> groupCalendarEntries(
  Iterable<CalendarEntry> entries,
) {
  final grouped = <DateTime, List<CalendarEntry>>{};
  final seen = <String>{};
  final sorted = entries.toList()
    ..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return a.drama.title.compareTo(b.drama.title);
    });
  for (final entry in sorted) {
    final day = dayOnly(entry.date);
    if (!seen.add('${entry.drama.source}|${entry.drama.id}|$day')) continue;
    grouped.putIfAbsent(day, () => []).add(entry);
  }
  return grouped;
}

/// 新剧推荐：有上线日期的按日期降序（同日按热度），
/// 只留最近 [withinDays] 天与未来待上线的；没有则退回全部有日期的。
List<Drama> recentNewDramas(
  Iterable<Drama> dramas, {
  required DateTime now,
  int withinDays = 30,
}) {
  final seen = <String>{};
  final dated = <(Drama, DateTime)>[];
  for (final drama in dramas) {
    if (!seen.add('${drama.source}|${drama.id}')) continue;
    final date = parseOnlineDate(drama.onlineDate);
    if (date != null) dated.add((drama, date));
  }
  dated.sort((a, b) {
    final byDate = b.$2.compareTo(a.$2);
    if (byDate != 0) return byDate;
    return heatValue(b.$1).compareTo(heatValue(a.$1));
  });
  final cutoff = dayOnly(now).subtract(Duration(days: withinDays));
  final recent = [
    for (final (drama, date) in dated)
      if (!dayOnly(date).isBefore(cutoff)) drama,
  ];
  return recent.isNotEmpty ? recent : [for (final (drama, _) in dated) drama];
}

/// 热度数值：heat/views 里的数字（含「万」换算），无榜单站源排序用。
double heatValue(Drama drama) {
  for (final raw in [drama.heat, drama.views]) {
    final match = RegExp(r'([\d.]+)\s*(万|亿)?').firstMatch(raw);
    if (match == null) continue;
    final value = double.tryParse(match.group(1)!) ?? 0;
    if (value <= 0) continue;
    return switch (match.group(2)) {
      '万' => value * 10000,
      '亿' => value * 100000000,
      _ => value,
    };
  }
  return 0;
}
