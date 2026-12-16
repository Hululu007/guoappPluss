import 'package:duanju_app/ui/widgets/contained_slider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('slider up/down moves focus instead of trapping remote', (
    tester,
  ) async {
    final above = FocusNode();
    final below = FocusNode();
    addTearDown(above.dispose);
    addTearDown(below.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextButton(
                focusNode: above,
                onPressed: () {},
                child: const Text('above'),
              ),
              SliderFocusEscape(child: Slider(value: 0.5, onChanged: (_) {})),
              TextButton(
                focusNode: below,
                onPressed: () {},
                child: const Text('below'),
              ),
            ],
          ),
        ),
      ),
    );
    // 先落到滑杆：从上方按钮向下。
    above.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(above.hasPrimaryFocus, isFalse);
    expect(below.hasPrimaryFocus, isFalse);
    // 滑杆上按向下应到下方按钮（默认画质同理），不是调值困住。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(below.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(below.hasPrimaryFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(above.hasPrimaryFocus, isTrue);
  });
}
