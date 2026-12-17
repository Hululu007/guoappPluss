import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
            policy: NearestTraversalPolicy(requestFocusCallback: revealFocus),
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
}
