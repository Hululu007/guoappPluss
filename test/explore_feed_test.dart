import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Future<ExploreFeed> _open(
  FakeRepository repository, [
  Future<void> Function(LocalStore store)? prepare,
  Map<String, Object> initial = const {},
]) async {
  final store = await openStore(initial);
  await prepare?.call(store);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

List<String> _titles(ExploreFeed explore) => [
  for (final item in explore.items) item.title,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hongguo opens on picks with the first one featured', () async {
    final explore = await _open(FakeRepository());
    expect(explore.source?.id, 'hongguo');
    expect(
      [for (final tab in explore.tabs) tab.id],
      [recommendTab.id, '', 'short_play', 'local:未分类'],
    );
    expect(explore.recommending, isTrue);
    expect(explore.featured?.title, '推荐剧一');
    // 顶部轮播最多 5 张：fake 只有 3 条，全进轮播，
    // 下方网格不再重复展示（items 已扣除轮播位）。
    expect(
      [for (final item in explore.featureds) item.title],
      ['推荐剧一', '推荐剧二', '推荐剧三'],
    );
    expect(_titles(explore), isEmpty);
  });

  test('recent watching takes the lead on the first tab only', () async {
    final explore = await _open(
      FakeRepository(),
      (store) => store.saveWatch(watching(drama('w'), episode: 4)),
    );
    expect(explore.resume?.episode, 4);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.resume, isNull);
    expect(_titles(explore), ['分类short_play']);
  });

  test('disabling explore banner hides resume and featured cards', () async {
    final explore = await _open(FakeRepository(), (store) async {
      await store.setExploreBanner(false);
      await store.saveWatch(watching(drama('w'), episode: 4));
    });
    expect(explore.resume, isNull);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(true);
    expect(explore.resume?.episode, 4);

    await explore.store.clearHistory();
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), isEmpty);

    await explore.store.setExploreBanner(false);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);
  });

  test(
    'a visited tab comes back with its list, without asking again',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      final picks = explore.feed;
      final requests = repository.recommendRequests.length;

      explore.select('short_play');
      await pumpEventQueue();
      expect(_titles(explore), ['分类short_play']);

      explore.select(recommendTab.id);
      expect(explore.feed, same(picks));
      expect(explore.featured?.title, '推荐剧一');
      expect(_titles(explore), isEmpty);
      await pumpEventQueue();
      expect(repository.recommendRequests.length, requests);
    },
  );

  test('refresh forces the current tab only', () async {
    final repository = FakeRepository();
    final explore = await _open(repository);
    await explore.refresh();
    expect(repository.recommendRequests.last, (more: false, force: true));

    explore.select('short_play');
    await pumpEventQueue();
    await explore.refresh();
    expect(
      repository.catalogRequests.where((request) => request.endsWith('!')),
      ['hongguo|short_play||1!'],
    );
  });

  test(
    'neighbors of a loaded tab are fetched ahead on their own lane',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      // 预取左右各 2 个邻 tab：全部与真人剧都已提前拉好。
      expect(repository.catalogRequests, [
        'hongguo|||1',
        'hongguo|short_play||1',
      ]);

      explore.select('');
      expect(explore.feed!.loading, isFalse);
      expect(_titles(explore), ['分类']);
      await pumpEventQueue();
      // 切到全部后邻 tab 都已预取过，不再重复请求。
      expect(repository.catalogRequests, [
        'hongguo|||1',
        'hongguo|short_play||1',
      ]);
      expect(repository.catalogLanes, ['ahead', 'ahead']);
    },
  );

  test('ranking boards of this source follow all, with their ranks', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
        RankingBoard(id: 'huangdou-all', source: 'huangdou', name: '总榜'),
      ];
    final explore = await _open(repository);
    final tabs = explore.tabs;
    expect(
      [for (final tab in tabs) tab.name],
      ['推荐', '全部', '总热播榜', '真人剧', '未分类'],
    );
    expect(explore.resume, isNull);

    explore.select(tabs[2].id);
    await pumpEventQueue();
    expect(explore.featured, isNull);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
    await explore.feed!.loadMore();
    expect(
      [for (final item in explore.items) explore.rankOf(item)],
      [1, 2, 3, 4],
    );
    await explore.refresh();
    expect(repository.rankingRequests, [
      'hongguo-hot|1',
      'hongguo-hot|2',
      'hongguo-hot|1!',
    ]);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.rankOf(explore.items.single), isNull);
  });

  test('turning the source off moves on, then back when it returns', () async {
    late LocalStore store;
    // 关红果只在变身+载入配置后允许（零配置默认只红果、
    // 不能关成无站源死路）。
    final explore = await _open(
      FakeRepository(),
      (value) async {
        store = value;
      },
      {'transformed': true, 'configLoaded': true},
    );
    await store.setSourceEnabled('hongguo', false);
    await pumpEventQueue();
    expect(explore.source?.id, allSourcesEnabled ? 'hanxiaoquan' : null);
    expect(explore.feed == null, !allSourcesEnabled);

    await store.setSourceEnabled('hongguo', true);
    await pumpEventQueue();
    expect(explore.source?.id, 'hongguo');
    expect(explore.featured?.title, '推荐剧一');
  });

  test('loaded and updated dramas refresh saved records', () async {
    final repository = FakeRepository();
    late LocalStore store;
    final explore = await _open(repository, (value) async {
      store = value;
      await store.toggleFavorite(drama('r1', title: '旧名'));
    });
    expect(store.favorites.single.title, '推荐剧一');

    repository.catalogUpdates.publish(drama('r2', title: '新名'));
    await pumpEventQueue();
    expect(
      [for (final item in explore.featureds) item.title],
      ['推荐剧一', '新名', '推荐剧三'],
    );
  });

  test(
    'switching sources does not reuse cached resume from another source',
    () async {
      if (!allSourcesEnabled) return;
      late LocalStore store;
      // 非红果站源须变身+载入配置后才可切换（零配置只红果）。
      final explore = await _open(
        FakeRepository(),
        (value) async {
          store = value;
          await store.setSource('hanxiaoquan');
          await store.saveWatch(
            watching(drama('h1', source: 'hanxiaoquan'), episode: 3),
          );
        },
        {'transformed': true, 'configLoaded': true},
      );
      expect(explore.source?.id, 'hanxiaoquan');
      expect(explore.resume?.drama.source, 'hanxiaoquan');

      await store.setSource('guipian');
      await pumpEventQueue();
      expect(explore.source?.id, 'guipian');
      expect(explore.resume, isNull);
    },
  );
}
