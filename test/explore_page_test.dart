import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:duanju_app/ui/widgets/category_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ExploreTestRepository extends FakeRepository {
  final pendingRecommendations = <Completer<CatalogPage>>[];
  final pendingCatalogs = <String, Completer<CatalogPage>>{};
  final pendingCovers = <String, Completer<CoverAsset>>{};

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) {
    final completer = Completer<CatalogPage>();
    pendingRecommendations.add(completer);
    return completer.future;
  }

  /// 推荐请求不止 feed 一路：日历入口探活也会拉同一接口，
  /// 全部完成才不漏（用 .single 会因探活多一路直接抛错）。
  void completeRecommendations(CatalogPage page) {
    for (final pending in pendingRecommendations) {
      if (!pending.isCompleted) pending.complete(page);
    }
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) {
    final key = '$source|$category|$page';
    return (pendingCatalogs[key] = Completer<CatalogPage>()).future;
  }

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      (pendingCovers[drama.id] = Completer<CoverAsset>()).future;
}

Widget _buildExploreApp({
  required _ExploreTestRepository repository,
  required LocalStore store,
  FormFactor formFactor = FormFactor.phone,
  bool disableAnimations = false,
}) => AppScope(
  repository: repository,
  formFactor: formFactor,
  child: MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: child!,
    ),
    home: ExplorePage(store: store),
  ),
);

FadeTransition _revealFadeFor(WidgetTester tester, String keyName) =>
    tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(ValueKey(keyName)),
            matching: find.byType(FadeTransition),
          )
          .first,
    );

/// 完成所有在途目录请求（当前分类 + 邻页预载），按分类给
/// 可辨认的剧名，断言当前可见页是哪一分类。
void _completeCatalogs(_ExploreTestRepository repository) {
  const titles = {'': '全部剧一', 'short_play': '真人剧一', 'comic': '漫剧一'};
  for (final entry in repository.pendingCatalogs.entries) {
    if (entry.value.isCompleted) continue;
    final category = entry.key.split('|')[1];
    entry.value.complete(
      CatalogPage([
        drama('c-$category', title: titles[category] ?? '分类剧一'),
      ]),
    );
  }
}

String _selectedTab(WidgetTester tester) => tester
    .widget<CategoryTabs<String>>(find.byType(CategoryTabs<String>))
    .selected;

/// 内容左右滑切分类：fling 后分帧泵等分页弹簧真正停稳
/// （ScrollEnd 落定才 select，单帧跳时长可能还没触发）。
Future<void> _swipePage(WidgetTester tester, double dx) async {
  await tester.fling(find.byType(PageView), Offset(dx, 0), 1000);
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}

void main() {
  testWidgets(
    'skeleton cross-fades cleanly into loading-cover grid without blank flash',
    (tester) async {
      final repository = _ExploreTestRepository();
      // 同 television_remote_test：store 通道操作放真实区，
      // FakeAsync 里 await 可能挂死（desktop 项 CI 挂满 90 秒）。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setExploreBanner(false));

      await tester.pumpWidget(
        _buildExploreApp(repository: repository, store: store),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsOneWidget);
      expect(find.byKey(const ValueKey('grid')), findsNothing);
      final skeletonState = tester.state(find.byType(DramaGridSkeleton));

      repository.completeRecommendations(
        CatalogPage([drama('e1', title: '剧一'), drama('e2', title: '剧二')]),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsOneWidget);
      expect(
        identical(tester.state(find.byType(DramaGridSkeleton)), skeletonState),
        isTrue,
      );
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      final gridElement = tester.element(find.byType(DramaSliverGrid));

      final statusStart = _revealFadeFor(tester, 'status');
      final gridStart = _revealFadeFor(tester, 'grid');
      expect(statusStart.opacity.value, 1.0);
      expect(gridStart.opacity.value, 0.0);

      await tester.pump(const Duration(milliseconds: 125));
      final statusMid = _revealFadeFor(tester, 'status');
      final gridMid = _revealFadeFor(tester, 'grid');
      expect(statusMid.opacity.value, greaterThan(0.5));
      expect(statusMid.opacity.value, lessThan(1.0));
      expect(gridMid.opacity.value, greaterThan(0.5));
      expect(gridMid.opacity.value, lessThan(1.0));

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsNothing);
      expect(find.byKey(const ValueKey('status')), findsNothing);
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      expect(
        identical(tester.element(find.byType(DramaSliverGrid)), gridElement),
        isTrue,
      );
      expect(_revealFadeFor(tester, 'grid').opacity.value, 1.0);

      await tester.pump(const Duration(milliseconds: 250));
    },
    // CI 上此测试挂死过 10 分钟默认超时；封顶 90 秒让 checks 能跑完。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'disableAnimations replaces skeleton with grid immediately on first frame',
    (tester) async {
      final repository = _ExploreTestRepository();
      // 同 television_remote_test：store 通道操作放真实区，
      // FakeAsync 里 await 可能挂死（desktop 项 CI 挂满 90 秒）。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setExploreBanner(false));

      await tester.pumpWidget(
        _buildExploreApp(
          repository: repository,
          store: store,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsOneWidget);

      repository.completeRecommendations(
        CatalogPage([drama('e1', title: '剧一')]),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsNothing);
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      expect(_revealFadeFor(tester, 'grid').opacity.value, 1.0);

      await tester.pump(const Duration(milliseconds: 250));
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住它（CI 实证
    // disableAnimations 挂满 10 分钟拖死整步）：显式封顶 90 秒。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'desktop mode switches tabs and back without key or controller conflicts',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = _ExploreTestRepository();
      // 同 television_remote_test：store 通道操作放真实区，
      // FakeAsync 里 await 可能挂死（desktop 项 CI 挂满 90 秒）。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setExploreBanner(false));

      await tester.pumpWidget(
        _buildExploreApp(
          repository: repository,
          store: store,
          formFactor: FormFactor.window,
        ),
      );
      await tester.pump();

      repository.completeRecommendations(
        CatalogPage([drama('e1', title: '推荐剧一')]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('推荐剧一'), findsOneWidget);

      await tester.tap(find.text('真人剧'));
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsOneWidget);

      await tester.tap(find.text('推荐'));
      await tester.pump();
      expect(find.text('推荐剧一'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsNothing);

      await tester.tap(find.text('真人剧'));
      await tester.pump();
      repository.pendingCatalogs['hongguo|short_play|1']!.complete(
        CatalogPage([drama('s1', title: '真人剧一')]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('真人剧一'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 250));
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住它（CI 实证
    // disableAnimations 挂满 10 分钟拖死整步）：显式封顶 90 秒。
    timeout: const Timeout(Duration(seconds: 90)),
  );
  testWidgets(
    '连点分类后守卫不残留，手指滑切照常',
    (tester) async {
      final repository = _ExploreTestRepository()
        ..categoryList = const [
          CatalogCategory.all,
          CatalogCategory('short_play', '真人剧'),
          CatalogCategory('comic', '漫剧'),
        ];
      // 同 television_remote_test：store 通道操作放真实区。
      final store =
          (await tester.runAsync(() => openStore({}, null, null, false)))!;
      addTearDown(store.dispose);
      await tester.runAsync(() => store.setExploreBanner(false));

      await tester.pumpWidget(
        _buildExploreApp(repository: repository, store: store),
      );
      await tester.pump();
      repository.completeRecommendations(
        CatalogPage([drama('e1', title: '推荐剧一')]),
      );
      _completeCatalogs(repository);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.byType(PageView), findsOneWidget);
      expect(find.text('推荐剧一').hitTestable(), findsOneWidget);
      expect(_selectedTab(tester), 'app:recommend');

      // 连点分类：滑向漫剧中途改点推荐、再改回漫剧（同首轮
      // 目标），旧一轮 animate 的完成释放不能清掉新一轮同
      // 目标守卫，最终停在漫剧且不被迟到释放打回。
      await tester.tap(find.text('漫剧'));
      await tester.pump(const Duration(milliseconds: 100));
      _completeCatalogs(repository);
      await tester.tap(find.text('推荐'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('漫剧'));
      await tester.pump();
      _completeCatalogs(repository);
      // _follow 在帧后发起 animate，单帧跳时长只会让 ticker
      // 记下起始时刻；先泵一帧起表，再跳时长等落定。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(find.text('漫剧一').hitTestable(), findsOneWidget);
      expect(_selectedTab(tester), 'comic');

      // 落定后手指右滑照常切到真人剧，守卫没有卡住滑切；
      // 再左滑回漫剧。
      await _swipePage(tester, 500);
      _completeCatalogs(repository);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('真人剧一').hitTestable(), findsOneWidget);
      expect(_selectedTab(tester), 'short_play');
      await _swipePage(tester, -500);
      expect(find.text('漫剧一').hitTestable(), findsOneWidget);
      expect(_selectedTab(tester), 'comic');
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 250));
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住它：
    // 显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

}
