import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/player/episode_grid.dart';
import 'package:duanju_app/ui/player/episode_order.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Episode> _episodes(int count) => [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number}, number),
];

Widget _app({
  required int count,
  required int current,
  required ValueChanged<int> onPick,
}) => MaterialApp(
  home: Scaffold(
    body: EpisodeGrid(
      episodes: _episodes(count),
      current: current,
      selecting: false,
      selected: const {},
      onSelectionChanged: () {},
      onPick: onPick,
      touch: true,
    ),
  ),
);

void main() {
  setUp(EpisodeOrder.reset);
  tearDown(EpisodeOrder.reset);

  test('倒序映射往返一致：分组顺序翻转、组内翻转、绝对下标不变', () {
    expect(episodeGroupsInDisplayOrder(45, false), [0, 1, 2]);
    expect(episodeGroupsInDisplayOrder(45, true), [2, 1, 0]);
    expect(episodeIndicesInGroup(45, 2, true), [44, 43, 42, 41, 40]);
    expect(episodeIndicesInGroup(45, 1, true).first, 39);
    expect(episodeIndicesInGroup(45, 1, true).last, 20);
    expect(episodeIndicesInGroup(45, 0, true).last, 0);
    for (final reversed in [false, true]) {
      for (var index = 0; index < 45; index++) {
        final group = index ~/ episodeGroupSize;
        final offset = episodeOffsetOfIndex(45, index, reversed);
        expect(
          episodeIndexAtOffset(45, group, offset, reversed),
          index,
          reason: 'index=$index reversed=$reversed',
        );
      }
      for (var group = 0; group < 3; group++) {
        final position = episodeGroupDisplayPosition(45, group, reversed);
        expect(episodeGroupAtDisplayPosition(45, position, reversed), group);
      }
    }
    final episodes = _episodes(45);
    expect(episodeGroupLabelOrdered(episodes, 2, true), '45-41');
    expect(episodeGroupLabelOrdered(episodes, 2, false), '41-45');
    expect(episodeGroupLabelOrdered(episodes, 0, true), '20-1');
  });

  testWidgets('超过 20 集显示 1-20/21-40 分组且只渲染当前组', (tester) async {
    int? picked;
    await tester.pumpWidget(
      _app(count: 45, current: 0, onPick: (index) => picked = index),
    );
    await tester.pumpAndSettle();

    expect(find.text('1-20'), findsOneWidget);
    expect(find.text('21-40'), findsOneWidget);
    expect(find.text('41-45'), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
    expect(find.text('21'), findsNothing);

    await tester.tap(find.text('21-40'));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget);
    expect(find.text('40'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    await tester.tap(find.text('25'));
    expect(picked, 24, reason: '分组内点选仍回全量绝对下标');
  });

  testWidgets('打开时落在当前集所在组，当前集跨组变化时跟随', (tester) async {
    await tester.pumpWidget(_app(count: 45, current: 24, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('25'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    await tester.pumpWidget(_app(count: 45, current: 41, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('42'), findsOneWidget);
    expect(find.text('25'), findsNothing);
  });

  testWidgets('不超过 20 集不显示分组胶囊', (tester) async {
    await tester.pumpWidget(_app(count: 20, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('1-20'), findsNothing);
    expect(find.text('20'), findsOneWidget);
  });

  testWidgets('倒序：末组在前、组内从大到小，点选仍回绝对下标', (tester) async {
    int? picked;
    await tester.pumpWidget(
      _app(count: 45, current: 0, onPick: (index) => picked = index),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();

    expect(find.text('倒序'), findsOneWidget);
    // 分组胶囊倒序排列（末组在前），但停留在当前集所在组不丢位置。
    expect(find.text('45-41'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('45-41')).dx,
      lessThan(tester.getTopLeft(find.text('20-1')).dx),
    );
    expect(find.text('20'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('45'), findsNothing);
    // 组内从大到小：20 在 19 左边。
    expect(
      tester.getTopLeft(find.text('20')).dx,
      lessThan(tester.getTopLeft(find.text('19')).dx),
    );

    await tester.tap(find.text('45-41'));
    await tester.pumpAndSettle();
    expect(find.text('45'), findsOneWidget);
    expect(find.text('41'), findsOneWidget);
    await tester.tap(find.text('43'));
    expect(picked, 42);

    await tester.tap(find.text('40-21'));
    await tester.pumpAndSettle();
    expect(find.text('40'), findsOneWidget);
    expect(find.text('21'), findsOneWidget);
    await tester.tap(find.text('21'));
    expect(picked, 20);
  });

  testWidgets('倒序打开落在当前集所在组，顺序跨面板会话一致', (tester) async {
    EpisodeOrder.reversed.value = true;
    await tester.pumpWidget(_app(count: 45, current: 24, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('40-21'), findsOneWidget);
    expect(find.text('25'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    // 新开一个选集面板（模拟详情→播放面板）仍是倒序。
    await tester.pumpWidget(_app(count: 10, current: 2, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('倒序'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('10')).dx,
      lessThan(tester.getTopLeft(find.text('9')).dx),
    );
  });
}
