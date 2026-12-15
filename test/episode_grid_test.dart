import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/player/chip_reveal.dart';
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
  bool selecting = false,
  Set<int> selected = const {},
}) => MaterialApp(
  home: Scaffold(
    body: EpisodeGrid(
      episodes: _episodes(count),
      current: current,
      selecting: selecting,
      selected: selected,
      onSelectionChanged: () {},
      onPick: onPick,
      touch: true,
    ),
  ),
);

void _phoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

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
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('打开时落在当前集所在组，当前集跨组变化时跟随', (tester) async {
    await tester.pumpWidget(_app(count: 45, current: 24, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('25'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    await tester.pumpWidget(_app(count: 45, current: 41, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('42'), findsOneWidget);
    expect(find.text('25'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('不超过 20 集不显示分组胶囊', (tester) async {
    await tester.pumpWidget(_app(count: 20, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('1-20'), findsNothing);
    expect(find.text('20'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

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
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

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
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('胶囊 reveal 最小滚动：可见不动、只滚到边、首末钳制不居中', () {
    // 已完整可见（含 margin）不滚。
    expect(
      chipRevealTarget(
        pixels: 100,
        minExtent: 0,
        maxExtent: 600,
        startOffset: 200,
        endOffset: 50,
      ),
      isNull,
    );
    // 在右侧屏外：只滚到右缘留 margin，不居中。
    expect(
      chipRevealTarget(
        pixels: 0,
        minExtent: 0,
        maxExtent: 600,
        startOffset: 500,
        endOffset: 420,
      ),
      432,
    );
    // 在左侧屏外：只滚到左缘留 margin。
    expect(
      chipRevealTarget(
        pixels: 500,
        minExtent: 0,
        maxExtent: 600,
        startOffset: 200,
        endOffset: 120,
      ),
      188,
    );
    // 首胶囊在起始位置不滚出空白。
    expect(
      chipRevealTarget(
        pixels: 0,
        minExtent: 0,
        maxExtent: 600,
        startOffset: 16,
        endOffset: -300,
      ),
      isNull,
    );
    // 末胶囊钳制在 maxExtent，不居中。
    expect(
      chipRevealTarget(
        pixels: 0,
        minExtent: 0,
        maxExtent: 400,
        startOffset: 520,
        endOffset: 440,
      ),
      400,
    );
  });

  testWidgets('续播远组：当前组胶囊自动滚入可见且不居中', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(count: 400, current: 390, onPick: (_) {}));
    await tester.pumpAndSettle();

    expect(find.text('391'), findsOneWidget);
    final chip = tester.getRect(find.text('381-400'));
    expect(chip.left, greaterThanOrEqualTo(0));
    expect(chip.right, lessThanOrEqualTo(360));
    // 最小滚动贴胶囊行右缘，而不是居中：胶囊行右缘是正倒序按钮
    // 左侧（按钮占宽 + 测试字体胶囊宽，中心不可能到 260），贴右
    // 即文字右缘距按钮左缘只剩胶囊内边距+行尾 inset（约 30）。
    final toggle = tester.getRect(
      find.byKey(const ValueKey('episode-order-toggle')),
    );
    expect(chip.right, greaterThan(toggle.left - 40));
    expect(chip.center.dx, greaterThan(180));
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('首组胶囊不滚、点按已可见相邻胶囊行不跳动', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(count: 45, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.text('1-20')).dx;

    await tester.tap(find.text('21-40'));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget);
    expect(tester.getTopLeft(find.text('1-20')).dx, before);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('播放面板横滑切组：左右滑、首末钳制、上下滚不切组', (
    tester,
  ) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(count: 45, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();

    // 左滑去下一组。
    await tester.dragFrom(const Offset(300, 300), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    // 上下滚集数不切组（纵向手势不被横滑认领）。
    await tester.dragFrom(const Offset(180, 500), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget, reason: '仍在第二组');
    await tester.dragFrom(const Offset(180, 200), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget, reason: '仍在第二组');

    // 右滑回上一组，再右滑在首组钳制不回绕。
    await tester.dragFrom(const Offset(60, 300), const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    await tester.dragFrom(const Offset(60, 300), const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);

    // 滑到末组后继续左滑钳制。
    await tester.dragFrom(const Offset(300, 300), const Offset(-160, 0));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(300, 300), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('41'), findsOneWidget);
    await tester.dragFrom(const Offset(300, 300), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('41'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('边缘起始横滑不切组（留给边缘返回）', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(count: 45, current: 24, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget);

    await tester.dragFrom(const Offset(8, 300), const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget, reason: '左边缘起始不切组');

    await tester.dragFrom(const Offset(352, 300), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(find.text('21'), findsOneWidget, reason: '右边缘起始不切组');
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('倒序横滑按展示顺序切组', (tester) async {
    _phoneSurface(tester);
    EpisodeOrder.reversed.value = true;
    await tester.pumpWidget(_app(count: 45, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('20'), findsOneWidget);

    // 倒序时当前组在展示末尾，右滑去展示上一组（21-40 组，组内 40→21）。
    await tester.dragFrom(const Offset(60, 300), const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(find.text('40'), findsOneWidget);
    expect(find.text('20'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('胶囊行自身横滑只滚胶囊、不切组', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_app(count: 400, current: 0, onPick: (_) {}));
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.text('1-20')).dx;

    await tester.dragFrom(const Offset(120, 26), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget, reason: '仍在首组');
    expect(tester.getTopLeft(find.text('1-20')).dx, lessThan(before));
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('多选模式横拖仍是拖选、不切组', (tester) async {
    _phoneSurface(tester);
    final selected = <int>{};
    await tester.pumpWidget(
      _app(
        count: 45,
        current: 0,
        onPick: (_) {},
        selecting: true,
        selected: selected,
      ),
    );
    await tester.pumpAndSettle();

    await tester.dragFrom(const Offset(46, 82), const Offset(134, 0));
    await tester.pumpAndSettle();
    expect(selected, containsAll(<int>[0, 1, 2]));
    expect(find.text('1'), findsOneWidget, reason: '仍在首组');
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
