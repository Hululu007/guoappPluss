import 'dart:async';

import 'package:duanju_app/content_translation.dart';
import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/television_detail.dart';
import 'package:duanju_app/ui/player/episode_order.dart';
import 'package:duanju_app/ui/widgets/status_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Drama _drama(String key, {String? title}) => Drama(
  id: 'hongguo:$key',
  source: 'hongguo',
  title: title ?? '测试剧$key',
  description:
      '这是一段足够长的简介，用来验证左栏简介按可用高度算行数、超长省略，'
          '全文走简介按钮弹窗。' *
      6,
  category: '都市',
  score: '8.5',
  onlineDate: '2024-01-01',
  episodes: 80,
  tags: const ['甜宠', '逆袭', '都市', '爽剧', '豪门', '复仇'],
);

List<Episode> _episodes(int count) => [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number}, number),
];

class _Harness {
  _Harness(this.key, this.details, this.store, this.events, this.navigatorKey);
  final GlobalKey<TelevisionDetailState> key;
  final DramaDetails details;
  final LocalStore store;
  final List<String> events;
  final GlobalKey<NavigatorState> navigatorKey;
  TelevisionDetailState get state => key.currentState!;
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

/// 装配最小 TelevisionDetail：假仓储供集数、内存 store、status 仿
/// detail_page（加载中 loading、失败带 autofocus 重试钮）。
Future<_Harness> _open(
  WidgetTester tester, {
  Size size = const Size(1280, 720),
  int count = 80,
  bool fail = false,
  int? watchEpisode,
  bool withSeasons = false,
  bool withLines = false,
  bool fullActions = false,
  bool navigator = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = await openStore();
  final drama = _drama('a', title: '这是一个很长很长的测试剧标题用来验证两行省略效果');
  if (watchEpisode != null) {
    await store.saveWatch(watching(drama, episode: watchEpisode));
  }
  final repository = FakeRepository();
  final episodes = _episodes(count);
  repository.details[drama.id] = DramaDetail(
    drama,
    episodes,
    playLines: withLines
        ? [
            PlayLine(id: 'l1', name: '线路一', episodes: episodes),
            PlayLine(id: 'l2', name: '线路二', episodes: episodes),
          ]
        : const [],
    lineId: withLines ? 'l1' : '',
  );
  final season2 = _drama('b', title: '测试剧第二季');
  if (withSeasons) {
    repository.details[season2.id] = DramaDetail(season2, _episodes(50));
    repository.seasonLists[drama.id] = [
      DramaSeason(number: 1, drama: drama),
      DramaSeason(number: 2, drama: season2),
    ];
    repository.seasonLists[season2.id] = repository.seasonLists[drama.id]!;
  }
  if (fail) repository.detailFailure = '站源超时';
  final details = DramaDetails(repository, store, drama);
  addTearDown(details.dispose);
  final key = GlobalKey<TelevisionDetailState>();
  final navigatorKey = GlobalKey<NavigatorState>();
  final events = <String>[];

  Widget detailPage() => Scaffold(
    body: ListenableBuilder(
      listenable: Listenable.merge([details, store, EpisodeOrder.reversed]),
      builder: (context, _) => TelevisionDetail(
        key: key,
        details: details,
        store: store,
        status: details.loading
            ? StatusView.loading(key: const ValueKey('loading'))
            : StatusView(
                key: const ValueKey('error'),
                title: '剧集信息暂时不可用',
                message: details.error,
                icon: Icons.error_outline_rounded,
                action: '重试',
                onAction: details.load,
                autofocus: true,
              ),
        onResume: () => events.add('resume'),
        onEpisode: (index) => events.add('episode:$index'),
        onSeason: (season) => unawaited(details.selectSeason(season)),
        onLine: details.selectLine,
        onDescription: () => events.add('description'),
        onOtherFollows: fullActions ? () => events.add('other') : null,
        onReviews: fullActions ? () => events.add('reviews') : null,
      ),
    ),
  );

  await tester.pumpWidget(
    AppScope(
      repository: repository,
      formFactor: FormFactor.television,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        theme: ThemeData.dark(),
        home: navigator
            ? Scaffold(
                body: Center(
                  child: ElevatedButton(
                    autofocus: true,
                    onPressed: () => navigatorKey.currentState!.push(
                      MaterialPageRoute<void>(builder: (_) => detailPage()),
                    ),
                    child: const Text('打开详情'),
                  ),
                ),
              )
            : detailPage(),
      ),
    ),
  );
  if (navigator) {
    await tester.tap(find.text('打开详情'));
    await _pump(tester);
  }
  await _pump(tester);
  await _pump(tester);
  return _Harness(key, details, store, events, navigatorKey);
}

void main() {
  setUp(EpisodeOrder.reset);
  tearDown(EpisodeOrder.reset);

  test('左栏宽/列数/可见行数纯函数钳制', () {
    expect(tvDetailLeftWidth(960), closeTo(326.4, 0.01));
    expect(tvDetailLeftWidth(1920), 360);
    expect(tvDetailLeftWidth(600), 250);
    // 960 宽右栏内容 513 → 7 列；1280 宽 799 → 10 列；窄屏钳 6。
    expect(tvDetailColumns(513), 7);
    expect(tvDetailColumns(799), 10);
    expect(tvDetailColumns(300), 6);
    expect(tvDetailColumns(2000), 10);
    // 网格高 312（960×540 全行齐）→ 5 整行 + 预览；400 → 7 行。
    expect(tvDetailVisibleRows(312), 5);
    expect(tvDetailVisibleRows(400), 7);
    expect(tvDetailVisibleRows(46), 1);
    expect(tvDetailVisibleRows(0), 1);
  });

  testWidgets('960×540 与 1280×720 不溢出，列数行数按右栏算', (tester) async {
    final small = await _open(
      tester,
      size: const Size(960, 540),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(small.state.debugColumns, 7);
    expect(small.state.debugVisibleRows, 5);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('继续播放 第 35 集'), findsOneWidget);

    final large = await _open(
      tester,
      size: const Size(1280, 720),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(large.state.debugColumns, 10);
    expect(large.state.debugVisibleRows, 8);
  });

  testWidgets('进页落左栏播放，上下逐钮顶底停住，右键跨栏落当前集', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 0);
    expect(
      FocusManager.instance.primaryFocus,
      isNot(isA<FocusScopeNode>()),
      reason: '主体应持有焦点',
    );

    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugActionIndex, 0, reason: '左栏顶停住');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugActionIndex, 1);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugActionIndex, 2, reason: '左栏底停住（共 3 钮）');

    // 任意左栏钮右键跨栏，首次落网格当前集（第 35 集下标 34）。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugOnLeftColumn, isFalse);
    expect(harness.state.debugRightRow, 'grid');
    expect(harness.state.debugCellIndex, 34);

    // 网格内左键线性逐集；到第 0 列再左键回左栏记忆钮（简介钮）。
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(harness.state.debugCellIndex, 30);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 2, reason: '回左栏记忆钮');
  });

  testWidgets('右栏行序 order→ranges→grid，记忆行跨栏恢复，排序左右停住', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 34);
    await _key(tester, LogicalKeyboardKey.arrowUp); // 网格行内上移
    expect(harness.state.debugCellIndex, 24);
    await _key(tester, LogicalKeyboardKey.arrowUp); // 首行上回分组
    expect(harness.state.debugRightRow, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowUp); // 分组上回排序
    expect(harness.state.debugRightRow, 'order');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugRightRow, 'order', reason: '排序开关左右停住');
    expect(harness.state.debugOnLeftColumn, isFalse);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugRightRow, 'order');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(EpisodeOrder.reversed.value, isTrue, reason: 'OK 切换倒序');
    await _key(tester, LogicalKeyboardKey.enter);
    expect(EpisodeOrder.reversed.value, isFalse);

    // 下到分组，左边缘回左栏；再右键应恢复记忆行（分组）而非网格。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugRightRow, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowLeft); // 分组 21-40 → 1-20
    await _key(tester, LogicalKeyboardKey.arrowLeft); // 最左组再左回左栏
    expect(harness.state.debugOnLeftColumn, isTrue);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugRightRow, 'ranges', reason: '右栏记忆行恢复');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugRightRow, 'grid');
  });

  testWidgets('返回两段式：右栏/左栏非首项先回播放钮，再按退出', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, navigator: true);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugOnLeftColumn, isFalse);

    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('选集'), findsOneWidget, reason: '第一段不退出');
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 0);

    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugActionIndex, 1);
    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('选集'), findsOneWidget, reason: '左栏非首项先回播放钮');
    expect(harness.state.debugActionIndex, 0);

    await harness.navigatorKey.currentState!.maybePop();
    await _pump(tester);
    expect(find.text('打开详情'), findsOneWidget, reason: '第二段退出');
  });

  testWidgets('空集：重试钮左键回左栏，左栏右键直达重试，左栏照常可用', (tester) async {
    final harness = await _open(tester, fail: true);
    expect(find.text('重试'), findsOneWidget);
    expect(harness.details.episodes, isEmpty);

    // 初始重试钮 autofocus，左键回左栏播放钮。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 0);

    // 左栏上下可用（播放/追剧/简介）。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugActionIndex, 1);

    // 左栏右键无集直达重试钮。
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugOnLeftColumn, isFalse);
    final retryFocus = Focus.of(tester.element(find.text('重试')));
    expect(retryFocus.hasFocus, isTrue, reason: '焦点应在重试钮上');

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 1, reason: '回左栏记忆钮');
  });

  testWidgets('倒序跨栏落当前集，左键按展示方向走，第 0 列回左栏', (tester) async {
    EpisodeOrder.reversed.value = true;
    final harness = await _open(tester, watchEpisode: 35);
    expect(find.text('40-21'), findsWidgets, reason: '倒序分组胶囊+范围提示');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 34, reason: '倒序仍落当前集');
    // 展示左移 = 绝对集号 +1。
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugCellIndex, 35);
    for (var i = 0; i < 4; i++) {
      await _key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(harness.state.debugCellIndex, 39, reason: '展示第 0 列');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugOnLeftColumn, isTrue);
  });

  testWidgets('换季瞬态集数为空保留右栏记忆行，集数回来恢复', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, withSeasons: true);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugRightRow, 'grid');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugRightRow, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugRightRow, 'seasons');
    await _key(tester, LogicalKeyboardKey.arrowRight); // 季游标到第二季
    await _key(tester, LogicalKeyboardKey.enter); // 换季
    await _pump(tester);
    await _pump(tester);
    expect(harness.details.episodes, hasLength(50));
    expect(harness.state.debugOnLeftColumn, isFalse, reason: '不瞬移左栏');
    expect(harness.state.debugRightRow, 'seasons', reason: '记忆行恢复');
  });

  testWidgets('focusEpisode 落右栏当前集，focusPlay 回左栏播放', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    harness.state.focusEpisode(50);
    await _pump(tester);
    expect(harness.state.debugOnLeftColumn, isFalse);
    expect(harness.state.debugRightRow, 'grid');
    expect(harness.state.debugCellIndex, 50);
    harness.state.focusPlay();
    await _pump(tester);
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 0);
  });

  testWidgets('1920×1080 不溢出列数钳 10，单集右栏只有网格', (tester) async {
    final large = await _open(
      tester,
      size: const Size(1920, 1080),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    expect(large.state.debugColumns, 10);

    final single = await _open(tester, count: 1);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(single.state.debugRightRow, 'grid');
    expect(single.state.debugCellIndex, 0);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(single.state.debugCellIndex, 0, reason: '单集下键停住');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(single.state.debugOnLeftColumn, isTrue, reason: '第 0 列左键回左栏');
  });

  testWidgets('线路行左右逐格、左边缘回左栏，OK 切线保留行记忆', (tester) async {
    final harness = await _open(tester, watchEpisode: 35, withLines: true);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugRightRow, 'ranges');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(harness.state.debugRightRow, 'lines');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(harness.details.lineId, 'l2');
    expect(harness.state.debugRightRow, 'lines', reason: '切线后仍在线路行');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(harness.state.debugOnLeftColumn, isTrue, reason: '线路首项左键回左栏');
  });

  testWidgets('矮屏可见行少于组内行数时网格窗口随焦点滚动', (tester) async {
    final harness = await _open(
      tester,
      size: const Size(800, 420),
      withSeasons: true,
      withLines: true,
    );
    expect(tester.takeException(), isNull);
    expect(harness.state.debugColumns, 6);
    expect(harness.state.debugVisibleRows, 3);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 0);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(harness.state.debugCellIndex, 18);
    expect(find.text('7-20'), findsOneWidget, reason: '范围提示随窗口滚动');
  });

  testWidgets('长按右键加速逐集，点按选集与左栏钮都走同一游标', (tester) async {
    final harness = await _open(tester, watchEpisode: 35);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await _pump(tester);
    expect(
      harness.state.debugCellIndex,
      greaterThan(34),
      reason: '长按应跨栏后继续逐集加速',
    );

    await tester.tap(find.text('36'));
    await _pump(tester);
    expect(harness.events, contains('episode:35'));
    expect(harness.state.debugCellIndex, 35);

    await tester.tap(find.text('简介'));
    await _pump(tester);
    expect(harness.events, contains('description'));
    expect(harness.state.debugOnLeftColumn, isTrue);
    expect(harness.state.debugActionIndex, 2);
  });

  testWidgets('翻译中预留译名行不溢出，窗口缩放列数变化且当前集保持', (tester) async {
    contentTranslation.active.value = true;
    addTearDown(() => contentTranslation.active.value = false);
    final harness = await _open(
      tester,
      size: const Size(960, 540),
      watchEpisode: 35,
      withSeasons: true,
      withLines: true,
      fullActions: true,
    );
    expect(tester.takeException(), isNull);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(harness.state.debugCellIndex, 34);
    expect(harness.state.debugColumns, 7);

    tester.view.physicalSize = const Size(1920, 1080);
    await _pump(tester);
    expect(tester.takeException(), isNull);
    expect(harness.state.debugColumns, 10);
    expect(harness.state.debugCellIndex, 34, reason: '缩放后当前集不丢');
    expect(harness.state.debugOnLeftColumn, isFalse);
  });
}
