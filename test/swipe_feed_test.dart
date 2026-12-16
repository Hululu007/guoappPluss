import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/swipe_feed.dart';

Drama drama(String id, {String source = 'hongguo'}) =>
    Drama(id: id, source: source, title: id);

void main() {
  test('洗牌去重：同站同 id 只留一份，不同站同 id 都留', () {
    final pool = shuffledDramas([
      drama('a'),
      drama('a'),
      drama('b'),
      drama('a', source: 'other'),
    ], Random(1));
    expect(pool.length, 3);
    expect(pool.map((d) => '${d.source}:${d.id}').toSet().length, 3);
  });

  test('续池不与已刷过的重复', () {
    final pool = shuffledDramas([drama('a'), drama('b')], Random(1));
    final added = appendShuffled(pool, [
      drama('a'),
      drama('c'),
      drama('c'),
      drama('d'),
    ], Random(2));
    expect(added, 2);
    expect(pool.map((d) => d.id).toSet(), {'a', 'b', 'c', 'd'});
  });

  test('整池重洗接上继续刷，尾部最近几条不排最前', () {
    final pool = [for (var i = 0; i < 10; i++) drama('$i')];
    final added = reshufflePool(pool, Random(3));
    expect(added, 10);
    expect(pool.length, 20);
    expect(pool.sublist(10).map((d) => d.id).toSet().length, 10);
    expect({'7', '8', '9'}.contains(pool[10].id), isFalse);
  });

  test('池太小不重洗', () {
    final pool = [drama('a')];
    expect(reshufflePool(pool, Random(1)), 0);
    expect(pool.length, 1);
  });

  test('刷一刷分类口径：真人/漫剧/AI互不串池', () {
    bool m(SwipePoolKind k, String c) => swipeCategoryMatches(k, c);
    // 真人只真人拍摄
    expect(m(SwipePoolKind.live, '真人剧'), isTrue);
    expect(m(SwipePoolKind.live, 'AI真人'), isFalse);
    expect(m(SwipePoolKind.live, '真人漫剧'), isFalse);
    expect(m(SwipePoolKind.live, '漫剧'), isFalse);
    // 漫剧只动画漫剧，AI不塞漫剧
    expect(m(SwipePoolKind.comic, '漫剧'), isTrue);
    expect(m(SwipePoolKind.comic, '动漫'), isTrue);
    expect(m(SwipePoolKind.comic, 'AI剧'), isFalse);
    expect(m(SwipePoolKind.comic, 'AI 剧'), isFalse);
    expect(m(SwipePoolKind.comic, 'AI漫剧'), isFalse);
    expect(m(SwipePoolKind.comic, 'AI短剧'), isFalse);
    expect(m(SwipePoolKind.comic, '真人剧'), isFalse);
    // AI只进AI池
    expect(m(SwipePoolKind.ai, 'AI剧'), isTrue);
    expect(m(SwipePoolKind.ai, 'AI漫剧'), isTrue);
    expect(m(SwipePoolKind.ai, 'AI真人'), isTrue);
    expect(m(SwipePoolKind.ai, '漫剧'), isFalse);
    expect(m(SwipePoolKind.ai, '真人剧'), isFalse);
    // 推荐不限
    expect(m(SwipePoolKind.recommend, 'AI剧'), isTrue);
    expect(m(SwipePoolKind.recommend, ''), isTrue);
  });

  test('条目二次核对：明确别类丢弃，题材名信任分类源', () {
    expect(swipeItemBelongs(SwipePoolKind.comic, 'AI剧'), isFalse);
    expect(swipeItemBelongs(SwipePoolKind.comic, '真人剧'), isFalse);
    expect(swipeItemBelongs(SwipePoolKind.comic, '漫剧'), isTrue);
    expect(swipeItemBelongs(SwipePoolKind.comic, '霸总'), isTrue);
    expect(swipeItemBelongs(SwipePoolKind.comic, ''), isTrue);
    expect(swipeItemBelongs(SwipePoolKind.live, 'AI真人'), isFalse);
    expect(swipeItemBelongs(SwipePoolKind.ai, 'AI漫剧'), isTrue);
    expect(swipeItemBelongs(SwipePoolKind.ai, '漫剧'), isFalse);
  });

  test('尾部重洗不动当前与下一条，尾部混批不按原顺序', () {
    final pool = [for (var i = 0; i < 20; i++) drama('$i')];
    shufflePoolTail(pool, 1, Random(7));
    expect(pool[0].id, '0');
    expect(pool[1].id, '1');
    expect(pool.map((d) => d.id).toSet().length, 20);
    expect(pool.sublist(2).map((d) => d.id).toList(),
        isNot([for (var i = 2; i < 20; i++) '$i']));
  });

  test('推荐加权随机：去重且全收，权重随得分单调', () {
    final pool = <Drama>[];
    final added = appendWeighted(
      pool,
      [drama('a'), drama('a'), drama('b'), drama('c')],
      Random(3),
      (d) => d.id == 'a' ? 3 : 0,
    );
    expect(added, 3);
    expect(pool.map((d) => d.id).toSet(), {'a', 'b', 'c'});
    expect(swipeWeight(3), greaterThan(swipeWeight(0)));
    expect(swipeWeight(0), greaterThan(swipeWeight(-3)));
  });
}
