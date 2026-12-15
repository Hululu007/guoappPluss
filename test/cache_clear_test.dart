import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/data_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CacheRepository extends FakeRepository {
  _CacheRepository({this.measurable = true});

  final bool measurable;
  int clearCount = 0;
  bool cleared = false;

  @override
  Future<int> cacheBytes() async {
    if (!measurable) throw StateError('measure failed');
    return cleared ? 2 << 20 : 10 << 20;
  }

  @override
  Future<void> clearCache() async {
    clearCount++;
    cleared = true;
  }
}

Future<void> _pumpCard(
  WidgetTester tester,
  _CacheRepository repository,
) async {
  final store = await openStore();
  await tester.pumpWidget(
    AppScope(
      repository: repository,
      formFactor: FormFactor.phone,
      child: MaterialApp(
        home: Scaffold(body: DataCard(store: store, onCleared: () {})),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

/// 有界推进对话框动画，不用 pumpAndSettle：CI 上它曾整段挂到
/// 超时（对话框树里有持续调度帧的控件时 settle 永不成立，
/// 10 分钟默认超时把 checks 拖死）。Material 对话框进出动画
/// 约 200ms，推进 400ms 足够且可预期。
Future<void> _pumpDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('cacheClearedMessage', () {
    test('前后实测变小才报释放量', () {
      expect(
        cacheClearedMessage(10 << 20, 2 << 20),
        '缓存已清理，释放 8.0 MB',
      );
    });

    test('测不到或没变小不编数字', () {
      expect(cacheClearedMessage(-1, 0), '缓存已清理');
      expect(cacheClearedMessage(10 << 20, -1), '缓存已清理');
      expect(cacheClearedMessage(null, null), '缓存已清理');
      expect(cacheClearedMessage(0, 0), '缓存已清理');
      expect(cacheClearedMessage(2 << 20, 3 << 20), '缓存已清理');
    });
  });

  testWidgets('清缓存先确认说明范围，取消不清，确认后报释放量', (tester) async {
    final repository = _CacheRepository();
    await _pumpCard(tester, repository);
    expect(find.textContaining('已用 10.0 MB'), findsOneWidget);

    await tester.tap(find.text('清理缓存'));
    await _pumpDialog(tester);
    expect(find.text('清理缓存？'), findsOneWidget);
    expect(find.textContaining('当前缓存已用 10.0 MB'), findsOneWidget);
    expect(find.textContaining('不会删除观看历史、收藏、追剧'), findsOneWidget);
    expect(repository.clearCount, 0);

    await tester.tap(find.text('取消'));
    await _pumpDialog(tester);
    expect(repository.clearCount, 0);

    await tester.tap(find.text('清理缓存'));
    await _pumpDialog(tester);
    await tester.tap(find.text('清理'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.clearCount, 1);
    expect(find.text('缓存已清理，释放 8.0 MB'), findsOneWidget);
    expect(find.textContaining('已用 2.0 MB'), findsOneWidget);
    // 排空 SnackBar 的自动消失定时器，不留 pending timer。
    await tester.pump(const Duration(seconds: 5));
    // testWidgets 默认超时 10 分钟且 --timeout 压不住它（CI 实证）：
    // 显式封顶 90 秒，挂死时快速失败、结果可见，不拖死整步。
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('测不到大小时只说已清理，不报释放量', (tester) async {
    final repository = _CacheRepository(measurable: false);
    await _pumpCard(tester, repository);

    await tester.tap(find.text('清理缓存'));
    await _pumpDialog(tester);
    expect(find.textContaining('当前缓存已用'), findsNothing);
    await tester.tap(find.text('清理'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.clearCount, 1);
    expect(find.text('缓存已清理'), findsOneWidget);
    expect(find.textContaining('释放'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
