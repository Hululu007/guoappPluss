import 'package:duanju_app/ui/theme/surface_effect.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('byId 坏值回退毛玻璃', () {
    expect(SurfaceEffect.byId('clay'), SurfaceEffect.clay);
    expect(SurfaceEffect.byId('nope'), SurfaceEffect.glass);
    expect(SurfaceEffect.byId(null), SurfaceEffect.glass);
  });

  Future<SurfaceStyle> resolve(
    WidgetTester tester,
    SurfaceEffect effect, {
    Brightness brightness = Brightness.dark,
    double glassBlur = 18,
  }) async {
    late SurfaceStyle style;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: brightness,
          extensions: [SurfaceEffectTokens(effect)],
        ),
        home: Builder(
          builder: (context) {
            style = resolveSurfaceStyle(context, glassBlur: glassBlur);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return style;
  }

  testWidgets('各特效参数互不相同且符合定义', (tester) async {
    final glass = await resolve(tester, SurfaceEffect.glass);
    expect(glass.blur, 18);
    expect(glass.shadows, isEmpty);

    final neumorphic = await resolve(tester, SurfaceEffect.neumorphic);
    expect(neumorphic.blur, 0);
    expect(neumorphic.shadows, hasLength(2));
    expect(neumorphic.borderColor, Colors.transparent);

    final clay = await resolve(tester, SurfaceEffect.clay);
    expect(clay.gradient, isNotNull);
    expect(clay.shadows, isNotEmpty);

    final flat = await resolve(tester, SurfaceEffect.flat);
    expect(flat.blur, 0);
    expect(flat.shadows, isEmpty);
    expect(flat.borderColor, Colors.transparent);
    expect(flat.color!.a, 1);

    final outline = await resolve(tester, SurfaceEffect.outline);
    expect(outline.borderWidth, 1.5);
    expect(outline.color!.a, lessThan(0.5));

    final aurora = await resolve(tester, SurfaceEffect.aurora);
    expect(aurora.gradient, isNotNull);
    expect(aurora.blur, 12);
    // 小件 glassBlur=0 时极光也不挂实时模糊。
    final auroraSmall = await resolve(
      tester,
      SurfaceEffect.aurora,
      glassBlur: 0,
    );
    expect(auroraSmall.blur, 0);
  });

  testWidgets('浅色下也能解析', (tester) async {
    for (final effect in SurfaceEffect.values) {
      final style = await resolve(tester, effect, brightness: Brightness.light);
      expect(style.color ?? style.gradient, isNotNull, reason: effect.id);
    }
  });
}
