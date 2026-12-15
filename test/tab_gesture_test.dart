import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/widgets/category_tabs.dart';
import 'package:duanju_app/ui/widgets/choice_panel.dart';
import 'package:duanju_app/ui/widgets/tab_swipe.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _labels = ['推荐', '真人', '漫剧'];

class _SwipeHarness extends StatefulWidget {
  const _SwipeHarness({this.child, this.initial = 0, this.enabled = true});
  final Widget? child;
  final int initial;
  final bool enabled;
  @override
  State<_SwipeHarness> createState() => _SwipeHarnessState();
}

class _SwipeHarnessState extends State<_SwipeHarness> {
  late int tab = widget.initial;

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: HorizontalTabSwipe(
        enabled: widget.enabled,
        preview: (delta) {
          final next = tab + delta;
          if (next < 0 || next >= _labels.length) {
            return TabSwipePreview(
              delta > 0 ? '已是最后一个分类' : '已是第一个分类',
              canSwitch: false,
            );
          }
          return TabSwipePreview(_labels[next]);
        },
        onSwipe: (delta) => setState(() => tab += delta),
        child:
            widget.child ??
            Center(child: Text('当前:${_labels[tab]}')),
      ),
    ),
  );
}

Finder get _feedback => find.byKey(const ValueKey('tab-swipe-feedback'));

void main() {
  group('tabSwipeDelta 阈值判定', () {
    test('拖满阈值才切，左滑下一个右滑上一个', () {
      expect(tabSwipeDelta(dx: -63, dy: 0, velocityX: 0), 0);
      expect(tabSwipeDelta(dx: -64, dy: 0, velocityX: 0), 1);
      expect(tabSwipeDelta(dx: 80, dy: 10, velocityX: 0), -1);
    });

    test('快速横甩不用拖满阈值，慢拖小位移不切', () {
      expect(tabSwipeDelta(dx: -30, dy: 0, velocityX: -600), 1);
      expect(tabSwipeDelta(dx: -30, dy: 0, velocityX: -200), 0);
      expect(tabSwipeDelta(dx: -30, dy: 0, velocityX: 600), 0);
    });

    test('纵向占主导不切，上下刷不被吞', () {
      expect(tabSwipeDelta(dx: -80, dy: 120, velocityX: -800), 0);
      expect(tabSwipeDelta(dx: -80, dy: -80, velocityX: 0), 0);
    });

    test('左边缘 24dp 守卫', () {
      expect(tabSwipeEdgeGuarded(0), isTrue);
      expect(tabSwipeEdgeGuarded(24), isTrue);
      expect(tabSwipeEdgeGuarded(25), isFalse);
    });
  });

  group('HorizontalTabSwipe 手势', () {
    testWidgets('左滑切下一个并浮出反馈胶囊，右滑切回', (tester) async {
      await tester.pumpWidget(const _SwipeHarness());
      await tester.dragFrom(const Offset(400, 300), const Offset(-160, 0));
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsOneWidget);
      expect(
        find.descendant(of: _feedback, matching: find.text('真人')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 800));
      expect(_feedback, findsNothing);

      await tester.dragFrom(const Offset(400, 300), const Offset(160, 0));
      await tester.pump();
      expect(find.text('当前:推荐'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('小幅拖拽不切换', (tester) async {
      await tester.pumpWidget(const _SwipeHarness());
      await tester.dragFrom(const Offset(400, 300), const Offset(-30, 0));
      await tester.pump();
      expect(find.text('当前:推荐'), findsOneWidget);
      expect(_feedback, findsNothing);
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('左边缘起手不触发，不撞系统返回', (tester) async {
      await tester.pumpWidget(const _SwipeHarness(initial: 1));
      await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsNothing);
      // 边缘外同样右滑则正常切回。
      await tester.dragFrom(const Offset(200, 300), const Offset(160, 0));
      await tester.pump();
      expect(find.text('当前:推荐'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('边缘守卫只认本次起手：取消/禁用切换后不残留旧起手点', (tester) async {
      await tester.pumpWidget(const _SwipeHarness(initial: 1));

      // 非边缘起手拖到一半被系统取消：不切换，起手点清零。
      final cancelled = await tester.startGesture(const Offset(400, 300));
      await cancelled.moveBy(const Offset(-100, 0));
      await tester.pump();
      await cancelled.cancel();
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsNothing);

      // 紧接着左边缘右滑：不能拿上一次非边缘起手点放行。
      await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsNothing);

      // 禁用期间在左边缘按下、启用后才移动：本次起手点
      // 没被捕获，按忽略处理，不绕过边缘守卫。
      await tester.pumpWidget(
        const _SwipeHarness(initial: 1, enabled: false),
      );
      final edgeDown = await tester.startGesture(const Offset(10, 300));
      await tester.pumpWidget(const _SwipeHarness(initial: 1));
      await edgeDown.moveBy(const Offset(180, 0));
      await edgeDown.up();
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsNothing);

      // 之后正常非边缘右滑照常切回，守卫没有卡死。
      await tester.dragFrom(const Offset(400, 300), const Offset(160, 0));
      await tester.pump();
      expect(find.text('当前:推荐'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('拖拽中途禁用再启用，边缘守卫仍按新起手判定', (tester) async {
      await tester.pumpWidget(const _SwipeHarness(initial: 1));
      // 非边缘起手拖拽中途被禁用，结束回调可能不送达。
      final drag = await tester.startGesture(const Offset(400, 300));
      await drag.moveBy(const Offset(-100, 0));
      await tester.pump();
      await tester.pumpWidget(
        const _SwipeHarness(initial: 1, enabled: false),
      );
      await drag.up();
      await tester.pumpWidget(const _SwipeHarness(initial: 1));
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);

      // 左边缘右滑仍被守卫拦下，不受旧起手点影响。
      await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
      await tester.pump();
      expect(find.text('当前:真人'), findsOneWidget);
      expect(_feedback, findsNothing);
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('首个分类右滑只给边界反馈不切换', (tester) async {
      await tester.pumpWidget(const _SwipeHarness());
      await tester.dragFrom(const Offset(400, 300), const Offset(160, 0));
      await tester.pump();
      expect(find.text('当前:推荐'), findsOneWidget);
      expect(
        find.descendant(of: _feedback, matching: find.text('已是第一个分类')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('竖向 PageView 上下刷不受影响，横滑仍切分类', (tester) async {
      final pager = PageController();
      addTearDown(pager.dispose);
      await tester.pumpWidget(
        _SwipeHarness(
          child: PageView.builder(
            controller: pager,
            scrollDirection: Axis.vertical,
            itemCount: 3,
            itemBuilder: (_, index) => Center(child: Text('视频$index')),
          ),
        ),
      );
      await tester.dragFrom(const Offset(400, 400), const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(pager.page, 1);
      expect(_feedback, findsNothing);

      await tester.dragFrom(const Offset(400, 300), const Offset(-160, 0));
      await tester.pump();
      expect(
        find.descendant(of: _feedback, matching: find.text('真人')),
        findsOneWidget,
      );
      expect(pager.page, 1);
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('点按内部按钮不被横向手势吞', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _SwipeHarness(
          child: Center(
            child: ElevatedButton(
              onPressed: () => taps++,
              child: const Text('看全集'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('看全集'));
      await tester.pump();
      expect(taps, 1);
      expect(_feedback, findsNothing);
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('内部横向胶囊行横滚优先，不误切 tab', (tester) async {
      final rowScroll = ScrollController();
      addTearDown(rowScroll.dispose);
      await tester.pumpWidget(
        _SwipeHarness(
          child: Column(
            children: [
              SizedBox(
                height: 60,
                child: ListView.builder(
                  controller: rowScroll,
                  scrollDirection: Axis.horizontal,
                  itemCount: 12,
                  itemBuilder: (_, index) => SizedBox(
                    width: 100,
                    child: Center(child: Text('胶囊$index')),
                  ),
                ),
              ),
              const Expanded(child: ColoredBox(color: Colors.black12)),
            ],
          ),
        ),
      );
      await tester.dragFrom(const Offset(400, 30), const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(rowScroll.offset, greaterThan(0));
      expect(_feedback, findsNothing);

      // 胶囊行外横滑照常切 tab。
      await tester.dragFrom(const Offset(400, 400), const Offset(-160, 0));
      await tester.pump();
      expect(
        find.descendant(of: _feedback, matching: find.text('真人')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 800));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  group('胶囊行选中自动滚入', () {
    Widget rowApp(int selected) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            child: CapsuleScrollRow(
              selectedIndex: selected,
              spacing: 8,
              children: [
                for (var i = 0; i < 10; i++)
                  SizedBox(
                    width: 80,
                    height: 34,
                    child: Center(child: Text('胶囊$i')),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    testWidgets('首帧选中在屏外自动滚入，切换选中跟随', (tester) async {
      await tester.pumpWidget(rowApp(9));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      var rect = tester.getRect(find.text('胶囊9'));
      expect(rect.right, lessThanOrEqualTo(300));
      expect(rect.left, greaterThanOrEqualTo(0));

      await tester.pumpWidget(rowApp(0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      rect = tester.getRect(find.text('胶囊0'));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(300));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('选中已完整可见时不滚动', (tester) async {
      await tester.pumpWidget(rowApp(1));
      await tester.pump();
      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scroll.controller!.offset, 0);
      await tester.pumpWidget(rowApp(2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(scroll.controller!.offset, 0);
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('CategoryTabs 直达深分类首帧滚入选中胶囊', (tester) async {
      await tester.pumpWidget(
        AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: MaterialApp(
            home: Scaffold(
              body: CategoryTabs<String>(
                v3: true,
                options: [
                  for (var i = 0; i < 12; i++)
                    ChoiceOption('c$i', '分类名称$i'),
                ],
                selected: 'c11',
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final rect = tester.getRect(find.text('分类名称11'));
      expect(rect.right, lessThanOrEqualTo(800));
      expect(rect.left, greaterThanOrEqualTo(0));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  testWidgets('追剧页左右滑切状态 tab，左边缘与竖滑不误切', (tester) async {
    final store = await openStore();
    final entryFocus = FocusNode();
    addTearDown(entryFocus.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: FollowPage(
            store: store,
            entryFocus: entryFocus,
            onExitUp: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.dragFrom(const Offset(400, 420), const Offset(-160, 0));
    await tester.pump();
    expect(
      find.descendant(of: _feedback, matching: find.text('想看')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 800));

    await tester.dragFrom(const Offset(400, 420), const Offset(-160, 0));
    await tester.pump();
    expect(
      find.descendant(of: _feedback, matching: find.text('在看')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 800));

    // 左边缘右滑是系统返回区，不切回。
    await tester.dragFrom(const Offset(10, 420), const Offset(180, 0));
    await tester.pump();
    expect(_feedback, findsNothing);

    // 竖滑不切 tab。
    await tester.dragFrom(const Offset(400, 420), const Offset(0, -200));
    await tester.pump();
    expect(_feedback, findsNothing);
    await tester.pump(const Duration(milliseconds: 800));
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('发现页切分类回来恢复滚动位置（非分页模式）', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final repository = FakeRepository()
      ..recommended = [
        for (var i = 1; i <= 60; i++) drama('r$i', title: '推荐剧$i'),
      ];
    final store = await openStore();
    await store.setExploreBanner(false);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.window,
        child: MaterialApp(home: ExplorePage(store: store)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('推荐剧1'), findsOneWidget);

    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, -900),
    );
    await tester.pumpAndSettle();
    final scrolled = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .offset;
    expect(scrolled, greaterThan(300));

    await tester.tap(find.text('真人剧'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('推荐'));
    await tester.pumpAndSettle();

    final restored = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .offset;
    expect(restored, closeTo(scrolled, 1));
    await tester.pump(const Duration(milliseconds: 800));
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  group('PageViewEdgeGuard 左边缘守卫', () {
    testWidgets('边缘起手不翻页，边缘外照常滑切，竖滚与点按不吞', (tester) async {
      final pager = PageController(initialPage: 1);
      addTearDown(pager.dispose);
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageViewEdgeGuard(
              child: PageView.builder(
                controller: pager,
                itemCount: 3,
                itemBuilder: (_, index) => ListView(
                  children: [
                    SizedBox(
                      height: 200,
                      child: Center(child: Text('页$index')),
                    ),
                    ElevatedButton(
                      onPressed: () => taps++,
                      child: const Text('按钮'),
                    ),
                    for (var i = 0; i < 20; i++)
                      SizedBox(height: 60, child: Text('行$i')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(pager.page, 1);

      // 左边缘右滑（系统返回方向）不回上一页，左滑不进下一页。
      await tester.flingFrom(const Offset(10, 300), const Offset(500, 0), 1000);
      await tester.pumpAndSettle();
      expect(pager.page, 1);
      await tester.flingFrom(const Offset(10, 300), const Offset(-500, 0), 1000);
      await tester.pumpAndSettle();
      expect(pager.page, 1);

      // 边缘外起手照常滑切。
      await tester.flingFrom(const Offset(400, 300), const Offset(500, 0), 1000);
      await tester.pumpAndSettle();
      expect(pager.page, 0);
      await tester.flingFrom(const Offset(400, 300), const Offset(-500, 0), 1000);
      await tester.pumpAndSettle();
      expect(pager.page, 1);

      // 左边缘竖滚不被守卫吞：列表照常滚动。
      final before = tester.getRect(find.text('按钮').hitTestable()).top;
      await tester.dragFrom(const Offset(10, 400), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('按钮').hitTestable()).top,
        lessThan(before),
      );
      expect(pager.page, 1);

      // 点按不被吞。
      await tester.tap(find.text('按钮').hitTestable());
      await tester.pump();
      expect(taps, 1);
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );

    testWidgets('胶囊换批 revealToken 变化时选中被挤出也滚入', (tester) async {
      Widget app(double chipWidth, Object token) => MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: CapsuleScrollRow(
                selectedIndex: 2,
                revealToken: token,
                spacing: 8,
                children: [
                  for (var i = 0; i < 6; i++)
                    SizedBox(
                      width: chipWidth,
                      height: 34,
                      child: Center(child: Text('胶囊$i')),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      // 窄胶囊时选中完整可见，不滚。
      await tester.pumpWidget(app(60, 'a'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      var rect = tester.getRect(find.text('胶囊2'));
      expect(rect.right, lessThanOrEqualTo(300));
      // 换批后胶囊变宽（切组/切源标签变长），选中下标与
      // 数量不变但被挤出屏外：token 变化触发滚入校正。
      await tester.pumpWidget(app(140, 'b'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      rect = tester.getRect(find.text('胶囊2'));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(300));
    },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });
}
