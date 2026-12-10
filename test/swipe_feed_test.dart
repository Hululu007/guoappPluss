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
}
