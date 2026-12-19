import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/pump_until.dart';

void main() {
  testWidgets('方向键落最近控件：分类行右键依次走相邻胶囊，不跳搜索框', (tester) async {
    final nodes = <String, FocusNode>{};
    FocusNode node(String name) =>
        nodes.putIfAbsent(name, () => FocusNode(debugLabel: name));
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });

    Widget target(String name, double width, double height) => Focus(
      focusNode: node(name),
      child: SizedBox(width: width, height: height, child: Text(name)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FocusTraversalGroup(
            policy: NearestTraversalPolicy(),
            child: Stack(
              children: [
                // 顶栏宽搜索框：默认方向算法会抢走分类行右键。
                Positioned(left: 400, top: 20, child: target('搜索', 500, 48)),
                Positioned(
                  left: 120,
                  top: 100,
                  child: Row(
                    children: [
                      target('推荐', 80, 36),
                      const SizedBox(width: 10),
                      target('全部', 80, 36),
                      const SizedBox(width: 10),
                      target('推荐榜', 90, 36),
                    ],
                  ),
                ),
                Positioned(left: 120, top: 200, child: target('海报', 160, 220)),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    node('推荐').requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(node('全部').hasPrimaryFocus, isTrue, reason: '右键应到相邻的全部');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(node('推荐榜').hasPrimaryFocus, isTrue, reason: '再右键到推荐榜');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(node('全部').hasPrimaryFocus, isTrue, reason: '左键回全部');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(node('海报').hasPrimaryFocus, isTrue, reason: '下键到正下方海报');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(
      node('推荐').hasPrimaryFocus || node('全部').hasPrimaryFocus,
      isTrue,
      reason: '上键回分类行最近胶囊，不跳搜索框',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('显式段内方向键停住，不回落几何最近邻乱跳', (tester) async {
    final a = FocusNode(debugLabel: 'a');
    final b = FocusNode(debugLabel: 'b');
    addTearDown(() {
      a.dispose();
      b.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FocusTraversalGroup(
            policy: NearestTraversalPolicy(),
            child: ExplicitFocusScope(
              child: Row(
                children: [
                  Focus(
                    focusNode: a,
                    child: const SizedBox(width: 80, height: 40, child: Text('A')),
                  ),
                  Focus(
                    focusNode: b,
                    child: const SizedBox(width: 80, height: 40, child: Text('B')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    a.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(a.hasPrimaryFocus, isTrue, reason: '显式段表外停住，不几何跳到 B');
    expect(b.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('显式段边缘吞键：上层默认遍历也移不走焦点', (tester) async {
    final a = FocusNode(debugLabel: 'a');
    final outside = FocusNode(debugLabel: 'outside');
    addTearDown(() {
      a.dispose();
      outside.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          // 外层默认 ReadingOrder 遍历：策略 return false 时按键
          // 冒泡到这里本可把焦点移出段表，吞键层应 handled 停住。
          body: FocusTraversalGroup(
            child: Row(
              children: [
                ExplicitFocusScope(
                  child: Focus(
                    focusNode: a,
                    child: const SizedBox(
                      width: 80,
                      height: 40,
                      child: Text('A'),
                    ),
                  ),
                ),
                Focus(
                  focusNode: outside,
                  child: const SizedBox(
                    width: 80,
                    height: 40,
                    child: Text('OUT'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    a.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(a.hasPrimaryFocus, isTrue, reason: '段表外停住，不冒泡到上层遍历');
    expect(outside.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('focusSync 裁边小半不滚、出界过半才滚', (tester) async {
    Future<double> offsetAfter(double spacer) async {
      final target = FocusNode(debugLabel: 'clip-target');
      final controller = ScrollController();
      addTearDown(() {
        target.dispose();
        controller.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: controller,
              child: Column(
                children: [
                  SizedBox(height: spacer),
                  Focus(
                    focusNode: target,
                    child: const SizedBox(height: 60, child: Text('卡')),
                  ),
                  const SizedBox(height: 400),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      focusSync(target);
      await tester.pump();
      await tester.pump();
      expect(target.hasPrimaryFocus, isTrue);
      return controller.offset;
    }

    // 视口 600 高：目标 560..620，出界 20 < 半高 30，不滚。
    expect(await offsetAfter(560), 0, reason: '裁边小半不动，避免重建 detach');
    // 目标 590..650，出界 50 > 半高 30，滚带入视口。
    expect(await offsetAfter(590), greaterThan(0), reason: '出界过半才滚');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('focusFirstInContent 落内容区首项、排除壳层钮', (tester) async {
    final nav = FocusNode(debugLabel: 'nav');
    final first = FocusNode(debugLabel: 'content-first');
    final second = FocusNode(debugLabel: 'content-second');
    addTearDown(() {
      nav.dispose();
      first.dispose();
      second.dispose();
    });
    late BuildContext contentContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Focus(
                focusNode: nav,
                child: const SizedBox(width: 80, height: 40, child: Text('顶栏')),
              ),
              Builder(
                builder: (context) {
                  contentContext = context;
                  return Column(
                    children: [
                      Focus(
                        focusNode: second,
                        child: const SizedBox(
                          width: 80,
                          height: 40,
                          child: Text('第二行'),
                        ),
                      ),
                      Focus(
                        focusNode: first,
                        child: const SizedBox(
                          width: 80,
                          height: 40,
                          child: Text('第一行'),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    // 视觉顺序 second 在上、first 在下：首项应是靠上的 second，
    // 且子树外的 nav 不参与。
    expect(focusFirstInContent(contentContext, exclude: {nav}), isTrue);
    await tester.pump();
    expect(second.hasPrimaryFocus, isTrue, reason: '超时落内容区首项不停顶栏');
    expect(nav.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('revealFocus 目标已在视口内同步落焦，连按逐格走', (tester) async {
    final a = FocusNode(debugLabel: 'sync-a');
    final b = FocusNode(debugLabel: 'sync-b');
    final c = FocusNode(debugLabel: 'sync-c');
    addTearDown(() {
      a.dispose();
      b.dispose();
      c.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final node in [a, b, c])
                Focus(
                  focusNode: node,
                  child: const SizedBox(width: 80, height: 40),
                ),
            ],
          ),
        ),
      ),
    );
    a.requestFocus();
    await tester.pump();
    // 不 pump 就连发两次：同步落焦时第二次读到的已是 b，
    // 不会五次下键都算同一格。
    revealFocus(b);
    expect(intendedFocusNode(), same(b), reason: '连按读意图落点');
    revealFocus(c);
    expect(intendedFocusNode(), same(c));
    await tester.pump();
    expect(c.hasPrimaryFocus, isTrue);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('revealFocus 先滚下一帧落焦，滚动重建不把焦点打回上一格', (
    tester,
  ) async {
    final category = FocusNode(debugLabel: 'home-category-');
    final title = FocusNode(debugLabel: 'home-rail-title-');
    addTearDown(() {
      category.dispose();
      title.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
              Focus(
                focusNode: category,
                child: const SizedBox(height: 60, child: Text('全部')),
              ),
              const SizedBox(height: 900),
                Focus(
                  focusNode: title,
                  child: const SizedBox(height: 60, child: Text('为你推荐')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    category.requestFocus();
    await tester.pump();
    revealFocus(title);
    await pumpUntil(
      tester,
      () => title.hasPrimaryFocus,
      reason: '先滚后下一帧落焦，不回落分类胶囊',
    );
    expect(category.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('ensureFocus 目标未构建时先滚再落焦', (tester) async {
    final target = FocusNode(debugLabel: 'late-target');
    addTearDown(target.dispose);
    var shown = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return shown
                  ? Focus(
                      focusNode: target,
                      child: const SizedBox(width: 80, height: 40),
                    )
                  : const SizedBox(width: 80, height: 40);
            },
          ),
        ),
      ),
    );
    ensureFocus(
      target,
      scrollIntoView: () => rebuild(() => shown = true),
    );
    await pumpUntil(
      tester,
      () => target.hasPrimaryFocus,
      reason: '滚入构建后下一帧落焦',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('ensureFocus 新请求作废旧链，不抢回上一格', (tester) async {
    final stale = FocusNode(debugLabel: 'stale-target');
    final fresh = FocusNode(debugLabel: 'fresh-target');
    addTearDown(() {
      stale.dispose();
      fresh.dispose();
    });
    var showStale = false;
    var showFresh = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Row(
                children: [
                  if (showStale)
                    Focus(
                      key: const ValueKey('stale'),
                      focusNode: stale,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                  if (showFresh)
                    Focus(
                      key: const ValueKey('fresh'),
                      focusNode: fresh,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    // 旧链先发起（目标未构建），新链随后发起并先构建：
    // 旧目标之后才构建出来，也不能把焦点抢回去。
    ensureFocus(stale, scrollIntoView: () {});
    ensureFocus(
      fresh,
      scrollIntoView: () => rebuild(() => showFresh = true),
    );
    await pumpUntil(tester, () => fresh.hasPrimaryFocus);
    rebuild(() => showStale = true);
    // 否定断言：给旧链留足帧数，确认它始终不抢焦。
    await pumpFrames(tester, 20);
    expect(fresh.hasPrimaryFocus, isTrue, reason: '旧链已作废，不抢焦');
    expect(stale.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('revealFocus 延迟期间目标被移出树时回 fallback', (tester) async {
    final entry = FocusNode(debugLabel: 'entry');
    final target = FocusNode(debugLabel: 'gone-target');
    final other = FocusNode(debugLabel: 'other');
    addTearDown(() {
      entry.dispose();
      target.dispose();
      other.dispose();
    });
    var showTarget = true;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Row(
                children: [
                  Focus(
                    focusNode: entry,
                    child: const SizedBox(width: 80, height: 40),
                  ),
                  if (showTarget)
                    Focus(
                      focusNode: target,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                  Focus(
                    focusNode: other,
                    child: const SizedBox(width: 80, height: 40),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    // 焦点先停在无关节点上：entry 全程持焦的话 fallback
    // 删掉用例也照样过，等于没测到新逻辑。
    other.requestFocus();
    await tester.pump();
    expect(other.hasPrimaryFocus, isTrue);
    revealFocus(target, fallback: () => revealFocus(entry));
    // 落焦延后一帧期间目标被重建移出树：不能停在路由 scope。
    rebuild(() => showTarget = false);
    await pumpUntil(
      tester,
      () => entry.hasPrimaryFocus && !target.hasPrimaryFocus,
      reason: '落焦失败回本段 entry',
    );
    // 再泵足帧数，确认延迟链没有把焦点打到 scope
    // 或已移除的目标上。
    await pumpFrames(tester, 20);
    expect(entry.hasPrimaryFocus, isTrue, reason: '落焦失败回本段 entry');
    expect(target.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('壳层 token 恢复不被页面级请求作废，页面先抢焦也能抢回', (
    tester,
  ) async {
    final shell = FocusNode(debugLabel: 'shell-entry');
    final page = FocusNode(debugLabel: 'page-target');
    addTearDown(() {
      shell.dispose();
      page.dispose();
    });
    final shellToken = FocusChainToken();
    var shown = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Row(
                children: [
                  if (shown)
                    Focus(
                      focusNode: shell,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                  Focus(
                    focusNode: page,
                    child: const SizedBox(width: 80, height: 40),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    ensureFocus(shell, token: shellToken, scrollIntoView: () {});
    // 页面级新请求只作废页面链，不能让壳层恢复静默返回；
    // 页面节点真实构建并先抢到焦点，壳层目标构建后仍抢回。
    revealFocus(page);
    await pumpUntil(
      tester,
      () => page.hasPrimaryFocus,
      reason: '页面先抢焦',
    );
    rebuild(() => shown = true);
    await pumpUntil(
      tester,
      () => shell.hasPrimaryFocus,
      reason: '独立 token 链仍落焦',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('壳层两条恢复链 token 分开，互不作废', (tester) async {
    final sidebar = FocusNode(debugLabel: 'sidebar-entry');
    final header = FocusNode(debugLabel: 'header-entry');
    addTearDown(() {
      sidebar.dispose();
      header.dispose();
    });
    final sidebarToken = FocusChainToken();
    final headerToken = FocusChainToken();
    var showSidebar = false;
    var showHeader = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Row(
                children: [
                  if (showSidebar)
                    Focus(
                      focusNode: sidebar,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                  if (showHeader)
                    Focus(
                      focusNode: header,
                      child: const SizedBox(width: 80, height: 40),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    // 两条链先后发起：后发的顶栏链不能作废先发的侧栏链
    // （此前共用一个全局独立计数器正是这个坑）。
    ensureFocus(sidebar, token: sidebarToken, scrollIntoView: () {});
    ensureFocus(header, token: headerToken, scrollIntoView: () {});
    rebuild(() => showSidebar = true);
    await pumpUntil(
      tester,
      () => sidebar.hasPrimaryFocus,
      reason: '侧栏链未被顶栏链作废',
    );
    rebuild(() => showHeader = true);
    await pumpUntil(
      tester,
      () => header.hasPrimaryFocus,
      reason: '顶栏链随后也落焦',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('几何遍历同步落焦，连续按键不互相作废', (tester) async {
    final nodes = [
      for (var i = 0; i < 3; i++) FocusNode(debugLabel: 'capsule-$i'),
    ];
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FocusTraversalGroup(
            policy: NearestTraversalPolicy(),
            child: Row(
              children: [
                for (final node in nodes)
                  Focus(
                    focusNode: node,
                    child: const SizedBox(width: 80, height: 40),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    nodes[0].requestFocus();
    await tester.pump();
    // 不等帧连按两次右键：同步落焦时第二下已站在第二格，
    // 应落到第三格；延迟链代际作废时只会落到第二格。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(nodes[2].hasPrimaryFocus, isTrue, reason: '连按两下走两格');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('追剧历史设置页方向键在本页逐格走，左边缘交外层', (tester) async {
    final nodes = [
      for (var i = 0; i < 4; i++) FocusNode(debugLabel: 'page-$i'),
    ];
    final outside = FocusNode(debugLabel: 'sidebar');
    addTearDown(() {
      for (final node in [...nodes, outside]) {
        node.dispose();
      }
    });
    var leftEdge = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Focus(
                focusNode: outside,
                child: const SizedBox(width: 60, height: 40),
              ),
              Expanded(
                child: Builder(
                  builder: (context) => Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => remotePageKey(
                      context,
                      event,
                      onLeftEdge: () => leftEdge++,
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            for (final node in nodes.take(2))
                              Focus(
                                focusNode: node,
                                child: const SizedBox(width: 80, height: 40),
                              ),
                          ],
                        ),
                        Row(
                          children: [
                            for (final node in nodes.skip(2))
                              Focus(
                                focusNode: node,
                                child: const SizedBox(width: 80, height: 40),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    nodes[0].requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(nodes[2].hasPrimaryFocus, isTrue, reason: '下键到下一行同列');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(nodes[3].hasPrimaryFocus, isTrue, reason: '右键到相邻格');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(nodes[1].hasPrimaryFocus, isTrue, reason: '上键回上一行');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(nodes[0].hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(leftEdge, 1, reason: '左边缘交外层回侧栏，不串到侧栏节点');
    expect(outside.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('设置详情下键跨卡片间隔：下一项刚出屏底仍落焦并滚入', (tester) async {
    final first = FocusNode(debugLabel: 'detail-first');
    final next = FocusNode(debugLabel: 'detail-next');
    addTearDown(() {
      first.dispose();
      next.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Focus(
                      focusNode: first,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    // 下一项顶部在 640，屏高 600 刚出屏底，
                    // 隔着卡片间距/小节标题的真实场景。
                    const SizedBox(height: 600),
                    Focus(
                      focusNode: next,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    const SizedBox(height: 400),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await pumpUntil(tester, () => next.hasPrimaryFocus);
    expect(next.hasPrimaryFocus, isTrue, reason: '屏外下一项不被过滤卡死');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('设置详情下键无候选先滚再找，不停住吞键', (tester) async {
    final first = FocusNode(debugLabel: 'detail-first-far');
    final next = FocusNode(debugLabel: 'detail-next-far');
    addTearDown(() {
      first.dispose();
      next.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Focus(
                      focusNode: first,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    // 下一项在 940，超出放宽候选范围，必须
                    // 先滚大半屏、下一帧再找。
                    const SizedBox(height: 900),
                    Focus(
                      focusNode: next,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    const SizedBox(height: 400),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await pumpUntil(tester, () => next.hasPrimaryFocus);
    expect(next.hasPrimaryFocus, isTrue, reason: '先滚再找落到远处下一项');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('先滚再找多段：2400 间隔远项一段够不着也能到达', (tester) async {
    final first = FocusNode(debugLabel: 'scroll-multi-first');
    final far = FocusNode(debugLabel: 'scroll-multi-far');
    final scroll = ScrollController();
    addTearDown(() {
      first.dispose();
      far.dispose();
      scroll.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Focus(
                      focusNode: first,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    // 下一项在 2440：一段大半屏（450）+放宽
                    // 候选（240）远远够不着，必须同代际连滚
                    // 几段才进候选范围。此前一段失败就滚回，
                    // 远项永远够不到。
                    const SizedBox(height: 2400),
                    Focus(
                      focusNode: far,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    const SizedBox(height: 400),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await pumpUntil(
      tester,
      () => far.hasPrimaryFocus,
      maxFrames: 30,
      reason: '多段先滚再找到达远项',
    );
    expect(first.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('末项下键无候选：多段滚到底仍无候选，当前焦点滚回视口', (tester) async {
    final first = FocusNode(debugLabel: 'scroll-back-first');
    final scroll = ScrollController();
    addTearDown(() {
      first.dispose();
      scroll.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Focus(
                      focusNode: first,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    // 末项之后只有纯展示长段：多段滚到底也
                    // 找不到候选，焦点必须被滚回视口，环不
                    // 留屏外。
                    const SizedBox(height: 2400),
                    const SizedBox(height: 400),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    // 给多段滚动+到底滚回留足帧数（否定/终态断言）。
    await pumpFrames(tester, 30);
    expect(first.hasPrimaryFocus, isTrue, reason: '无候选焦点不乱跳');
    expect(scroll.offset, lessThan(1), reason: '当前焦点已滚回视口顶');
    final box = first.context!.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    expect(rect.top, greaterThanOrEqualTo(0), reason: '焦点环在屏内');
    expect(rect.bottom, lessThanOrEqualTo(600));
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('先滚再找途中焦点移走：旧链不抢回也不继续滚', (tester) async {
    final other = FocusNode(debugLabel: 'scroll-moved-other');
    final first = FocusNode(debugLabel: 'scroll-moved-first');
    final far = FocusNode(debugLabel: 'scroll-moved-far');
    addTearDown(() {
      other.dispose();
      first.dispose();
      far.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Focus(
                      focusNode: other,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    Focus(
                      focusNode: first,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    const SizedBox(height: 2400),
                    Focus(
                      focusNode: far,
                      child: const SizedBox(width: 200, height: 40),
                    ),
                    const SizedBox(height: 400),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    first.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    // 多段链在途时用户/新链把焦点移走：旧链下一帧必须
    // 放弃，不能把焦点抢到远项。
    other.requestFocus();
    await pumpFrames(tester, 30);
    expect(other.hasPrimaryFocus, isTrue, reason: '焦点移走旧链不抢');
    expect(far.hasPrimaryFocus, isFalse);
    expect(first.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('设置详情候选收窄详情区，右键不横跳分组列', (tester) async {
    final group = FocusNode(debugLabel: 'settings-group');
    final detailA = FocusNode(debugLabel: 'detail-a');
    final detailB = FocusNode(debugLabel: 'detail-b');
    addTearDown(() {
      group.dispose();
      detailA.dispose();
      detailB.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Focus(
                focusNode: group,
                child: const SizedBox(width: 200, height: 40),
              ),
              Expanded(
                child: Builder(
                  // 与设置页一致：remotePageKey 只传详情区
                  // context，候选不含左侧分组列。
                  builder: (context) => Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => remotePageKey(context, event),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Focus(
                              focusNode: detailA,
                              child: const SizedBox(width: 80, height: 40),
                            ),
                            const SizedBox(width: 10),
                            Focus(
                              focusNode: detailB,
                              child: const SizedBox(width: 80, height: 40),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    detailA.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(detailB.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(detailA.hasPrimaryFocus, isTrue, reason: '左键回详情首项不串分组');
    expect(group.hasPrimaryFocus, isFalse);
  }, timeout: const Timeout(Duration(seconds: 90)));
}
