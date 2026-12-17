import 'package:duanju_app/ui/player/player_tap_gesture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 模拟各播放面统一口径：单击只显/隐菜单不暂停、中心按钮
/// 暂停/继续、双击中间暂停；刷一刷结构（中心按钮在判定器
/// 子树里）单击同样只显/隐菜单。
class _Harness extends StatefulWidget {
  const _Harness({
    this.panelOpen = false,
    this.innerButton = false,
    this.chromeShown = true,
  });
  final bool panelOpen;
  final bool chromeShown;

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
  int singleTaps = 0;
  int doubleTaps = 0;

  @override
  void initState() {
    super.initState();
    panel = widget.panelOpen;
    chrome = widget.chromeShown;
  }

  /// 中心按钮/双击中间：暂停/继续并呼出菜单。
  void _toggle() => setState(() {
    playing = !playing;
    chrome = true;
  });

  /// 全屏单击：只显/隐菜单，画面不暂停；暂停中菜单常显不藏。
  void _tapChrome() => setState(() {
    chrome = playing ? !chrome : true;
  });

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
      onSingleTap: () {
        singleTaps++;
        // 所有播放面单击只显/隐菜单不暂停（刷一刷/竖屏/横屏一致）。
        _tapChrome();
      },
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
                  '${playing ? 'playing' : 'paused'}:$singleTaps:$doubleTaps',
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
    bool chromeShown = true,
  }) async {
    tester.view.physicalSize = const Size(800, 450);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _Harness(
        panelOpen: panelOpen,
        innerButton: innerButton,
        chromeShown: chromeShown,
      ),
    );
  }

  bool menuShown(WidgetTester tester) =>
      find.byKey(const ValueKey('menu')).evaluate().isNotEmpty;
  String state(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('state')))
      .data!
      .split(':')[0];
  int singles(WidgetTester tester) => int.parse(
    tester
        .widget<Text>(find.byKey(const ValueKey('state')))
        .data!
        .split(':')[1],
  );

  testWidgets('全屏播放中单击只呼出菜单不暂停，再单击藏菜单仍不暂停', (tester) async {
    await pumpHarness(tester, chromeShown: false);
    expect(menuShown(tester), isFalse);
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(state(tester), 'playing', reason: '第一下只呼出菜单，画面不暂停');
    expect(menuShown(tester), isTrue, reason: '第一下呼出菜单');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(state(tester), 'playing', reason: '第二下藏菜单，仍不暂停');
    expect(menuShown(tester), isFalse, reason: '第二下藏起菜单');
    expect(singles(tester), 2);
  });

  testWidgets('中心按钮暂停/继续；暂停中单击不恢复、菜单常显', (tester) async {
    await pumpHarness(tester);
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'paused', reason: '中心按钮暂停');
    expect(menuShown(tester), isTrue, reason: '暂停后菜单保持呼出');
    expect(singles(tester), 0, reason: '点中心按钮不穿透触发单击');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(state(tester), 'paused', reason: '全屏单击不暂停也不恢复');
    expect(menuShown(tester), isTrue, reason: '暂停中单击不藏菜单');
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'playing', reason: '中心按钮恢复播放');
    expect(menuShown(tester), isTrue);
  });

  testWidgets('双击不误触发单击显/隐，只走双击暂停', (tester) async {
    await pumpHarness(tester);
    await tester.tapAt(const Offset(200, 225));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(200, 225));
    await tester.pump(const Duration(milliseconds: 400));
    expect(state(tester), 'paused', reason: '双击中间暂停');
    expect(menuShown(tester), isTrue, reason: '双击不先翻转菜单');
    expect(singles(tester), 0, reason: '双击窗口内单击被取消，不先显/隐菜单');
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
    expect(singles(tester), 0, reason: '倍速中第二指不触发单击');
    await hold.up();
    await tester.pump();
    // 松手后单击恢复正常：只藏菜单，画面不暂停。
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 350));
    expect(menuShown(tester), isFalse);
    expect(state(tester), 'playing');
  });

  testWidgets('面板打开时点面板外只关面板，不误暂停', (tester) async {
    await pumpHarness(tester, panelOpen: true);
    await tester.tapAt(const Offset(120, 120));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('panel-scrim')), findsNothing);
    expect(menuShown(tester), isTrue);
    expect(state(tester), 'playing');
    expect(singles(tester), 0);
  });

  testWidgets('刷一刷/竖屏结构：单击只显/隐菜单不暂停，中心按钮暂停且不穿透', (tester) async {
    await pumpHarness(tester, innerButton: true);
    // 无双击动作时单击立即生效不等窗口：藏菜单，画面不暂停。
    await tester.tapAt(const Offset(120, 120));
    await tester.pump();
    expect(state(tester), 'playing', reason: '单击不暂停');
    expect(menuShown(tester), isFalse, reason: '单击藏起菜单');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump();
    expect(state(tester), 'playing', reason: '再单击呼出菜单仍不暂停');
    expect(menuShown(tester), isTrue, reason: '再单击呼出菜单');
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'paused', reason: '中心按钮暂停');
    expect(menuShown(tester), isTrue, reason: '暂停后菜单常显');
    expect(singles(tester), 2, reason: '点中心按钮不穿透再触发单击');
    await tester.tapAt(const Offset(120, 120));
    await tester.pump();
    expect(state(tester), 'paused', reason: '暂停中单击不恢复');
    expect(menuShown(tester), isTrue, reason: '暂停中单击不藏菜单');
    await tester.tap(find.byKey(const ValueKey('center-play')));
    await tester.pump();
    expect(state(tester), 'playing', reason: '中心按钮恢复播放');
  });
}
