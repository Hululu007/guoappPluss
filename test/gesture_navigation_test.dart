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

PredictiveBackEvent _backEvent(double progress) =>
    PredictiveBackEvent.fromMap({
      'touchOffset': [0.0, 0.0],
      'progress': progress,
      'swipeEdge': 0, // SwipeEdge.left
    });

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

    testWidgets('连点同页只压一层，快速点不同页都打开', (tester) async {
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
    });
  });

  group('预测式返回跟手预览', () {
    testWidgets('手势中当前页跟手缩放不淡没，取消可再滑，提交退页', (tester) async {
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

      final binding = tester.binding;
      expect(binding.handleStartBackGesture(_backEvent(0)), isTrue);
      binding.handleUpdateBackGestureProgress(_backEvent(.5));
      await tester.pump();
      // 预览中：当前页仍完整可见（不套淡出转场），且已跟手缩放。
      expect(find.text('第二页'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('第二页'),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      final scales = tester
          .widgetList<Transform>(
            find.ancestor(
              of: find.text('第二页'),
              matching: find.byType(Transform),
            ),
          )
          .map((transform) => transform.transform.getMaxScaleOnAxis());
      expect(scales.any((scale) => (scale - .95).abs() < .01), isTrue);

      // 取消：回到原页，且下一次手势还能接（userGesture 已释放）。
      binding.handleCancelBackGesture();
      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsOneWidget);
      expect(binding.handleStartBackGesture(_backEvent(0)), isTrue);
      binding.handleUpdateBackGestureProgress(_backEvent(.5));
      await tester.pump();
      binding.handleCommitBackGesture();
      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsNothing);
      expect(find.text('打开'), findsOneWidget);
    });
  });

  group('横屏全屏返回一次到位', () {
    test('无面板未锁定时直接退页，面板/锁定才拦截', () {
      expect(landscapePlayerCanPop(panelOpen: false, locked: false), isTrue);
      expect(landscapePlayerCanPop(panelOpen: true, locked: false), isFalse);
      expect(landscapePlayerCanPop(panelOpen: false, locked: true), isFalse);
    });
  });

  group('Hero 按下暂停轮播', () {
    testWidgets('按住不换页，松手计满间隔再换，多指全松才恢复', (tester) async {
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
    });
  });

  group('快进手势留边不抢返回', () {
    test('iOS 只留左缘，Android 左右缘都留，靠里起滑归快进', () {
      bool edge(double x, TargetPlatform platform) => seekStartsInBackEdge(
        startX: x,
        width: 800,
        platform: platform,
      );
      expect(edge(5, TargetPlatform.iOS), isTrue);
      expect(edge(seekBackEdgeInset, TargetPlatform.iOS), isFalse);
      expect(edge(100, TargetPlatform.iOS), isFalse);
      expect(edge(795, TargetPlatform.iOS), isFalse);
      expect(edge(5, TargetPlatform.android), isTrue);
      expect(edge(795, TargetPlatform.android), isTrue);
      expect(edge(400, TargetPlatform.android), isFalse);
    });

    testWidgets('边缘起滑快进识别器不接管，靠里起滑接管', (tester) async {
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
    });
  });
}
