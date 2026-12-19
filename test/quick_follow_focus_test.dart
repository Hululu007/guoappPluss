import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:duanju_app/ui/widgets/follow_button.dart';
import 'package:duanju_app/ui/widgets/source_switch_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 与 app 全局口径一致：select/空格/回车都映射 ActivateIntent，
/// 验证追剧钮不双触发、卡 OK 仍进详情。
Widget _app(Widget child, {FormFactor formFactor = FormFactor.television}) =>
    AppScope(
      repository: FakeRepository(),
      formFactor: formFactor,
      child: MaterialApp(
        home: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
                ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
                ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
                ActivateIntent(),
          },
          child: Scaffold(body: child),
        ),
      ),
    );

class _GridHost extends StatefulWidget {
  const _GridHost({required this.firstFocus, this.withFollow = true});
  final FocusNode firstFocus;
  final bool withFollow;

  @override
  State<_GridHost> createState() => _GridHostState();
}

class _GridHostState extends State<_GridHost> {
  final items = [for (var i = 0; i < 21; i++) drama('q$i', title: '剧$i')];
  final followed = <String>{};
  final opened = <String>[];
  final toggled = <String>[];

  void _toggle(Drama item) => setState(() {
    toggled.add(item.id);
    followed.contains(item.id)
        ? followed.remove(item.id)
        : followed.add(item.id);
  });

  @override
  Widget build(BuildContext context) => CustomScrollView(
    slivers: [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(58, 16, 58, 0),
        sliver: DramaSliverGrid(
          items: items,
          firstFocusNode: widget.firstFocus,
          autofocus: true,
          onOpen: (item) => opened.add(item.id),
          onMore: _toggle,
          followedOf: widget.withFollow
              ? (item) => followed.contains(item.id)
              : null,
        ),
      ),
    ],
  );
}

Future<_GridHostState> _pumpGrid(
  WidgetTester tester,
  FocusNode firstFocus, {
  bool withFollow = true,
}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _app(_GridHost(firstFocus: firstFocus, withFollow: withFollow)),
  );
  await tester.pump();
  return tester.state(find.byType(_GridHost));
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

String? get _primaryLabel => FocusManager.instance.primaryFocus?.debugLabel;

void main() {
  testWidgets('TV 网格：卡下键进追剧钮，空格/回车/select 切换不进详情', (tester) async {
    final first = FocusNode(debugLabel: 'test-first');
    addTearDown(first.dispose);
    final host = await _pumpGrid(tester, first);
    expect(first.hasPrimaryFocus, isTrue);
    // 聚焦卡胶囊显形，其余卡常驻挂载但透明。
    expect(find.byType(FollowCapsuleButton), findsWidgets);
    expect(find.text('加入追剧'), findsWidgets);

    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryLabel, 'poster-follow');
    expect(first.hasPrimaryFocus, isFalse);
    expect(first.hasFocus, isTrue, reason: '钮是卡后代，卡高亮保持');

    await _key(tester, LogicalKeyboardKey.space);
    expect(host.toggled, ['hongguo:q0']);
    expect(host.opened, isEmpty);
    expect(_primaryLabel, 'poster-follow', reason: '切换后不丢焦');
    expect(find.text('已追剧'), findsOneWidget);

    await _key(tester, LogicalKeyboardKey.enter);
    expect(host.toggled, ['hongguo:q0', 'hongguo:q0']);
    expect(host.opened, isEmpty);
    expect(find.text('已追剧'), findsNothing);

    await _key(tester, LogicalKeyboardKey.select);
    expect(host.toggled.length, 3);
    expect(host.opened, isEmpty);
    expect(find.text('已追剧'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('TV 网格：钮上/左回卡，钮下/右走栅格，卡 OK 进详情', (tester) async {
    final first = FocusNode(debugLabel: 'test-first');
    addTearDown(first.dispose);
    final host = await _pumpGrid(tester, first);
    final columns = dramaGridLayoutFor(FormFactor.television, 1280 - 116).$1;

    // 下进钮，上回卡。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryLabel, 'poster-follow');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(first.hasPrimaryFocus, isTrue);

    // 下进钮，左回卡。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(first.hasPrimaryFocus, isTrue);

    // 下进钮，再下走栅格同列下一行卡（不进下一行钮）。
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryLabel, 'grid-tile-hongguo:q$columns');

    // 回首卡：下进钮，右走栅格下一格卡。
    first.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_primaryLabel, 'grid-tile-hongguo:q1');

    // 卡 OK 进详情不动，菜单键快速追剧保留。
    first.requestFocus();
    await tester.pump();
    await _key(tester, LogicalKeyboardKey.select);
    expect(host.opened, ['hongguo:q0']);
    expect(host.toggled, isEmpty);
    await _key(tester, LogicalKeyboardKey.contextMenu);
    expect(host.toggled, ['hongguo:q0']);
    expect(host.opened, ['hongguo:q0']);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('未 opt-in 时无胶囊，下键直走栅格下一行', (tester) async {
    final first = FocusNode(debugLabel: 'test-first');
    addTearDown(first.dispose);
    await _pumpGrid(tester, first, withFollow: false);
    expect(find.byType(FollowCapsuleButton), findsNothing);
    final columns = dramaGridLayoutFor(FormFactor.television, 1280 - 116).$1;
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryLabel, 'grid-tile-hongguo:q$columns');
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('手机/PC 不渲染胶囊，长按快速追剧保留', (tester) async {
    for (final form in [FormFactor.phone, FormFactor.window]) {
      var toggled = 0;
      var opened = 0;
      await tester.pumpWidget(
        _app(
          Center(
            child: SizedBox(
              width: 150,
              child: DramaTile(
                drama: drama('m1', title: '手机剧'),
                followed: false,
                onFollow: () => toggled++,
                onMore: () => toggled++,
                onTap: () => opened++,
              ),
            ),
          ),
          formFactor: form,
        ),
      );
      await tester.pump();
      expect(find.byType(FollowCapsuleButton), findsNothing, reason: '$form');
      expect(find.text('加入追剧'), findsNothing, reason: '$form');
      await tester.longPress(find.byType(DramaTile));
      await tester.pump();
      expect(toggled, 1, reason: '$form 长按');
      expect(opened, 0, reason: '$form 长按不进详情');
    }
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('行尾钮六键可达：右进钮 OK 切换不进详情，左回行，下走下一行', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final followed = <String>{};
    final opened = <String>[];
    late StateSetter rebuild;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) => remotePageKey(context, event),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(58, 16, 58, 0),
                children: [
                  for (var i = 0; i < 3; i++)
                    AggregateDramaTile(
                      drama: drama('a$i', title: '聚搜剧$i'),
                      autofocus: i == 0,
                      followed: followed.contains('hongguo:a$i'),
                      onFollow: () => rebuild(() {
                        final id = 'hongguo:a$i';
                        followed.contains(id)
                            ? followed.remove(id)
                            : followed.add(id);
                      }),
                      onTap: () => opened.add('hongguo:a$i'),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(FollowCapsuleButton), findsNWidgets(3));
    expect(_primaryLabel, 'aggregate-row');

    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<FollowCapsuleButton>(),
      isNotNull,
      reason: '右键落行尾钮',
    );

    await _key(tester, LogicalKeyboardKey.select);
    expect(followed, {'hongguo:a0'});
    expect(opened, isEmpty);
    expect(find.text('已追剧'), findsOneWidget);

    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_primaryLabel, 'aggregate-row', reason: '左键回行');

    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_primaryLabel, 'aggregate-row', reason: '下键走下一行');
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.space);
    expect(followed, {'hongguo:a0', 'hongguo:a1'});
    expect(opened, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('行尾钮手机不渲染，播放图标不变', (tester) async {
    await tester.pumpWidget(
      _app(
        AggregateDramaTile(
          drama: drama('p1', title: '手机行'),
          followed: false,
          onFollow: () {},
          onTap: () {},
        ),
        formFactor: FormFactor.phone,
      ),
    );
    await tester.pump();
    expect(find.byType(FollowCapsuleButton), findsNothing);
    expect(find.byIcon(Icons.play_circle_outline_rounded), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
