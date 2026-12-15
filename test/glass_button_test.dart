import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:duanju_app/ui/theme/glass_surface.dart';
import 'package:duanju_app/ui/widgets/pill_button.dart';

void main() {
  test('按钮毛玻璃令牌：双主题半透明填充+细描边，焦点描边加宽', () {
    for (final brightness in Brightness.values) {
      expect(GlassButtonTokens.primaryFill(brightness).a, lessThan(1));
      expect(GlassButtonTokens.primaryFill(brightness).a, greaterThan(0.8));
      expect(GlassButtonTokens.fill(brightness).a, lessThan(1));
      expect(GlassButtonTokens.border(brightness).a, lessThan(1));
      expect(GlassButtonTokens.side(brightness).width, 1);
      expect(GlassButtonTokens.focusedSide(brightness).width, 2);
    }
  });

  test('主按钮文字在黑/白极端背景上都可读', () {
    for (final brightness in Brightness.values) {
      final fill = GlassButtonTokens.primaryFill(brightness);
      final fg = GlassButtonTokens.primaryForeground(brightness);
      for (final backdrop in [Colors.black, Colors.white]) {
        final blended = Color.alphaBlend(fill, backdrop);
        final ratio =
            (blended.computeLuminance() + 0.05) /
            (fg.computeLuminance() + 0.05);
        final contrast = ratio > 1 ? ratio : 1 / ratio;
        expect(contrast, greaterThan(4.5), reason: '$brightness on $backdrop');
      }
    }
  });

  test('主题按钮面毛玻璃，TV 合并不覆盖', () {
    for (final brightness in Brightness.values) {
      for (final television in [false, true]) {
        final theme = AppTheme.build(
          const Color(0xFF8B5CF6),
          brightness,
          television: television,
        );
        final filled = theme.filledButtonTheme.style!;
        final icon = theme.iconButtonTheme.style!;
        expect(filled.backgroundColor!.resolve({})!.a, lessThan(1));
        expect(icon.backgroundColor!.resolve({})!.a, lessThan(1));
        expect(filled.side!.resolve({}), isNotNull);
        expect(filled.side!.resolve({WidgetState.focused})!.width, 2);
        if (television) {
          expect(filled.minimumSize!.resolve({}), const Size(52, 48));
        }
      }
    }
    final v3 = AppTheme.buildV3(false);
    expect(
      v3.filledButtonTheme.style!.backgroundColor!.resolve({})!.a,
      lessThan(1),
    );
  });

  testWidgets('大胶囊真模糊，dense 小胶囊只模拟不挂 BackdropFilter', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(
          const Color(0xFF8B5CF6),
          Brightness.dark,
          television: false,
        ),
        home: Scaffold(
          body: Column(
            children: [
              PillButton(label: '播放', onPressed: () {}),
              PillButton(label: '筛选', dense: true, onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    final filters = find.byType(BackdropFilter);
    expect(filters, findsOneWidget);
    final filter = tester.widget<BackdropFilter>(filters);
    expect(filter.filter, isA<ImageFilter>());
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
