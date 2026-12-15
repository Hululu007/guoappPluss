import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/detail/update_read_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Widget _app(Widget child) =>
    MaterialApp(home: Scaffold(body: Center(child: child)));

void main() {
  setUpAll(installSourceFixture);

  testWidgets('无更新不显示入口；有更新露出 chip，点击标为已读后消失', (tester) async {
    final store = await openStore();
    final item = drama('a', episodes: 80);
    await store.toggleFavorite(item);

    await tester.pumpWidget(
      _app(UpdateReadChip(store: store, dramaId: item.id)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('update-read-chip')), findsNothing);

    // 源站更新到 83 集：未读 3 集。
    await store.refreshDrama(drama('a', episodes: 83));
    expect(store.following(item.id)?.newEpisodes, 3);

    await tester.pumpWidget(
      _app(UpdateReadChip(store: store, dramaId: item.id)),
    );
    await tester.pumpAndSettle();
    expect(find.text('3 集更新 · 标为已读'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-read-chip')));
    await tester.pumpAndSettle();
    expect(store.following(item.id)?.hasUpdates, isFalse);
    expect(find.byKey(const ValueKey('update-read-chip')), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('未追剧不显示假入口', (tester) async {
    final store = await openStore();
    await tester.pumpWidget(
      _app(UpdateReadChip(store: store, dramaId: 'hongguo:missing')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('update-read-chip')), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('系列季未读聚合到当前季详情，批量标读', (tester) async {
    final store = await openStore();
    final season1 = drama('s1', title: '系列剧1');
    final season2 = drama('s2', title: '系列剧2', episodes: 60);
    await store.toggleFavorite(season1);
    await store.observeFollowSeasons(season1.id, const []);
    await store.observeFollowSeasons(season1.id, [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ]);
    expect(store.following(season1.id)?.updateBadge, '第2季已上线');

    // 正在看第二季详情（本季未追），第一季的未读提醒仍露出入口。
    await tester.pumpWidget(
      _app(
        UpdateReadChip(
          store: store,
          dramaId: season2.id,
          seasonIds: [season1.id, season2.id],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第2季已上线 · 标为已读'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('update-read-chip')));
    await tester.pumpAndSettle();
    expect(store.following(season1.id)?.hasUpdates, isFalse);
    expect(find.byKey(const ValueKey('update-read-chip')), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('updateReadInfo 只收有更新的已追 id 并聚合文案', () async {
    final store = await openStore();
    final a = drama('a', episodes: 10);
    final b = drama('b', episodes: 20);
    await store.toggleFavorite(a);
    await store.toggleFavorite(b);
    await store.refreshDrama(drama('a', episodes: 12));

    final info = updateReadInfo(
      store,
      dramaId: b.id,
      seasonIds: [a.id, b.id],
    );
    expect(info.ids, [a.id]);
    expect(info.badge, '2 集更新');
    expect(info.label, '2 集更新 · 标为已读');

    final none = updateReadInfo(store, dramaId: b.id);
    expect(none.hasUpdates, isFalse);
  });
}
