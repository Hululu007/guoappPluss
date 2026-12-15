import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/ranking/ranking_page.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  group('形态判定：TV/PC/手机分开', () {
    test('电视包固定电视形态，不看存档模式', () {
      for (final mode in ['auto', 'phone', 'pad', 'window', null]) {
        expect(
          resolveFormFactor(
            televisionFlavor: true,
            deviceTelevision: false,
            displayMode: mode,
            desktop: false,
          ),
          FormFactor.television,
        );
      }
    });

    test('设备是电视时，同步来的 pad/window 不得降级成 PC 形态', () {
      for (final mode in ['auto', 'phone', 'pad', 'window', null]) {
        expect(
          resolveFormFactor(
            televisionFlavor: false,
            deviceTelevision: true,
            displayMode: mode,
            desktop: false,
          ),
          FormFactor.television,
          reason: 'displayMode=$mode',
        );
      }
    });

    test('非电视设备按用户选择，window 在安卓落平板、自动返回 null', () {
      FormFactor? resolve(String? mode, {bool desktop = false}) =>
          resolveFormFactor(
            televisionFlavor: false,
            deviceTelevision: false,
            displayMode: mode,
            desktop: desktop,
          );
      expect(resolve('television'), FormFactor.television);
      expect(resolve('phone'), FormFactor.phone);
      expect(resolve('pad'), FormFactor.pad);
      expect(resolve('window'), FormFactor.pad);
      expect(resolve('window', desktop: true), FormFactor.window);
      expect(resolve('auto'), isNull);
      expect(resolve(null), isNull);
    });
  });

  group('按键吞没：遥控键不能被当键盘焦点键吞掉', () {
    bool block({
      bool television = false,
      bool desktop = false,
      FormFactor? formFactor,
      LogicalKeyboardKey key = LogicalKeyboardKey.arrowDown,
      bool textField = false,
      bool controls = false,
    }) => shouldBlockFocusKey(
      television: television,
      desktop: desktop,
      formFactor: formFactor,
      key: key,
      textFieldFocused: textField,
      keyboardControls: controls,
    );

    test('电视形态方向键/确认键/Tab 永不吞', () {
      for (final key in [
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.tab,
      ]) {
        expect(block(television: true, key: key), isFalse, reason: '$key');
      }
    });

    test('盒子误判平板形态时方向键与确认键放行走焦点', () {
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
      ]) {
        expect(
          block(formFactor: FormFactor.pad, key: key),
          isFalse,
          reason: '$key',
        );
      }
    });

    test('自动形态大屏安卓（盒子误判）同样放行', () {
      expect(
        shouldBlockFocusKey(
          television: false,
          desktop: false,
          formFactor: null,
          key: LogicalKeyboardKey.arrowDown,
          textFieldFocused: false,
          keyboardControls: false,
          logicalSize: const Size(1280, 720),
        ),
        isFalse,
      );
      expect(
        shouldBlockFocusKey(
          television: false,
          desktop: false,
          formFactor: null,
          key: LogicalKeyboardKey.arrowDown,
          textFieldFocused: false,
          keyboardControls: false,
          logicalSize: const Size(400, 800),
        ),
        isTrue,
      );
    });

    test('手机触摸与 PC 鼠标键盘仍吞焦点键，文本框/播放控件不吞', () {
      expect(block(formFactor: FormFactor.phone), isTrue);
      expect(block(desktop: true, formFactor: FormFactor.window), isTrue);
      expect(block(formFactor: FormFactor.phone, textField: true), isFalse);
      expect(block(formFactor: FormFactor.phone, controls: true), isFalse);
      expect(
        block(formFactor: FormFactor.phone, key: LogicalKeyboardKey.keyA),
        isFalse,
      );
    });
  });

  group('遥控自救键', () {
    test('确认键算遥控，键盘回车空格不算', () {
      expect(remoteConfirmKey(LogicalKeyboardKey.select), isTrue);
      expect(remoteConfirmKey(LogicalKeyboardKey.gameButtonA), isTrue);
      expect(remoteConfirmKey(LogicalKeyboardKey.enter), isFalse);
      expect(remoteConfirmKey(LogicalKeyboardKey.space), isFalse);
    });

    test('方向键只在无触摸大屏横屏算遥控，平板/手机键盘不误切', () {
      bool rescue(bool touchscreen, Size size) => remoteRescueKey(
        LogicalKeyboardKey.arrowDown,
        touchscreen: touchscreen,
        logicalSize: size,
      );
      expect(rescue(false, const Size(1280, 720)), isTrue);
      expect(rescue(false, const Size(960, 540)), isTrue);
      expect(rescue(true, const Size(1280, 720)), isFalse);
      expect(rescue(false, const Size(800, 360)), isFalse);
      expect(rescue(false, const Size(720, 1280)), isFalse);
    });

    test('touchscreen 未知默认 false，不堵死方向键自救', () {
      // 探不到设备信息时默认有触摸会让盒子方向键永远
      // 切不回电视形态；未知必须按无触摸处理，尺寸门槛兜底。
      expect(const AppDevice().touchscreen, isFalse);
      expect(
        remoteRescueKey(
          LogicalKeyboardKey.arrowDown,
          touchscreen: const AppDevice().touchscreen,
          logicalSize: const Size(1280, 720),
        ),
        isTrue,
      );
    });
  });

  testWidgets(
    '盒子误判平板：按遥控确认键切回电视形态并持久化，顶栏可达',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // store 打开/落盘走平台通道（shared_preferences/凭据库），
      // 在 FakeAsync 区 await 通道回复可能永不达而挂死（CI 实证
      // 本项挂满 10 分钟）；放真实区执行。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setAcceptedTerms(termsVersion));
      await tester.runAsync(() => store.setDisplayMode('pad'));
      await tester.pumpWidget(
        DuanjuApp(
          repository: FakeRepository(),
          store: store,
          television: false,
          touchscreen: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // 平板形态是 PC 式左侧栏，不是 TV 顶胶囊。
      expect(find.byKey(const ValueKey('side-bar')), findsOneWidget);

      expect(await tester.sendKeyEvent(LogicalKeyboardKey.select), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(store.displayMode, 'television');
      expect(find.byKey(const ValueKey('side-bar')), findsNothing);
      expect(find.byKey(const ValueKey('nav-explore')), findsOneWidget);
      // 初始焦点有落点，方向键能移动焦点。
      expect(FocusManager.instance.primaryFocus, isNotNull);
      final before = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, isNot(same(before)));
      await tester.pump(const Duration(seconds: 3));
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'TV 形态启动即顶胶囊导航，方向键移动、确认键切页',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // store 打开/落盘走平台通道（shared_preferences/凭据库），
      // 在 FakeAsync 区 await 通道回复可能永不达而挂死（CI 实证
      // 本项挂满 10 分钟）；放真实区执行。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setAcceptedTerms(termsVersion));
      // 存档模式是 pad 也不能把电视设备降级。
      await tester.runAsync(() => store.setDisplayMode('pad'));
      await tester.pumpWidget(
        DuanjuApp(
          repository: FakeRepository(),
          store: store,
          television: true,
          touchscreen: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('side-bar')), findsNothing);
      expect(find.byKey(const ValueKey('nav-explore')), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, isNotNull);

      final before = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(FocusManager.instance.primaryFocus, isNot(same(before)));
      await tester.pump(const Duration(seconds: 3));
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('TV 排行榜：初始焦点在返回键，方向键进胶囊、确认键切榜', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repository = _RankingRepository();
    final store =
        (await tester.runAsync(() => openStore({}, null, null, false)))!;
    addTearDown(store.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        formFactor: FormFactor.television,
        // 与 app.dart 相同的遥控确认键映射：select/gameButtonA 触发激活。
        child: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
          },
          child: MaterialApp(home: RankingsPage(store: store)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text('全部热播第1名'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNotNull);

    // 方向键能离开初始落点移动焦点。
    final initial = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNot(same(initial)));
    // 焦点落到新剧胶囊后，遥控确认键切榜（不用鼠标点）。
    // 胶囊外套 FocusRing（canRequestFocus=false），取最近的
    // 可聚焦 Focus 祖先；节点必须从该 Focus 的 State 取，
    // Focus.of(该元素) 拿到的是父级节点、焦点落错地方。
    final chipFocusFinder = find.ancestor(
      of: find.text('新剧'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Focus && widget.canRequestFocus,
      ),
    );
    expect(chipFocusFinder, findsWidgets);
    final chipFocus =
        tester.state<FocusState>(chipFocusFinder.first).focusNode;
    chipFocus.requestFocus();
    await tester.pump();
    expect(chipFocus.hasPrimaryFocus, isTrue);
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.select), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text('全部新剧第1名'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

class _RankingRepository extends FakeRepository {
  _RankingRepository() {
    boardList = [
      const RankingBoard(
        id: 'hongguo-rank:all:热播',
        source: 'hongguo',
        name: '热播',
        group: 'all',
        groupName: '全部',
      ),
      const RankingBoard(
        id: 'hongguo-rank:all:新剧',
        source: 'hongguo',
        name: '新剧',
        group: 'all',
        groupName: '全部',
      ),
    ];
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(
    items: [
      RankingItem(
        1,
        Drama(
          id: 'hongguo:${board.id}-1',
          source: 'hongguo',
          title: '${board.groupName}${board.name}第1名',
          category: '真人剧',
          episodes: 80,
        ),
      ),
    ],
    page: page,
    hasMore: false,
  );
}
