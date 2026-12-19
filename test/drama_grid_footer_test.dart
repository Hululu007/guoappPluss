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
  const _FooterHost({required this.feed, required this.firstTileFocus});
  final DramaFeed feed;
  final FocusNode firstTileFocus;

  @override
  State<_FooterHost> createState() => _FooterHostState();
}

class _FooterHostState extends State<_FooterHost> {
  final retryFocus = FocusNode(debugLabel: 'test-footer-retry');
  final handle = DramaGridFocusHandle();
  int returnIndex = 0;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.feed.removeListener(_changed);
    retryFocus.dispose();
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
  Widget build(BuildContext context) => CustomScrollView(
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
          onRetryUp: () => handle.focusIndex(returnIndex),
        ),
      ),
    ],
  );
}

Widget _app(DramaFeed feed, FocusNode firstTileFocus) => AppScope(
  repository: FakeRepository(),
  formFactor: FormFactor.television,
  child: MaterialApp(
    home: Scaffold(
      body: _FooterHost(feed: feed, firstTileFocus: firstTileFocus),
    ),
  ),
);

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

  testWidgets(
    'TV 页脚六键：末行下键落重试、上键回末行、重试后焦点不悬空',
    (tester) async {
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
      expect(
        FocusManager.instance.primaryFocus,
        isNot(isA<FocusScopeNode>()),
      );
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'TV 页脚无 error：末行下键原地停住不跳空白',
    (tester) async {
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
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
