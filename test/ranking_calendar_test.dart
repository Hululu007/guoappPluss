import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_calendar.dart';

Drama drama(String id, {String onlineDate = '', String heat = ''}) => Drama(
  id: id,
  source: 'hongguo',
  title: '剧$id',
  onlineDate: onlineDate,
  heat: heat,
);

void main() {
  test('上线日期多形态解析，无日期不编造', () {
    expect(parseOnlineDate('2026-12-10'), DateTime(2026, 12, 10));
    expect(parseOnlineDate('2026-12-10 00:04'), DateTime(2026, 12, 10, 0, 4));
    expect(parseOnlineDate('2026/12/10'), DateTime(2026, 12, 10));
    expect(parseOnlineDate('20261210'), DateTime(2026, 12, 10));
    expect(parseOnlineDate(''), isNull);
    expect(parseOnlineDate('近期上线'), isNull);
  });

  test('周历周一到周日', () {
    // 2026-12-10 是周四。
    final days = weekDays(DateTime(2026, 12, 10));
    expect(days.first, DateTime(2026, 12, 7));
    expect(days.last, DateTime(2026, 12, 13));
    expect(days[3], DateTime(2026, 12, 10));
  });

  test('日历按天分组同剧去重', () {
    final grouped = groupCalendarEntries([
      CalendarEntry(drama('1'), DateTime(2026, 12, 10, 0, 4)),
      CalendarEntry(drama('1'), DateTime(2026, 12, 10, 9)),
      CalendarEntry(drama('2'), DateTime(2026, 12, 11), reserved: true),
    ]);
    expect(grouped[DateTime(2026, 12, 10)]!.length, 1);
    expect(grouped[DateTime(2026, 12, 11)]!.single.reserved, isTrue);
  });

  test('新剧推荐近30天降序，无日期不进', () {
    final items = recentNewDramas([
      drama('old', onlineDate: '2026-10-01'),
      drama('new', onlineDate: '2026-12-10'),
      drama('mid', onlineDate: '2026-12-01'),
      drama('nodate'),
    ], now: DateTime(2026, 12, 10));
    expect(items.map((d) => d.id), ['new', 'mid']);
  });

  test('热度万亿换算', () {
    expect(heatValue(drama('1', heat: '7129万')), 71290000);
    expect(heatValue(drama('2', heat: '1.2亿')), 120000000);
    expect(heatValue(drama('3')), 0);
  });
}
