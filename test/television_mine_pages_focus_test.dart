import 'package:duanju_app/listen/listen_page.dart';
import 'package:duanju_app/remote/remote_page.dart';
import 'package:duanju_app/reserve/reservation_book.dart';
import 'package:duanju_app/reserve/reserve_page.dart';
import 'package:duanju_app/stats/watch_stats_page.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 我的页四子页（听剧/预约/观看统计/手机遥控）TV 六键闭环：
/// 进页首焦、逐格移动、行尾钮左右可达、空态落点、统计纯
/// 展示段滚到底。手机形态不自动聚焦（不动口径）。
Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pump(tester);
}

FocusNode? get _primary => FocusManager.instance.primaryFocus;

bool get _hasRealFocus => _primary != null && _primary is! FocusScopeNode;

Rect _primaryRect() {
  final box = _primary!.context!.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

bool _primaryIn<T extends Widget>() =>
    _primary?.context?.findAncestorWidgetOfExactType<T>() != null;

String? get _primaryTooltip =>
    _primary?.context?.findAncestorWidgetOfExactType<IconButton>()?.tooltip;

Future<void> _open(
  WidgetTester tester,
  Widget page, {
  FormFactor formFactor = FormFactor.television,
  Size size = const Size(1280, 720),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      repository: FakeRepository(),
      formFactor: formFactor,
      child: MaterialApp(theme: ThemeData.dark(), home: page),
    ),
  );
  await _pump(tester);
  await _pump(tester);
}

void main() {
  testWidgets('听剧 TV：首焦第一行，上下逐格；空态有落点', (tester) async {
    final store = await openStore();
    for (var i = 1; i <= 3; i++) {
      await store.saveWatch(watching(drama('l$i', title: '听剧第$i部')));
    }
    await _open(tester, ListenPage(store: store));
    expect(_hasRealFocus, isTrue, reason: '进页首焦不掉 scope');
    // 首焦行在三行标题之一上（同时间记录排序不作断言）。
    expect(
      [
        for (var i = 1; i <= 3; i++)
          _primaryRect().contains(tester.getCenter(find.text('听剧第$i部'))),
      ].where((hit) => hit).length,
      1,
      reason: '首焦落听剧行',
    );
    final first = _primary;
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primary, isNot(first), reason: '下键逐格');
    final second = _primary;
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primary, isNot(second));
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_primary, second, reason: '上键回上一行');

    final empty = await openStore();
    await _open(tester, ListenPage(store: empty));
    expect(find.text('先看一部剧，这里就能接着听。'), findsOneWidget);
    expect(_hasRealFocus, isTrue, reason: '空态落点不掉 scope');
    final landing = _primary;
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primary, landing, reason: '空态下键停住不乱跳');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('听剧手机形态不自动聚焦（手机不动）', (tester) async {
    final store = await openStore();
    await store.saveWatch(watching(drama('p1', title: '手机听剧')));
    await _open(
      tester,
      ListenPage(store: store),
      formFactor: FormFactor.phone,
      size: const Size(400, 800),
    );
    expect(_hasRealFocus, isFalse, reason: '手机进页不抢焦点');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('预约 TV：首焦已预约行，右键逐格到行尾钮，下键到预约钮', (tester) async {
    final store = await openStore();
    final reserved = drama('r1', title: '已预约的剧');
    await ReservationBook(
      store.preferences,
      profileId: store.profile.id,
    ).reserve(reserved);
    await store.toggleFavorite(drama('r2', title: '候选的剧'));
    await _open(tester, ReservePage(store: store));
    expect(_hasRealFocus, isTrue, reason: '进页首焦');
    expect(
      _primaryRect().contains(tester.getCenter(find.text('已预约的剧'))),
      isTrue,
      reason: '首焦落已预约行',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_primaryTooltip, '备注与预计日期', reason: '右键到行尾备注钮');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_primaryTooltip, '取消预约', reason: '再右到取消钮');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_primaryTooltip, '备注与预计日期', reason: '左键回备注钮');
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_primaryTooltip, isNull, reason: '再左回行主体');
    expect(_hasRealFocus, isTrue);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    // FilledButton.tonalIcon 运行时是子类，精确类型祖先查不到，
    // 用落点矩形含候选行「预约」钮文字中心断言。
    expect(
      _primaryRect().contains(tester.getCenter(find.text('预约').last)),
      isTrue,
      reason: '下键到候选预约钮',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('预约 TV：取消预约后焦点落回本页不掉 scope', (tester) async {
    final store = await openStore();
    await ReservationBook(
      store.preferences,
      profileId: store.profile.id,
    ).reserve(drama('c1', title: '要取消的剧'));
    await store.toggleFavorite(drama('c2', title: '候选的剧'));
    await _open(tester, ReservePage(store: store));
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_primaryTooltip, '取消预约');
    await _key(tester, LogicalKeyboardKey.enter);
    await _pump(tester);
    expect(find.text('要取消的剧'), findsNothing, reason: '已取消移出已预约');
    expect(_hasRealFocus, isTrue, reason: '取消后还焦本页，六键不中断');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('预约 TV 空态：无预约无候选时空态卡落点', (tester) async {
    final store = await openStore();
    await _open(tester, ReservePage(store: store));
    expect(find.text('还没有预约，从下面挑一部等下一季吧。'), findsOneWidget);
    expect(_hasRealFocus, isTrue, reason: '空态落点不掉 scope');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('观看统计 TV：首焦周期分段，左右切段，下键逐段滚到底', (tester) async {
    final store = await openStore();
    await store.saveWatch(watching(drama('s1', title: '常看的剧')));
    await _open(tester, WatchStatsPage(store: store));
    expect(_hasRealFocus, isTrue, reason: '进页首焦');
    expect(
      _primaryRect().contains(tester.getCenter(find.text('本周'))),
      isTrue,
      reason: '首焦落当前周期分段',
    );
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      _primaryRect().contains(tester.getCenter(find.text('本月'))),
      isTrue,
      reason: '右键切到本月分段',
    );
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(
      _primaryRect().contains(tester.getCenter(find.text('本周'))),
      isTrue,
      reason: '左键回本周分段',
    );
    // 纯展示段逐段落焦滚动：注脚滚入视口即到底，全程不掉 scope。
    final footnote = find.textContaining('总时长按观看进度估算');
    var reachedBottom = false;
    for (var i = 0; i < 16 && !reachedBottom; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasRealFocus, isTrue, reason: '第 ${i + 1} 下焦点不掉 scope');
      reachedBottom = tester.getRect(footnote).bottom <= 720;
    }
    expect(reachedBottom, isTrue, reason: '下键能滚到底看注脚');
    expect(find.text('活跃时段'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('手机遥控 TV：首焦接收开关；非管理员空态有落点', (tester) async {
    final store = await openStore();
    await _open(tester, RemotePage(store: store));
    expect(_hasRealFocus, isTrue, reason: '进页首焦');
    expect(_primaryIn<Switch>(), isTrue, reason: '首焦落接收开关');
    final switchFocus = _primary;
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasRealFocus, isTrue, reason: '接收关闭时下键不掉 scope');
    expect(_primary, switchFocus, reason: '无下项时停住不乱跳');

    final viewer = await openStore(viewerPreferences);
    await _open(tester, RemotePage(store: viewer));
    expect(find.textContaining('当前用户不是管理员'), findsOneWidget);
    expect(_hasRealFocus, isTrue, reason: '非管理员空态落点不掉 scope');
    expect(_primaryIn<Switch>(), isFalse, reason: '禁用开关不落焦');
  }, timeout: const Timeout(Duration(seconds: 90)));
}
