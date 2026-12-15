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

class _CalendarRepository extends FakeRepository {
  _Mode mode = _Mode.dated;
  int catalogCalls = 0;
  int activeCatalog = 0;
  int maxActiveCatalog = 0;
  bool kindCategories = false;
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
            ? [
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

Widget _app(_CalendarRepository repository, LocalStore store) => AppScope(
  repository: repository,
  formFactor: FormFactor.phone,
  child: MaterialApp(home: CalendarPage(store: store)),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

Future<void> _refresh(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.refresh_rounded));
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
  });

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
  });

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
  });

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
  });

  testWidgets('刷新中保留胶囊与旧列表，连点不叠发请求', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);
    final callsBefore = repository.catalogCalls;

    repository.mode = _Mode.empty;
    repository.gate = Completer<void>();
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pump();

    // 刷新中：胶囊和旧列表都在，只多一条刷新指示。
    expect(find.textContaining('今日上新'), findsWidgets);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final callsDuring = repository.catalogCalls;
    expect(callsDuring, greaterThan(callsBefore));

    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pump();
    expect(repository.catalogCalls, callsDuring);

    repository.gate!.complete();
    repository.gate = null;
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);
    expect(find.text('刷新失败，显示上次数据'), findsOneWidget);
  });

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
  });

  testWidgets('首次加载真无数据才进空状态', (tester) async {
    final repository = _CalendarRepository()..mode = _Mode.empty;
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('当前站源暂无带上线日期的新剧'), findsOneWidget);
  });

  testWidgets('首次加载全部失败进错误页而不是空状态', (tester) async {
    final repository = _CalendarRepository()..mode = _Mode.error;
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('新剧日历加载失败'), findsOneWidget);
    expect(find.text('当前站源暂无带上线日期的新剧'), findsNothing);
  });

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
  });

  testWidgets('日历总超时 20 秒截止，保留旧数据不无限转圈', (tester) async {
    final repository = _CalendarRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);
    expect(find.text('今日新剧甲'), findsOneWidget);

    repository.mode = _Mode.empty;
    repository.gate = Completer<void>();
    await tester.tap(find.byIcon(Icons.refresh_rounded));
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
  });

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
  });
}
