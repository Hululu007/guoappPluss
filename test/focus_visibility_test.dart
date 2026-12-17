import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/v3/squircle.dart';
import 'package:duanju_app/ui/v3/v3_chips.dart';
import 'package:duanju_app/ui/v3/v3_tokens.dart';
import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  setUp(() {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  });
  tearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  testWidgets('FocusPill：未选中项聚焦也有白底指示', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.television,
          child: Scaffold(
            body: Focus(
              focusNode: node,
              autofocus: true,
              child: FocusPill(
                focusNode: node,
                selected: false,
                textStyle: null,
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('未选中'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(node.hasPrimaryFocus, isTrue);
    final container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    final decoration = container.decoration! as ShapeDecoration;
    expect(decoration.color, V3.pillWhite);
  });

  testWidgets('V3Chip：选中+聚焦描边是强调色，不是白边压白底', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: V3Chip(
            label: '推荐榜',
            selected: true,
            television: true,
            autofocus: true,
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    final decoration = container.decoration! as ShapeDecoration;
    final shape = decoration.shape as SquircleBorder;
    expect(shape.side.color, V3.accentSolid);
    expect(shape.side.width, 3);
  });
}
