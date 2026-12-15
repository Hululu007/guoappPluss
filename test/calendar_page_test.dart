import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/calendar/calendar_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

enum _Mode { dated, empty, error, undated, partial }

String _today() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}-${two(now.month)}-${two(now.day)}';
}

Drama _dated(String id, String title) => Drama(
  id: 'hongguo:$id',
  source: 'hongguo',
  title: title,
  category: '真人剧',
  episodes: 80,
  onlineDate: _today(),
);

String _dateOffset(int days) {
  final date = DateTime.now().add(Duration(days: days));
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

Drama _entry(
  String id,
  String title, {
  int offset = 0,
  String category = '真人剧',
}) => Drama(
  id: 'hongguo:$id',
  source: 'hongguo',
  title: title,
  category: category,
  episodes: 80,
  onlineDate: _dateOffset(offset),
);

class _CalendarRepository extends FakeRepository {
  _Mode mode = _Mode.dated;
  int catalogCalls = 0;
  int activeCatalog = 0;
  int maxActiveCatalog = 0;
  bool kindCategories = false;

  /// 非空时目录第一页改回这批条目（多段/类型手势用例）。
  List<Drama> pageOneItems = const [];
  Completer<void>? gate;
  List<RankingItem> subscribeItems = const [];

  @override
  Future<List<RankingBoard>> rankingBoards() async => subscribeItems.isEmpty
      ? const []
      : const [
          RankingBoard(
            id: 'hongguo-rank:all:ranklist_subscribe',
            source: 'hongguo',
            name: '预约榜',
            group: 'all',
            groupName: '全部',
          ),
        ];

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage(
    items: page == 1 ? subscribeItems : const [],
    page: page,
    hasMore: false,
  );

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => kindCategories
      ? const [
          CatalogCategory('c1', '真人剧'),
          CatalogCategory('c2', '漫剧'),
          CatalogCategory('c3', '短剧'),
          CatalogCategory('c4', 'AI剧'),
          CatalogCategory('c5', '真人短剧'),
          CatalogCategory('c6', '漫剧精选'),
        ]
      : const [];

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    if (mode == _Mode.error) throw AppFailure('推荐接口挂了');
    return CatalogPage(const []);
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    catalogCalls++;
    activeCatalog++;
    if (activeCatalog > maxActiveCatalog) maxActiveCatalog = activeCatalog;
    try {
      final gate = this.gate;
      if (gate != null) await gate.future;
    } finally {
      activeCatalog--;
    }
    return switch (mode) {
      _Mode.dated => CatalogPage(
        page == 1
            ? pageOneItems.isNotEmpty
                  ? pageOneItems
                  : [
                      Drama(
                        id: '$source:a',
                        source: source,
                        title: source == 'hongguo' ? '今日新剧甲' : '新源新剧',
                        category: '真人剧',
                        episodes: 80,
                        onlineDate: _today(),
                      ),
                    ]
            : const [],
        page: page,
      ),
      _Mode.empty => CatalogPage(const [], page: page),
      _Mode.error => throw AppFailure('目录接口挂了'),
      _Mode.undated => CatalogPage(
        page == 1
            ? const [
                Drama(
                  id: 'hongguo:u',
                  source: 'hongguo',
                  title: '无日期的剧',
                  category: '真人剧',
                  episodes: 80,
                ),
              ]
            : const [],
        page: page,
      ),
      // 第一页有新数据、其余页全挂：部分失败。
      _Mode.partial => page == 1
          ? CatalogPage([_dated('b', '今日新剧乙')], page: page)
          : throw AppFailure('第$page页挂了'),
    };
  }
}

Widget _app(
  _CalendarRepository repository,
  LocalStore store, {
  FormFactor formFactor = FormFactor.phone,
}) => AppScope(
  repository: repository,
  formFactor: formFactor,
  child: MaterialApp(home: CalendarPage(store: store)),
);

/// 内容左右滑切段：fling 后等分页落定 + 胶囊滚入动画。
Future<void> _swipePage(WidgetTester tester, double dx) async {
  await tester.fling(find.byType(PageView), Offset(dx, 0), 1000);
  // PageScrollPhysics 弹簧落定是渐近的，单帧跳 650ms 时页码
  // 可能还没贴齐目标页（邻页文字仍在屏外不可命中）；分帧泵
  // 足够时长等弹簧真正停稳再断言。
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

Future<void> _refresh(WidgetTester tester) async {
  await tester.tap(find.byTooltip('刷新'));
  await _settle(tester);
}

void main() {
  testWidgets('force 刷新返回空页时保留旧数据并提示，不进空状态', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.textContaining('今日上新'), findsWidgets);

    repository.mode = _Mode.empty;
    await _refresh(tester);

    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
    expect(find.text('当前站源暂无带上线日期的新剧'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('force 刷新全部报错时保留旧数据并提示', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    repository.mode = _Mode.error;
    await _refresh(tester);

    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
    expect(find.text('新剧日历加载失败'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('force 刷新只回无日期条目时保留旧数据', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    repository.mode = _Mode.undated;
    await _refresh(tester);

    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('无日期的剧'), findsNothing);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('部分页失败时新旧合并，旧条目不被刷掉', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    repository.mode = _Mode.partial;
    await _refresh(tester);

    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('今日新剧乙'), findsOneWidget);
    expect(find.text('部分刷新失败，已保留上次数据'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('刷新中保留胶囊与旧列表，连点不叠发请求', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);
    final callsBefore = repository.catalogCalls;

    repository.mode = _Mode.empty;
    repository.gate = Completer<void>();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();

    // 刷新中：胶囊和旧列表都在，只多一条刷新指示。
    expect(find.textContaining('今日上新'), findsWidgets);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final callsDuring = repository.catalogCalls;
    expect(callsDuring, greaterThan(callsBefore));

    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(repository.catalogCalls, callsDuring);

    repository.gate!.complete();
    repository.gate = null;
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('即将上线接预约榜真数据：预计日期与预约人数，去重优先', (tester) async {
    final repository = _CalendarRepository();
    final future = DateTime.now().add(const Duration(days: 3));
    String two(int v) => v.toString().padLeft(2, '0');
    final futureDate =
        '${future.year}-${two(future.month)}-${two(future.day)}';
    repository.subscribeItems = [
      RankingItem(
        1,
        Drama(
          id: 'hongguo:soon',
          source: 'hongguo',
          title: '预约榜新剧',
          category: '古代',
          onlineDate: futureDate,
          releaseStatus: 'upcoming',
        ),
        metric: '681.9万人预约 · 预计${future.month}月${future.day}日上线',
        metricType: 'expect',
      ),
      RankingItem(
        2,
        const Drama(
          id: 'hongguo:vague',
          source: 'hongguo',
          title: '模糊预计新剧',
          category: '闪婚',
          releaseStatus: 'upcoming',
        ),
        metric: '158.8万人预约 · 预计2月上线',
        metricType: 'expect',
      ),
    ];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    await tester.tap(find.textContaining('即将上线'));
    await _settle(tester);
    expect(find.text('预约榜新剧'), findsOneWidget);
    expect(find.textContaining('681.9万人预约'), findsOneWidget);
    // 无确切日期的预约条目也进即将上线，保留预计文案不硬凑日期。
    expect(find.text('模糊预计新剧'), findsOneWidget);
    expect(find.textContaining('预计2月上线'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('首次加载真无数据才进空状态', (tester) async {
    final repository = _CalendarRepository()..mode = _Mode.empty;
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('当前站源暂无带上线日期的新剧'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('首次加载全部失败进错误页而不是空状态', (tester) async {
    final repository = _CalendarRepository()..mode = _Mode.error;
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('新剧日历加载失败'), findsOneWidget);
    expect(find.text('当前站源暂无带上线日期的新剧'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('日历请求限并发 4，多页多分类不全量齐发', (tester) async {
    final repository = _CalendarRepository()
      ..kindCategories = true
      ..gate = Completer<void>();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    // 5 页目录 + 6 分类×2 页共 17 个目录请求，闸门未开时
    // 同时在途的目录请求不超过 4，其余排队未发出。
    expect(repository.maxActiveCatalog, lessThanOrEqualTo(4));
    expect(repository.catalogCalls, lessThanOrEqualTo(4));

    repository.gate!.complete();
    repository.gate = null;
    await _settle(tester);
    await _settle(tester);
    expect(repository.catalogCalls, 17);
    expect(repository.maxActiveCatalog, lessThanOrEqualTo(4));
    expect(find.text('今日新剧甲'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('日历总超时 20 秒截止，保留旧数据不无限转圈', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    repository.mode = _Mode.empty;
    repository.gate = Completer<void>();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
    repository.gate!.complete();
    repository.gate = null;
    await _settle(tester);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('占槽请求永不返回：超时回收槽位，后续 force 刷新不永久排队', (
    tester,
  ) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    // 目录请求挂死（闸门永不打开）：4 个槽被占满、其余排队。
    // 旧实现 acquire 无截止、占槽不回收，下一轮刷新在分类
    // 任务处永久排队，_busy 永不复位，本用例会挂满超时。
    repository.gate = Completer<void>();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('今日新剧甲'), findsOneWidget);
    // 首轮 5 页 + 挂死轮占槽 4 页；排队的第 5 页在截止后
    // 拿到转交槽位也必须直接放弃、不新发挂死请求（否则它
    // 的超时定时器悬空到测试结束，timersPending 断言红）。
    expect(repository.catalogCalls, 9);

    // 站源恢复（新请求不再挂死）后 force 刷新必须能拿到槽
    // 并完成，而不是被上一轮泄漏的槽位永久堵住。
    repository.gate = null;
    repository.pageOneItems = [_dated('c', '今日新剧丙')];
    await _refresh(tester);
    await _settle(tester);
    expect(find.text('今日新剧丙'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('切源后日历弃旧源数据按新源重载', (tester) async {
    if (!allSourcesEnabled) return;
    final repository = _CalendarRepository();
    final store = await openStore({'transformed': true, 'configLoaded': true});
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    await store.setSource('hanxiaoquan');
    await _settle(tester);
    await _settle(tester);
    expect(find.text('新源新剧'), findsOneWidget);
    expect(find.text('今日新剧甲'), findsNothing);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
  testWidgets('段/类型胶囊横滑行，点选与内容左右滑切段互相同步', (tester) async {
    final repository = _CalendarRepository()
      ..pageOneItems = [
        _entry('t1', '今日真人甲'),
        _entry('t2', '今日漫剧甲', category: '漫剧'),
        _entry('y1', '昨日真人甲', offset: -1),
        _entry('f1', '未来真人甲', offset: 3),
      ];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    // 胶囊是横滑行不是 Wrap，内容是分页器。
    expect(find.byType(PageView), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      ),
      findsWidgets,
    );
    expect(find.text('今日真人甲').hitTestable(), findsOneWidget);

    // 类型筛选只作用当前段。
    await tester.tap(find.text('漫剧 · 1'));
    await _settle(tester);
    expect(find.text('今日漫剧甲').hitTestable(), findsOneWidget);
    expect(find.text('今日真人甲').hitTestable(), findsNothing);
    await tester.tap(find.text('全部'));
    await _settle(tester);
    expect(find.text('今日真人甲').hitTestable(), findsOneWidget);

    // 点胶囊 animateToPage 到即将上线。
    await tester.tap(find.text('即将上线 · 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);
    expect(find.text('即将上线 1 部').hitTestable(), findsOneWidget);

    // 左右滑切段，胶囊选中态跟随。
    await _swipePage(tester, 500);
    expect(find.text('昨日真人甲').hitTestable(), findsOneWidget);
    final weekChip = tester.widget<ChoiceChip>(
      find.ancestor(
        of: find.text('近7天上新 · 3'),
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(weekChip.selected, isTrue);

    await _swipePage(tester, -500);
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);
    // 末段再左滑不越界、不崩。
    await _swipePage(tester, -500);
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('刷新后当前段消失：页码同步不越界并落回有数据的段', (tester) async {
    final repository = _CalendarRepository()
      ..pageOneItems = [
        _entry('t1', '今日真人甲'),
        _entry('y1', '昨日真人甲', offset: -1),
        _entry('f1', '未来真人甲', offset: 3),
      ];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    await tester.tap(find.text('即将上线 · 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);

    // 即将上线段整段消失（段数 3 -> 2，当前页码原本在末页）。
    repository.pageOneItems = [
      _entry('t1', '今日真人甲'),
      _entry('y1', '昨日真人甲', offset: -1),
    ];
    await _refresh(tester);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
    expect(find.textContaining('即将上线'), findsNothing);
    expect(find.text('今日真人甲').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 同步后仍可滑切到近7天。
    await _swipePage(tester, -500);
    expect(find.text('昨日真人甲').hitTestable(), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('窄屏多段：滑到末段时选中胶囊自动滚入可见', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _CalendarRepository()
      ..pageOneItems = [
        _entry('t1', '今日真人甲'),
        _entry('y1', '昨日真人甲', offset: -1),
        _entry('d1', '十天前真人甲', offset: -10),
        _entry('f1', '未来真人甲', offset: 3),
      ];
    final store = await openStore();
    await store.toggleFavorite(_entry('m1', '我的追剧甲'));
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('我的追剧 · 1'), findsOneWidget);

    // 今日 -> 近7天 -> 近14天 -> 即将上线 -> 我的追剧。
    for (var i = 0; i < 4; i++) {
      await _swipePage(tester, -500);
    }
    expect(find.text('追剧 1 部').hitTestable(), findsOneWidget);
    final chipCenter = tester.getCenter(find.text('我的追剧 · 1'));
    expect(chipCenter.dx, inInclusiveRange(0, 360));
    expect(tester.takeException(), isNull);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('连点胶囊后守卫不残留，手指滑切照常', (tester) async {
    final repository = _CalendarRepository()
      ..pageOneItems = [
        _entry('t1', '今日真人甲'),
        _entry('y1', '昨日真人甲', offset: -1),
        _entry('d1', '十天前真人甲', offset: -10),
        _entry('f1', '未来真人甲', offset: 3),
      ];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日真人甲').hitTestable(), findsOneWidget);

    // 连点胶囊：滑向即将上线中途改点今日上新，旧一轮
    // animate 的完成释放不能清掉新一轮守卫，最终停在今日。
    await tester.tap(find.text('即将上线 · 1'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('今日上新 · 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('今日真人甲').hitTestable(), findsOneWidget);

    // 再点到末段落定后手指右滑照常切到近14天，守卫没有
    // 卡住滑切（到达回调不清守卫、靠发起方释放也不残留）。
    await tester.tap(find.text('即将上线 · 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);
    await _swipePage(tester, 500);
    expect(find.text('十天前真人甲').hitTestable(), findsOneWidget);
    final fortnightChip = tester.widget<ChoiceChip>(
      find.ancestor(
        of: find.text('近14天 · 3'),
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(fortnightChip.selected, isTrue);
    await _swipePage(tester, -500);
    expect(find.text('未来真人甲').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('TV 不分页：胶囊点选切段，首胶囊 autofocus', (tester) async {
    final repository = _CalendarRepository()
      ..pageOneItems = [
        _entry('t1', '今日真人甲'),
        _entry('f1', '未来真人甲', offset: 3),
      ];
    final store = await openStore();
    await tester.pumpWidget(
      _app(repository, store, formFactor: FormFactor.television),
    );
    await _settle(tester);
    expect(find.byType(PageView), findsNothing);
    final firstChip = tester.widget<ChoiceChip>(
      find.ancestor(
        of: find.text('今日上新 · 1'),
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(firstChip.autofocus, isTrue);
    await tester.tap(find.text('即将上线 · 1'));
    await _settle(tester);
    expect(find.text('未来真人甲'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

}
