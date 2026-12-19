import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 与 explore/search 页脚接线同构的最小宿主：
/// 网格末行下键（error 态）落重试钮，上键/自救回原格。
class _FooterHost extends StatefulWidget {
  const _FooterHost({
    required this.feed,
    required this.firstTileFocus,
    this.retryFocusNode,
    this.hidden = false,
  });
  final DramaFeed feed;
  final FocusNode firstTileFocus;

  /// 外部重试节点（换节点用例）；不传用宿主自带。
  final FocusNode? retryFocusNode;

  /// 模拟切 tab 隐藏：ExcludeFocus + TickerMode 关。
  final bool hidden;

  @override
  State<_FooterHost> createState() => _FooterHostState();
}

class _FooterHostState extends State<_FooterHost> {
  final _ownRetryFocus = FocusNode(debugLabel: 'test-footer-retry');
  FocusNode get retryFocus => widget.retryFocusNode ?? _ownRetryFocus;
  final handle = DramaGridFocusHandle();
  int returnIndex = 0;
  int rescueCount = 0;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant _FooterHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      oldWidget.feed.removeListener(_changed);
      widget.feed.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.feed.removeListener(_changed);
    _ownRetryFocus.dispose();
    super.dispose();
  }

  bool _down(int index) {
    final feed = widget.feed;
    if (feed.error.isEmpty || feed.loadingMore) return false;
    returnIndex = index;
    if (focusNodeAttached(retryFocus)) {
      revealFocus(retryFocus);
    } else {
      ensureFocus(
        retryFocus,
        scrollIntoView: () => handle.scrollGrid(1),
        fallback: () => handle.focusIndex(index),
      );
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: widget.hidden,
    child: TickerMode(
      enabled: !widget.hidden,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(58, 16, 58, 0),
            sliver: DramaSliverGrid(
              items: widget.feed.items,
              firstFocusNode: widget.firstTileFocus,
              onDownEdge: _down,
              focusHandle: handle,
              onOpen: (_) {},
            ),
          ),
          SliverToBoxAdapter(
            child: FeedFooter(
              feed: widget.feed,
              retryFocusNode: retryFocus,
              onRetryUp: () {
                rescueCount++;
                handle.focusIndex(returnIndex);
              },
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _app(
  DramaFeed feed,
  FocusNode firstTileFocus, {
  FormFactor formFactor = FormFactor.television,
  FocusNode? retryFocusNode,
  bool hidden = false,
}) => AppScope(
  repository: FakeRepository(),
  formFactor: formFactor,
  child: MaterialApp(
    home: Scaffold(
      body: _FooterHost(
        feed: feed,
        firstTileFocus: firstTileFocus,
        retryFocusNode: retryFocusNode,
        hidden: hidden,
      ),
    ),
  ),
);

/// error 态 feed（首拉带 warning）+ 已泵好的宿主，焦点在重试钮。
Future<({DramaFeed feed, FocusNode firstTile, _FooterHostState host})>
_pumpErrorFooter(WidgetTester tester, {FocusNode? retryFocusNode}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final items = [for (var i = 0; i < 6; i++) drama('e$i', title: '剧$i')];
  var calls = 0;
  final feed = DramaFeed(
    load: (page, force) async {
      calls++;
      return calls == 1
          ? CatalogPage(items, hasMore: true, warning: '加载更多失败')
          : CatalogPage([drama('e6', title: '剧6')], page: page);
    },
  );
  addTearDown(feed.dispose);
  await feed.reload();
  expect(feed.error, isNotEmpty);
  final firstTile = FocusNode(debugLabel: 'test-first-tile-x');
  addTearDown(firstTile.dispose);
  await tester.pumpWidget(
    _app(feed, firstTile, retryFocusNode: retryFocusNode),
  );
  await tester.pump(const Duration(milliseconds: 300));
  final host = tester.state<_FooterHostState>(find.byType(_FooterHost));
  host.retryFocus.requestFocus();
  await tester.pump();
  expect(host.retryFocus.hasFocus, isTrue, reason: '前置：重试钮持焦');
  return (feed: feed, firstTile: firstTile, host: host);
}

void main() {
  test('dramaGridKeysFor 与旧逐格回扫键规则等价（含重复 id）', () {
    List<String> naive(List<Drama> items) => [
      for (var i = 0; i < items.length; i++)
        '${items[i].id}#${items.take(i).where((d) => d.id == items[i].id).length}',
    ];
    final cases = <List<Drama>>[
      const [],
      [drama('a')],
      [drama('a'), drama('b'), drama('a'), drama('a'), drama('b')],
      [for (var i = 0; i < 200; i++) drama('d${i % 7}')],
      [drama('x#0'), drama('x'), drama('x#0')],
    ];
    for (final items in cases) {
      expect(dramaGridKeysFor(items), naive(items));
    }
    expect(dramaGridKeysFor(cases[2]), [
      'hongguo:a#0',
      'hongguo:b#0',
      'hongguo:a#1',
      'hongguo:a#2',
      'hongguo:b#1',
    ]);
  });

  testWidgets('TV 页脚六键：末行下键落重试、上键回末行、重试后焦点不悬空', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var calls = 0;
    final items = [for (var i = 0; i < 6; i++) drama('f$i', title: '剧$i')];
    final feed = DramaFeed(
      load: (page, force) async {
        calls++;
        return calls == 1
            ? CatalogPage(items, hasMore: true, warning: '加载更多失败')
            : CatalogPage([drama('f6', title: '剧6')], page: page);
      },
    );
    addTearDown(feed.dispose);
    await feed.reload();
    expect(feed.error, isNotEmpty);

    final firstTile = FocusNode(debugLabel: 'test-first-tile');
    addTearDown(firstTile.dispose);
    await tester.pumpWidget(_app(feed, firstTile));
    await tester.pump(const Duration(milliseconds: 300));

    final host = tester.state<_FooterHostState>(find.byType(_FooterHost));
    firstTile.requestFocus();
    await tester.pump();
    expect(firstTile.hasFocus, isTrue);

    // 末行（6 格一排）下键落页脚重试钮。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.retryFocus.hasFocus, isTrue, reason: '末行下键应落重试钮');

    // 重试钮下/左右原地停，上键回网格末行原格。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(host.retryFocus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(firstTile.hasFocus, isTrue, reason: '重试钮上键应回末行');

    // 再下到重试钮按确认重试：error 消失后焦点回网格，不悬空。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.retryFocus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 300));
    expect(feed.error, isEmpty);
    expect(firstTile.hasFocus, isTrue, reason: '重试后焦点应回网格');
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('TV 页脚无 error：末行下键原地停住不跳空白', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = [for (var i = 0; i < 6; i++) drama('g$i', title: '剧$i')];
    final feed = DramaFeed(load: (page, force) async => CatalogPage(items));
    addTearDown(feed.dispose);
    await feed.reload();
    expect(feed.error, isEmpty);

    final firstTile = FocusNode(debugLabel: 'test-first-tile-2');
    addTearDown(firstTile.dispose);
    await tester.pumpWidget(_app(feed, firstTile));
    await tester.pump(const Duration(milliseconds: 300));

    firstTile.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(firstTile.hasFocus, isTrue, reason: '无 error 末行下键应停住');
  }, timeout: const Timeout(Duration(seconds: 90)));
  testWidgets('重试钮失焦后 error 再消失：不自救抢焦', (tester) async {
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(tester);
    // 用户主动把焦点移回网格（error 还在）。
    firstTile.requestFocus();
    await tester.pump();
    expect(firstTile.hasFocus, isTrue);
    // error 异步消失：守候已清，不排回程。
    await feed.loadMore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(feed.error, isEmpty);
    expect(host.rescueCount, 0);
    expect(firstTile.hasFocus, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('页面被新路由盖住后 error 消失：不抢焦回隐藏页', (tester) async {
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(tester);
    final context = tester.element(find.byType(_FooterHost));
    // 盖一层无可聚焦控件的路由：焦点落新路由 scope，
    // 旧实现会把自救焦点抢回隐藏页网格。
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('详情'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(host.retryFocus.hasFocus, isFalse);
    await feed.loadMore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(feed.error, isEmpty);
    expect(host.rescueCount, 0, reason: '隐藏页不得自救抢焦');
    expect(firstTile.hasFocus, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('切 tab 隐藏（ExcludeFocus/TickerMode 关）后 error 消失：不抢焦', (
    tester,
  ) async {
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(tester);
    await tester.pumpWidget(_app(feed, firstTile, hidden: true));
    await tester.pump();
    expect(host.retryFocus.hasFocus, isFalse);
    await feed.loadMore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.rescueCount, 0);
    expect(firstTile.hasFocus, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('换 feed 重试钮消失且旧节点持焦：排一帧回网格', (tester) async {
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(tester);
    final items = [for (var i = 0; i < 6; i++) drama('n$i', title: '新$i')];
    final next = DramaFeed(load: (page, force) async => CatalogPage(items));
    addTearDown(next.dispose);
    await next.reload();
    expect(next.error, isEmpty);
    await tester.pumpWidget(_app(next, firstTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.rescueCount, 1);
    expect(firstTile.hasFocus, isTrue, reason: '换 feed 后焦点回网格不悬空');
    expect(feed.error, isNotEmpty);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('换重试节点且旧节点持焦：排一帧回网格', (tester) async {
    final nodeA = FocusNode(debugLabel: 'retry-a');
    final nodeB = FocusNode(debugLabel: 'retry-b');
    addTearDown(nodeA.dispose);
    addTearDown(nodeB.dispose);
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(
      tester,
      retryFocusNode: nodeA,
    );
    expect(nodeA.hasFocus, isTrue);
    await tester.pumpWidget(_app(feed, firstTile, retryFocusNode: nodeB));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.rescueCount, 1);
    expect(firstTile.hasFocus, isTrue);
    expect(nodeB.hasFocus, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('TV 切手机形态重试钮摘外层节点且持焦：排一帧回网格', (tester) async {
    final (:feed, :firstTile, :host) = await _pumpErrorFooter(tester);
    await tester.pumpWidget(
      _app(feed, firstTile, formFactor: FormFactor.phone),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.rescueCount, 1);
    expect(firstTile.hasFocus, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('items 同表引用重建：键表不重算，焦点节点不换', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = [for (var i = 0; i < 6; i++) drama('k$i', title: '剧$i')];
    final feed = DramaFeed(load: (page, force) async => CatalogPage(items));
    addTearDown(feed.dispose);
    await feed.reload();
    final firstTile = FocusNode(debugLabel: 'test-first-tile-k');
    addTearDown(firstTile.dispose);
    await tester.pumpWidget(_app(feed, firstTile));
    await tester.pump(const Duration(milliseconds: 300));
    firstTile.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final focused = FocusManager.instance.primaryFocus;
    expect(focused, isNot(firstTile));
    // 同表同长原地换内容后以同一 feed/items 重建：
    // identical 跳过键重算，格子元素与焦点节点原样保留
    // （重算会因键变化销毁旧节点再自救到新节点）。
    items[1] = drama('k1x', title: '换掉的剧');
    await tester.pumpWidget(_app(feed, firstTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(FocusManager.instance.primaryFocus, same(focused));
    expect(find.text('换掉的剧'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
