import 'package:duanju_app/playback_stagger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 调度器用注入时钟算预算，fake timer 只管到点触发：
  // 测试里手动推进时钟与 pump 同步。
  var fakeNow = DateTime.utc(2026, 12, 15);
  StaggerScheduler makeScheduler() => StaggerScheduler(
    interval: const Duration(milliseconds: 400),
    now: () => fakeNow,
  );
  Future<void> advance(WidgetTester tester, Duration step) async {
    fakeNow = fakeNow.add(step);
    await tester.pump(step);
  }

  testWidgets('same-tick background tasks start one budget apart', (
    tester,
  ) async {
    final scheduler = makeScheduler();
    addTearDown(scheduler.dispose);
    final started = <String>[];

    // 模拟开播 5 秒同一 tick 扎堆：预热/保存/弹幕预取。
    scheduler.schedule('warm', () => started.add('warm'));
    scheduler.schedule('save', () => started.add('save'));
    scheduler.schedule('danmaku', () => started.add('danmaku'));
    expect(started, isEmpty);

    await tester.pump(Duration.zero);
    expect(started, ['warm']);
    // 预算未到：第二个任务不能同 tick 跟上。
    await advance(tester, const Duration(milliseconds: 399));
    expect(started, ['warm']);
    await advance(tester, const Duration(milliseconds: 1));
    expect(started, ['warm', 'save']);
    await advance(tester, const Duration(milliseconds: 400));
    expect(started, ['warm', 'save', 'danmaku']);
    expect(scheduler.pendingCount, 0);
  });

  testWidgets('minDelay lets a task yield the startup spike', (tester) async {
    final scheduler = makeScheduler();
    addTearDown(scheduler.dispose);
    final started = <String>[];

    scheduler.schedule(
      'warm',
      () => started.add('warm'),
      minDelay: const Duration(milliseconds: 1200),
    );
    await advance(tester, const Duration(milliseconds: 1199));
    expect(started, isEmpty);
    await advance(tester, const Duration(milliseconds: 1));
    expect(started, ['warm']);
  });

  testWidgets('higher priority takes the next budget slot', (tester) async {
    final scheduler = makeScheduler();
    addTearDown(scheduler.dispose);
    final started = <String>[];

    scheduler.schedule('first', () => started.add('first'));
    await tester.pump(Duration.zero);
    expect(started, ['first']);
    scheduler.schedule('low', () => started.add('low'), priority: 0);
    scheduler.schedule('high', () => started.add('high'), priority: 10);
    await advance(tester, const Duration(milliseconds: 400));
    expect(started, ['first', 'high']);
    await advance(tester, const Duration(milliseconds: 400));
    expect(started, ['first', 'high', 'low']);
  });

  testWidgets('same key coalesces and cancel drops the task', (tester) async {
    final scheduler = makeScheduler();
    addTearDown(scheduler.dispose);
    final started = <String>[];

    // 进度 tick 反复调度同一任务：只跑最后一次，不堆积。
    scheduler.schedule('save', () => started.add('stale'));
    scheduler.schedule('save', () => started.add('fresh'));
    scheduler.schedule('warm', () => started.add('warm'));
    scheduler.cancel('warm');
    expect(scheduler.pendingCount, 1);
    await advance(tester, const Duration(seconds: 2));
    expect(started, ['fresh']);

    scheduler.schedule('later', () => started.add('later'));
    scheduler.dispose();
    await advance(tester, const Duration(seconds: 2));
    expect(started, ['fresh']);
  });

  testWidgets('a failing task does not block the next slot', (tester) async {
    final scheduler = makeScheduler();
    addTearDown(scheduler.dispose);
    final started = <String>[];

    scheduler.schedule('boom', () async => throw StateError('boom'));
    scheduler.schedule('next', () => started.add('next'));
    await tester.pump(Duration.zero);
    await advance(tester, const Duration(milliseconds: 400));
    expect(started, ['next']);
  });
}
