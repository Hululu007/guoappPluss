import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/choice_panel.dart';
import 'package:duanju_app/ui/widgets/focus_ring.dart';
import 'package:duanju_app/ui/widgets/group_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('忙碌禁用丢焦：busy 结束焦点落回原钮', (tester) async {
    var busy = false;
    late StateSetter setState;
    await tester.pumpWidget(
      MaterialApp(
        home: BusyFocusGuard(
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setter) {
                setState = setter;
                return Column(
                  children: [
                    ElevatedButton(
                      autofocus: true,
                      onPressed: busy ? null : () {},
                      child: const Text('检查更新'),
                    ),
                    ElevatedButton(onPressed: () {}, child: const Text('其它')),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final button = Focus.of(tester.element(find.text('检查更新')));
    expect(button.hasPrimaryFocus, isTrue);

    setState(() => busy = true);
    await tester.pump();
    await tester.pump();
    expect(button.hasPrimaryFocus, isFalse, reason: '禁用后焦点掉回 scope');
    // ignore: avoid_print
    print('DEBUG after busy primary=${FocusManager.instance.primaryFocus} label=${FocusManager.instance.primaryFocus?.debugLabel} canReq=${button.canRequestFocus} attached=${focusNodeAttached(button)}');

    setState(() => busy = false);
    // 守卫 120ms 轮询恢复可用后落回（节点可能随重建换新，
    // 重查当前钮的焦点节点断言，不认旧引用）。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    final restored = Focus.of(tester.element(find.text('检查更新')));
    // ignore: avoid_print
    print('DEBUG after restore primary=${FocusManager.instance.primaryFocus} same=${identical(restored, button)} canReq=${restored.canRequestFocus}');
    expect(restored.hasPrimaryFocus, isTrue, reason: 'busy 结束应落回原钮');
  });

  testWidgets('SettingsTile busy 保焦：焦点不掉、OK 不触发', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsTile(title: '立即同步', busy: true, onTap: () => taps++),
        ),
      ),
    );
    await tester.pump();
    final tile = Focus.of(tester.element(find.text('立即同步')));
    tile.requestFocus();
    await tester.pump();
    expect(tile.hasPrimaryFocus, isTrue, reason: 'busy 行仍可聚焦');
    await tester.tap(find.text('立即同步'));
    await tester.pump();
    expect(taps, 0, reason: 'busy 时动作被 guard 拦住防重入');
  });

  testWidgets('站源弹窗深选中：打开落到选中项且可见', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.television,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                autofocus: true,
                onPressed: () => showChoicePanel<String>(
                  context: context,
                  title: '站源',
                  options: [
                    for (var i = 0; i < 60; i++) ChoiceOption('s$i', '站源$i'),
                  ],
                  selected: 's50',
                  grid: ChoiceGrid.sources,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('站源50'), findsOneWidget, reason: '选中项应预滚构建');
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull);
    expect(focus, isNot(isA<FocusScopeNode>()), reason: '焦点不应停在 scope');
    final box = focus!.context!.findRenderObject()! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(1080));
  });
}
