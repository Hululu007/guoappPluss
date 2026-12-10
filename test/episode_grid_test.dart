import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/player/episode_grid.dart';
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
}
