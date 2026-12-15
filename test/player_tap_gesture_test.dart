import 'package:duanju_app/ui/player/player_tap_gesture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 模拟播放面：单击显隐菜单、中心按钮暂停/继续、双击中间暂停。
class _Harness extends StatefulWidget {
  const _Harness({this.panelOpen = false, this.innerButton = false});
  final bool panelOpen;

  /// 刷一刷结构：中心按钮在单击判定器的子树里。
  final bool innerButton;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool playing = true;
  bool chrome = true;
  bool holding = false;
  bool panel = false;
  int doubleTaps = 0;

  @override
  void initState() {
    super.initState();
    panel = widget.panelOpen;
  }

  void _toggle() => setState(() => playing = !playing);

  Widget _center() => Center(
    child: PlayerCenterPlayButton(
      key: const ValueKey('center-play'),
      paused: !playing,
      onPressed: _toggle,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final detector = PlayerTapGestureDetector(
      doubleTapEnabled: !widget.innerButton,
      isHolding: () => holding,
      onSingleTap: () => setState(() => chrome = !chrome),
      onDoubleTap: (_, _) {
        doubleTaps++;
        _toggle();
      },
      onLongPressStart: (_) => setState(() => holding = true),
      onLongPressEnd: (_) => setState(() => holding = false),
      onLongPressCancel: () => setState(() => holding = false),
      child: widget.innerButton
          ? Stack(fit: StackFit.expand, children: [if (chrome) _center()])
          : null,
    );
    return MaterialApp(
      home: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            detector,
            if (!widget.innerButton && chrome) _center(),
            if (chrome)
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Text('menu', key: ValueKey('menu')),
              ),
            Positioned(
              left: 0,
              top: 0,
              child: IgnorePointer(
                child: Text(
                  playing ? 'playing' : 'paused',
                  key: const ValueKey('state'),
                ),
              ),
            ),
            if (panel)
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('panel-scrim'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => panel = false),
                  child: const ColoredBox(color: Color(0x4D000000)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

void main() {
  Future<void> pumpHarness(
    WidgetTester tester, {
    bool panelOpen = false,
    bool innerButton = false,
  }) async {
    tester.view.physicalSize = const Size(800, 450);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _Harness(panelOpen: panelOpen, innerButton: innerButton),
    );
  }

  bool menuShown(WidgetTester tester) =>
      find.byKey(const ValueKey('menu')).evaluate().isNotEmpty;
  String state(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('state'))).data!;

  testWidgets('播放中单击只藏菜单不暂停，再单击呼出', (tester) async {
    await pumpHarness(tester);
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isFalse);
    expect(state(tester), 'playing');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isTrue);
    expect(state(tester), 'playing');
  });

  testWidgets('点中心按钮暂停；暂停中单击只显隐不自动播放', (tester) async {
    await pumpHarness(tester);
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'paused');
    expect(menuShown(tester), isTrue, reason: '暂停后菜单保持呼出');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isFalse);
    expect(state(tester), 'paused', reason: '暂停中单击藏菜单不播放');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isTrue);
    expect(state(tester), 'paused', reason: '暂停中单击呼出菜单不播放');
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'playing');
  });

  testWidgets('双击不误触发单击显隐，只走双击动作', (tester) async {
    await pumpHarness(tester);
    await tester.tapAt(const Offset(200, 225));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(200, 225));
    await tester.pump(const Duration(milliseconds: 400));
    expect(state(tester), 'paused', reason: '双击中间暂停');
    expect(menuShown(tester), isTrue, reason: '双击不先翻转菜单');
  });

  testWidgets('长按倍速中第二指单击不误触，松手恢复', (tester) async {
    await pumpHarness(tester);
    final hold = await tester.startGesture(const Offset(700, 225));
    await tester.pump(const Duration(milliseconds: 600));
    final second = await tester.startGesture(const Offset(120, 120));
    await second.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(menuShown(tester), isTrue);
    expect(state(tester), 'playing');
    await hold.up();
    await tester.pump();
    // 松手后单击恢复正常。
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isFalse);
    expect(state(tester), 'playing');
  });

  testWidgets('面板打开时点面板外只关面板，不翻转显隐/暂停', (tester) async {
    await pumpHarness(tester, panelOpen: true);
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('panel-scrim')), findsNothing);
    expect(menuShown(tester), isTrue);
    expect(state(tester), 'playing');
  });

  testWidgets('刷一刷结构：中心按钮在判定器子树内，点它只暂停不藏菜单', (tester) async {
    await pumpHarness(tester, innerButton: true);
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(state(tester), 'paused');
    expect(menuShown(tester), isTrue);
    await tester.tapAt(const Offset(120, 120));
    await tester.pump();
    expect(menuShown(tester), isFalse, reason: '无双击动作时单击立即显隐');
    expect(state(tester), 'paused');
  });
}
