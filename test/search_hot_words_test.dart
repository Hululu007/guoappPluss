import 'package:duanju_app/catalog_sort.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _hotBoard = RankingBoard(
  id: 'hongguo-rank:all:ranklist_hot_search_sc',
  source: 'hongguo',
  name: '热搜榜',
  group: 'all',
  groupName: '全部',
);

class _HotRepository extends FakeRepository {
  bool failRankings = false;
  List<String> hotTitles = const ['热搜剧甲', '热搜剧乙'];

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    if (failRankings) throw AppFailure('热搜榜挂了');
    return RankingPage(
      items: [
        for (final (index, title) in hotTitles.indexed)
          RankingItem(index + 1, drama('hot$index', title: title)),
      ],
      page: page,
    );
  }
}

Widget _app(_HotRepository repository, LocalStore store) => AppScope(
  repository: repository,
  formFactor: FormFactor.phone,
  child: MaterialApp(
    home: SearchPage(
      store: store,
      source: const SourceSite(
        'hongguo',
        '红果',
        '',
        pagedSearch: true,
        searchSuggestions: true,
      ),
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

void main() {
  test('联想高亮只标字面命中，拼音输入不猜汉字', () {
    expect(suggestionHighlightRanges('霸道总裁爱上我', '总裁'), [(2, 4)]);
    expect(suggestionHighlightRanges('ABCabc', 'abc'), [(0, 3), (3, 6)]);
    // 拼音守卫：zongcai 命中中文联想也不乱标。
    expect(suggestionHighlightRanges('霸道总裁', 'zongcai'), isEmpty);
    expect(suggestionHighlightRanges('霸道总裁', '  '), isEmpty);
    expect(suggestionHighlightRanges('', '总裁'), isEmpty);
  });

  test('热搜榜挑选只认当前源声明的热搜榜，优先全部组', () {
    const human = RankingBoard(
      id: 'hongguo-rank:human:human_hot_search',
      source: 'hongguo',
      name: '热搜榜',
      group: 'human',
      groupName: '真人剧',
    );
    const otherSource = RankingBoard(
      id: 'other-rank:all:hot_search',
      source: 'other',
      name: '热搜榜',
      group: 'all',
    );
    const hotPlay = RankingBoard(
      id: 'hongguo-rank:all:ranklist_hot_play_sc',
      source: 'hongguo',
      name: '热播榜',
      group: 'all',
    );
    expect(
      pickHotSearchBoard([human, otherSource, hotPlay, _hotBoard], 'hongguo'),
      _hotBoard,
    );
    expect(pickHotSearchBoard([human], 'hongguo'), human);
    // 热播榜不是热搜榜，无热搜声明时不拿它凑数。
    expect(pickHotSearchBoard([hotPlay, otherSource], 'hongguo'), isNull);
    expect(pickHotSearchBoard(const [], 'hongguo'), isNull);
  });

  test('热搜词取榜单标题去重限量', () {
    final page = RankingPage(
      items: [
        RankingItem(1, drama('a', title: ' 甲 ')),
        RankingItem(2, drama('b', title: '甲')),
        RankingItem(3, drama('c', title: '')),
        RankingItem(4, drama('d', title: '乙')),
      ],
    );
    expect(hotSearchWords(page), ['甲', '乙']);
    expect(hotSearchWords(page, limit: 1), ['甲']);
  });

  testWidgets('无历史时空态显示真热搜词，点击直接搜索', (tester) async {
    final repository = _HotRepository()..boardList = const [_hotBoard];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('热搜'), findsOneWidget);
    expect(find.text('热搜剧甲'), findsOneWidget);
    expect(find.text('最近搜索'), findsNothing);

    await tester.tap(find.text('热搜剧甲'));
    await _settle(tester);
    expect(
      repository.catalogRequests.any((request) => request.contains('热搜剧甲')),
      isTrue,
    );
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('热搜加载失败时保持干净空态，不报错不占位', (tester) async {
    final repository = _HotRepository()
      ..boardList = const [_hotBoard]
      ..failRankings = true;
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('热搜'), findsNothing);
    expect(find.textContaining('输入剧名或关键词'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('当前源没有热搜榜时不显示热搜区', (tester) async {
    final repository = _HotRepository();
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('热搜'), findsNothing);
    expect(find.textContaining('输入剧名或关键词'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets('热搜榜返回空时隐藏热搜区', (tester) async {
    final repository = _HotRepository()
      ..boardList = const [_hotBoard]
      ..hotTitles = const [];
    final store = await openStore();
    await tester.pumpWidget(_app(repository, store));
    await _settle(tester);

    expect(find.text('热搜'), findsNothing);
    expect(find.textContaining('输入剧名或关键词'), findsOneWidget);
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
