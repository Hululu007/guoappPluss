import 'dart:async';

import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  final a = drama('a'), b = drama('b'), c = drama('c');

  DramaFeed feedOf(DramaFeed feed) {
    addTearDown(feed.dispose);
    return feed;
  }

  test('stale cache shows first, then the first page replaces it', () async {
    final first = Completer<CatalogPage>();
    final feed = feedOf(
      DramaFeed(
        cached: () async => CatalogPage([a], page: 7, hasMore: true),
        load: (page, force) => first.future,
      ),
    );
    final reload = feed.reload();
    await pumpEventQueue();
    expect(feed.items, [a]);
    expect(feed.loading, isTrue);

    first.complete(CatalogPage([b], hasMore: true));
    await reload;
    expect(feed.items, [b]);
    expect(feed.loading, isFalse);
  });

  test('fresh cache skips the network and continues its page', () async {
    final pages = <int>[];
    final feed = feedOf(
      DramaFeed(
        cached: () async =>
            CatalogPage([a], page: 7, hasMore: true, fresh: true),
        load: (page, force) async {
          pages.add(page);
          return CatalogPage([b], page: page);
        },
      ),
    );
    await feed.reload();
    expect(pages, isEmpty);
    await feed.loadMore();
    expect(pages, [8]);
    expect(feed.items, [a, b]);
    expect(feed.hasMore, isFalse);
  });

  test('forced reloads skip the cache', () async {
    final forced = <bool>[];
    final feed = feedOf(
      DramaFeed(
        cached: () async => CatalogPage([a], fresh: true),
        load: (page, force) async {
          forced.add(force);
          return CatalogPage([b]);
        },
      ),
    );
    await feed.reload(force: true);
    expect(forced, [true]);
    expect(feed.items, [b]);
  });

  test('pages merge without repeats and a warning retries its page', () async {
    final pages = <int>[];
    final feed = feedOf(
      DramaFeed(
        load: (page, force) async {
          pages.add(page);
          return page == 1
              ? CatalogPage([a, b], hasMore: true)
              : CatalogPage([b, c], page: 2, warning: '部分失败');
        },
      ),
    );
    await feed.reload();
    await feed.loadMore();
    expect(feed.items, [a, b, c]);
    expect(feed.error, '部分失败');
    expect(feed.hasMore, isTrue);
    expect(feed.canLoadMore, isFalse);

    await feed.loadMore();
    expect(pages, [1, 2, 2]);
  });

  test('cumulative feeds replace their items with each answer', () async {
    final feed = feedOf(
      DramaFeed(
        cumulative: true,
        load: (page, force) async =>
            CatalogPage(page == 1 ? [a] : [a, b], hasMore: page == 1),
      ),
    );
    await feed.reload();
    await feed.loadMore();
    expect(feed.items, [a, b]);
  });

  test('an older answer never overwrites a newer reload', () async {
    final answers = <Completer<CatalogPage>>[];
    final feed = feedOf(
      DramaFeed(
        load: (page, force) {
          answers.add(Completer());
          return answers.last.future;
        },
      ),
    );
    final older = feed.reload();
    final newer = feed.reload();
    answers[1].complete(CatalogPage([b]));
    await newer;
    answers[0].complete(CatalogPage([a]));
    await older;
    expect(feed.items, [b]);
  });

  test('an empty refresh page keeps the previous items', () async {
    var empty = false;
    final feed = feedOf(
      DramaFeed(
        load: (page, force) async => empty
            ? CatalogPage(const [], warning: '部分失败')
            : CatalogPage([a, b], hasMore: true),
      ),
    );
    await feed.reload();
    expect(feed.items, [a, b]);

    empty = true;
    await feed.reload(force: true);
    expect(feed.items, [a, b]);
    expect(feed.error, '部分失败');
    expect(feed.hasMore, isTrue);
  });

  test('an empty cumulative answer keeps the previous items', () async {
    final feed = feedOf(
      DramaFeed(
        cumulative: true,
        load: (page, force) async =>
            page == 1 ? CatalogPage([a], hasMore: true) : CatalogPage(const []),
      ),
    );
    await feed.reload();
    await feed.loadMore();
    expect(feed.items, [a]);
  });

  test('first load failure auto-retries until data appears', () async {
    var calls = 0;
    final feed = feedOf(
      DramaFeed(
        autoRetryDelays: const [Duration.zero, Duration.zero],
        load: (page, force) async {
          calls++;
          if (calls < 3) throw StateError('冷启动失败');
          return CatalogPage([a]);
        },
      ),
    );
    await feed.reload();
    expect(calls, 3);
    expect(feed.items, [a]);
    expect(feed.error, isEmpty);
    expect(feed.loading, isFalse);
  });

  test('context canceled retries extra and never shows English', () async {
    var calls = 0;
    final feed = feedOf(
      DramaFeed(
        autoRetryDelays: const [Duration.zero, Duration.zero, Duration.zero],
        load: (page, force) async {
          calls++;
          throw StateError('context canceled');
        },
      ),
    );
    await feed.reload();
    expect(calls, 4);
    expect(feed.error, '站源响应被中断，请重试');
  });

  test('clean empty first page does not auto-retry', () async {
    var calls = 0;
    final feed = feedOf(
      DramaFeed(
        autoRetryDelays: const [Duration.zero, Duration.zero],
        load: (page, force) async {
          calls++;
          return CatalogPage(const []);
        },
      ),
    );
    await feed.reload();
    expect(calls, 1);
    expect(feed.items, isEmpty);
  });

  test('a failure is shown until the next reload succeeds', () async {
    var fail = true;
    final feed = feedOf(
      DramaFeed(
        autoRetryDelays: const [Duration.zero],
        load: (page, force) async =>
            fail ? throw StateError('网络错误') : CatalogPage([a]),
      ),
    );
    await feed.reload();
    expect(feed.items, isEmpty);
    expect(feed.error, contains('网络错误'));

    fail = false;
    await feed.reload(force: true);
    expect(feed.error, isEmpty);
    expect(feed.items, [a]);
  });
}
