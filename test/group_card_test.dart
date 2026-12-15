import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/ui/widgets/group_card.dart';

void main() {
  group('settingsValueMaxWidth', () {
    test('手机窄行保持 220 不回归', () {
      expect(settingsValueMaxWidth(tileWidth: 360, textScaleFactor: 1), 220);
      expect(settingsValueMaxWidth(tileWidth: 430, textScaleFactor: 1), 220);
      // 窄行放大字号也不放宽，避免 trailing 占满整行触发断言。
      expect(settingsValueMaxWidth(tileWidth: 360, textScaleFactor: 1.5), 220);
    });

    test('TV/PC 宽行按行宽放宽，超宽封顶 440', () {
      // TV/PC 设置详情栏内容上限 760。
      expect(
        settingsValueMaxWidth(tileWidth: 760, textScaleFactor: 1),
        closeTo(342, 0.001),
      );
      expect(settingsValueMaxWidth(tileWidth: 1200, textScaleFactor: 1), 440);
    });

    test('大字号在够宽的行上放宽，但不吃掉标题最小空间', () {
      // 430 宽、1.3 倍字号：220*1.3=286 超过标题预留上限 430-170。
      expect(settingsValueMaxWidth(tileWidth: 430, textScaleFactor: 1.3), 260);
      expect(
        settingsValueMaxWidth(tileWidth: 600, textScaleFactor: 1.3),
        closeTo(286, 0.001),
      );
      // 字号缩小不收窄封顶。
      expect(settingsValueMaxWidth(tileWidth: 360, textScaleFactor: 0.85), 220);
    });
  });

  group('SettingsTile 长 value', () {
    const longValue = 'Android 14 (API 34) · arm64-v8a · 糖果 2.5.59+253 全平台构建';

    Future<double> pumpValueWidth(
      WidgetTester tester, {
      required double tileWidth,
      double textScaleFactor = 1,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: tileWidth,
                child: MediaQuery(
                  data: MediaQueryData(
                    textScaler: TextScaler.linear(textScaleFactor),
                  ),
                  child: const SettingsTile(
                    title: '平台',
                    value: longValue,
                    onTap: _noop,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      return tester.getSize(find.text(longValue)).width;
    }

    testWidgets('手机宽 360 封顶 220，TV 宽 760 放宽到 342', (tester) async {
      expect(await pumpValueWidth(tester, tileWidth: 360), closeTo(220, 1));
      expect(await pumpValueWidth(tester, tileWidth: 760), closeTo(342, 1));
    });

    testWidgets('大字号窄行不溢出、不触发 ListTile 断言', (tester) async {
      final width = await pumpValueWidth(
        tester,
        tileWidth: 360,
        textScaleFactor: 1.5,
      );
      expect(width, closeTo(220, 1));
    });
  });
}

void _noop() {}
