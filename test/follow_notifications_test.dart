import 'package:duanju_app/follow_notifications.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/reserve/reservation_book.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/follow_notifications');
  final shown = <Map<Object?, Object?>>[];
  final scheduled = <List<Object?>>[];
  var deliver = true;

  setUp(() {
    shown.clear();
    scheduled.clear();
    deliver = true;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'scheduleReservations') {
            scheduled.add(
              List<Object?>.from((call.arguments as Map)['items'] as List),
            );
            return null;
          }
          if (call.method == 'showFollowUpdate') {
            shown.add(Map<Object?, Object?>.from(call.arguments as Map));
            return deliver;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  FollowUpdateNotice notice(String key) => FollowUpdateNotice(
    key: key,
    dramaId: 'src:1',
    title: '测试剧',
    body: '更新了 1 集',
  );

  Future<FollowNotifier> notifier() async => FollowNotifier(
    await SharedPreferences.getInstance(),
    channel: channel,
    supported: true,
  );

  test('首次运行只记基线不弹历史积压，之后新更新只提醒一次', () async {
    final first = await notifier();
    await first.notifyUpdates([notice('a|episodes:10')], enabled: true);
    expect(shown, isEmpty);

    await first.notifyUpdates([
      notice('a|episodes:10'),
      notice('a|episodes:11'),
    ], enabled: true);
    expect(shown, hasLength(1));
    expect(shown.single['dramaId'], 'src:1');

    final second = await notifier();
    await second.notifyUpdates([notice('a|episodes:11')], enabled: true);
    expect(shown, hasLength(1));
  });

  test('开关关闭时静默记账，重新打开不补弹', () async {
    final first = await notifier();
    await first.notifyUpdates(const [], enabled: true);
    await first.notifyUpdates([notice('a|episodes:11')], enabled: false);
    await first.notifyUpdates([notice('a|episodes:11')], enabled: true);
    expect(shown, isEmpty);
  });

  test('预约预计日期同步成到日上午十点的系统提醒，过期与关闭不排', () async {
    final first = await notifier();
    final now = DateTime(2026, 12, 10, 9);
    WatchReservation reservation(String id, DateTime? expected) =>
        WatchReservation(
          drama: Drama(id: id, source: 'src', title: '剧$id'),
          expectedDate: expected,
          createdAt: now,
          updatedAt: now,
        );
    await first.syncReservationReminders(
      [
        reservation('src:1', DateTime(2026, 12, 20)),
        reservation('src:2', DateTime(2026, 12, 1)),
        reservation('src:3', null),
      ],
      enabled: true,
      now: now,
    );
    expect(scheduled, hasLength(1));
    final items = scheduled.single.cast<Map<Object?, Object?>>();
    expect(items, hasLength(1));
    expect(items.single['dramaId'], 'src:1');
    expect(
      items.single['atMillis'],
      DateTime(2026, 12, 20, 10).millisecondsSinceEpoch,
    );

    await first.syncReservationReminders(
      [reservation('src:1', DateTime(2026, 12, 20))],
      enabled: false,
      now: now,
    );
    expect(scheduled.last, isEmpty);
  });

  test('待上线季不是可连播的下一季', () {
    Drama drama(String id, {String onlineDate = '', int episodes = 10}) =>
        Drama(
          id: id,
          source: 'src',
          title: id,
          onlineDate: onlineDate,
          episodes: episodes,
        );
    final upcoming = DramaDetail(
      drama('src:1'),
      const [],
      seasons: [
        DramaSeason(number: 1, drama: drama('src:1')),
        DramaSeason(
          number: 2,
          drama: drama('src:2', onlineDate: '2999-01-01', episodes: 0),
        ),
      ],
    );
    expect(upcoming.nextSeason, isNull);
    final aired = DramaDetail(
      drama('src:1'),
      const [],
      seasons: [
        DramaSeason(number: 1, drama: drama('src:1')),
        DramaSeason(number: 2, drama: drama('src:2')),
      ],
    );
    expect(aired.nextSeason?.drama.id, 'src:2');
  });

  test('发送失败不记账，下次检查补发', () async {
    final first = await notifier();
    await first.notifyUpdates(const [], enabled: true);
    deliver = false;
    await first.notifyUpdates([notice('a|season:src:2')], enabled: true);
    expect(shown, hasLength(1));
    deliver = true;
    await first.notifyUpdates([notice('a|season:src:2')], enabled: true);
    expect(shown, hasLength(2));
    await first.notifyUpdates([notice('a|season:src:2')], enabled: true);
    expect(shown, hasLength(2));
  });
}
