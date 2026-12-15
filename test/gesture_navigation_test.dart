import 'dart:async';

import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_hero.dart';
import 'package:duanju_app/ui/player/landscape_player_page.dart';
import 'package:duanju_app/ui/player/swipe_controls.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/theme/motion.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 预测式返回没有公开的 binding 入口（handle*BackGesture 只在
/// WidgetsBindingObserver 上，binding 侧分发是私有的），按框架
/// 自身测试的口径经 flutter/backgesture channel 模拟系统事件；
/// 返回解码后的回包（startBackGesture 为是否有人接管）。
Future<Object?> _backGesture(
  WidgetTester tester,
  String method, [
  double? progress,
]) async {
  const codec = StandardMethodCodec();
  Object? reply;
  var replied = false;
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    codec.encodeMethodCall(
      MethodCall(
        method,
        progress == null
            ? null
            : <String, Object?>{
                // 触点须在左边缘但 y 非零：progress=0 且触点为
                // Offset.zero 时框架判定为系统返回按钮事件
                // （PredictiveBackEvent.isButtonEvent），手势
                // 处理方会拒绝接管，测的就不是预测式返回了。
                'touchOffset': <double>[0.0, 100.0],
                'progress': progress,
                'swipeEdge': 0, // SwipeEdge.left
              },
      ),
    ),
    (data) {
      replied = true;
      reply = data == null ? null : codec.decodeEnvelope(data);
    },
  );
  expect(replied, isTrue, reason: '$method 应有回包');
  return reply;
}

void main() {
  group('openPage 连点闸', () {
    test('同目标 400ms 内只放行一次，不同目标不吞', () {
      final gate = PagePushGate();
      final t0 = DateTime(2026, 12, 15, 12);
      expect(gate.tryAcquire('detail:a', t0), isTrue);
      expect(
        gate.tryAcquire('detail:a', t0.add(const Duration(milliseconds: 100))),
        isFalse,
      );
      // 不同目标在窗口内照常放行。
      expect(
        gate.tryAcquire('detail:b', t0.add(const Duration(milliseconds: 150))),
        isTrue,
      );
      expect(
        gate.tryAcquire('detail:b', t0.add(const Duration(milliseconds: 200))),
        isFalse,
      );
      // 窗口过后同目标可再打开。
      expect(
        gate.tryAcquire('detail:b', t0.add(const Duration(milliseconds: 600))),
        isTrue,
      );
    });

    test('Esc 退页闸：输入框聚焦不退、连按不连退', () {
      final gate = EscapePopGate();
      final t0 = DateTime(2026, 12, 16);
      // 输入框聚焦：Esc 让给输入框，且不占退页窗口。
      expect(gate.tryPop(t0, textFieldFocused: true), isFalse);
      expect(gate.tryPop(t0, textFieldFocused: false), isTrue);
      // 窗口内连按/连发吞掉，不连退多页。
      expect(
        gate.tryPop(
          t0.add(const Duration(milliseconds: 100)),
          textFieldFocused: false,
        ),
        isFalse,
      );
      expect(
        gate.tryPop(
          t0.add(const Duration(milliseconds: 400)),
          textFieldFocused: false,
        ),
        isTrue,
      );
    });

    testWidgets(
      '连点同页只压一层，快速点不同页都打开',
      (tester) async {
        resetPagePushGate();
        addTearDown(resetPagePushGate);
        late BuildContext homeContext;
        await tester.pumpWidget(
          AppScope(
            repository: FakeRepository(),
            formFactor: FormFactor.phone,
            child: MaterialApp(
              home: Builder(
                builder: (context) {
                  homeContext = context;
                  return const Scaffold(body: Text('首页'));
                },
              ),
            ),
          ),
        );

        Widget page(String key, String label) =>
            Scaffold(key: ValueKey(key), body: Text(label));

        // 同一目标连点两次：只压一层，退一次回首页。
        unawaited(openPage<void>(homeContext, (_) => page('a', '页面A')));
        unawaited(openPage<void>(homeContext, (_) => page('a', '页面A')));
        await tester.pumpAndSettle();
        expect(find.text('页面A'), findsOneWidget);
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await tester.pumpAndSettle();
        expect(find.text('首页'), findsOneWidget);
        expect(find.text('页面A'), findsNothing);

        // 不同目标快速连点：两层都打开，退一层露出先打开的。
        resetPagePushGate();
        unawaited(openPage<void>(homeContext, (_) => page('a', '页面A')));
        unawaited(openPage<void>(homeContext, (_) => page('b', '页面B')));
        await tester.pumpAndSettle();
        expect(find.text('页面B'), findsOneWidget);
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await tester.pumpAndSettle();
        expect(find.text('页面A'), findsOneWidget);
      },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  group('预测式返回跟手预览', () {
    testWidgets(
      '手势中当前页跟手缩放不淡没，取消可再滑，提交退页',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              pageTransitionsTheme: pageTransitions(television: false),
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('第二页')),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        expect(find.text('第二页'), findsOneWidget);

        expect(await _backGesture(tester, 'startBackGesture', 0), isTrue);
        await _backGesture(tester, 'updateBackGestureProgress', .5);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        // 预览中：当前页仍完整可见（不套淡出转场），且已跟手缩放。
        expect(find.text('第二页'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('第二页'),
            matching: find.byType(FadeTransition),
          ),
          findsNothing,
        );
        // 不能用 getMaxScaleOnAxis：它含 z 轴（恒 1），缩放 .95
        // 也测不出来；storage[0] 是 x 轴缩放分量。
        Iterable<double> scales() => tester
            .widgetList<Transform>(
              find.ancestor(
                of: find.text('第二页'),
                matching: find.byType(Transform),
              ),
            )
            .map((transform) => transform.transform.storage[0]);
        expect(
          scales().any((scale) => scale > .9 && scale < .99),
          isTrue,
          reason: '跟手缩放应约 .95，实际 Transform x 缩放=${scales()}',
        );

        // 连续更新进度只靠进度控制器通知 AnimatedBuilder
        // 跟手（手势回调不再 setState 整层重建）：回退到
        // .25 缩放应约 .975，再推到 .5 回到约 .95。
        await _backGesture(tester, 'updateBackGestureProgress', .25);
        await tester.pump();
        expect(
          scales().any((scale) => scale > .96 && scale < .99),
          isTrue,
          reason: '进度 .25 跟手缩放应约 .975，实际=${scales()}',
        );
        await _backGesture(tester, 'updateBackGestureProgress', .5);
        await tester.pump();
        expect(
          scales().any((scale) => scale > .9 && scale < .96),
          isTrue,
          reason: '进度 .5 跟手缩放应约 .95，实际=${scales()}',
        );

        // 取消：回到原页，且下一次手势还能接（userGesture 已释放）。
        await _backGesture(tester, 'cancelBackGesture');
        await tester.pumpAndSettle();
        expect(find.text('第二页'), findsOneWidget);
        expect(await _backGesture(tester, 'startBackGesture', 0), isTrue);
        await _backGesture(tester, 'updateBackGestureProgress', .5);
        await tester.pump();
        await _backGesture(tester, 'commitBackGesture');
        await tester.pumpAndSettle();
        expect(find.text('第二页'), findsNothing);
        expect(find.text('打开'), findsOneWidget);
        // 必须在用例体内复位：addTearDown 在 testWidgets 的
        // invariant 校验之后才跑，校验会因 debug 变量被改而红。
        debugDefaultTargetPlatformOverride = null;
      },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  group('横屏全屏返回一次到位', () {
    test('无面板未锁定时直接退页，面板/锁定才拦截', () {
      expect(landscapePlayerCanPop(panelOpen: false, locked: false), isTrue);
      expect(landscapePlayerCanPop(panelOpen: true, locked: false), isFalse);
      expect(landscapePlayerCanPop(panelOpen: false, locked: true), isFalse);
    });
  });

  group('Hero 按下暂停轮播', () {
    testWidgets(
      '按住不换页，松手计满间隔再换，多指全松才恢复',
      (tester) async {
        var advances = 0;
        late final HeroCarouselClock clock;
        clock = HeroCarouselClock(
          interval: const Duration(seconds: 5),
          onAdvance: () {
            advances++;
            clock.schedule();
          },
        );
        clock.schedule();
        await tester.pump(const Duration(seconds: 4));
        expect(advances, 0);

        clock.press();
        await tester.pump(const Duration(seconds: 30));
        expect(advances, 0);

        clock.release();
        await tester.pump(const Duration(seconds: 4));
        expect(advances, 0);
        await tester.pump(const Duration(seconds: 1));
        expect(advances, 1);

        // 两指按住只松一指仍暂停。
        clock.press();
        clock.press();
        clock.release();
        await tester.pump(const Duration(seconds: 30));
        expect(advances, 1);
        clock.release();
        await tester.pump(const Duration(seconds: 5));
        expect(advances, 2);
        clock.dispose();
      },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  group('快进手势留边不抢返回', () {
    test('iOS 只留左缘，Android 左右缘都留，靠里起滑归快进', () {
      bool edge(double x, TargetPlatform platform) =>
          seekStartsInBackEdge(startX: x, width: 800, platform: platform);
      expect(edge(5, TargetPlatform.iOS), isTrue);
      expect(edge(seekBackEdgeInset, TargetPlatform.iOS), isFalse);
      expect(edge(100, TargetPlatform.iOS), isFalse);
      expect(edge(795, TargetPlatform.iOS), isFalse);
      expect(edge(5, TargetPlatform.android), isTrue);
      expect(edge(795, TargetPlatform.android), isTrue);
      expect(edge(400, TargetPlatform.android), isFalse);
    });

    testWidgets(
      '边缘起滑快进识别器不接管，靠里起滑接管',
      (tester) async {
        var platform = TargetPlatform.iOS;
        var starts = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: RawGestureDetector(
              gestures: {
                SeekDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      SeekDragGestureRecognizer
                    >(
                      () => SeekDragGestureRecognizer(
                        isEdgeStart: (position) => seekStartsInBackEdge(
                          startX: position.dx,
                          width: 800,
                          platform: platform,
                        ),
                      ),
                      (recognizer) => recognizer.onStart = (_) => starts++,
                    ),
              },
              child: Container(color: Colors.black),
            ),
          ),
        );

        // iOS 左缘起滑：归系统返回，快进不启动。
        await tester.dragFrom(const Offset(5, 300), const Offset(200, 0));
        await tester.pumpAndSettle();
        expect(starts, 0);
        // 靠里起滑：快进正常启动。
        await tester.dragFrom(const Offset(100, 300), const Offset(200, 0));
        await tester.pumpAndSettle();
        expect(starts, 1);
        // Android 右缘起滑同样留给预测返回。
        platform = TargetPlatform.android;
        await tester.dragFrom(const Offset(795, 300), const Offset(-200, 0));
        await tester.pumpAndSettle();
        expect(starts, 1);
      },
      // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });
}
