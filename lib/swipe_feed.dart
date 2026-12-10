import 'dart:math';

import 'models.dart';

/// 刷一刷随机池：同站同 id 去重后洗牌，刷过的短期内不重复出现。

List<Drama> dedupeDramas(Iterable<Drama> items) {
  final seen = <String>{};
  return [
    for (final drama in items)
      if (drama.id.isNotEmpty && seen.add('${drama.source}:${drama.id}')) drama,
  ];
}

List<Drama> shuffledDramas(Iterable<Drama> items, Random random) =>
    dedupeDramas(items)..shuffle(random);

/// 把新一批洗牌后接在池尾；与池中已有（含已刷过）重复的丢弃，
/// 保证一轮里同一部剧只出现一次。返回实际接上的条数。
int appendShuffled(List<Drama> pool, Iterable<Drama> incoming, Random random) {
  final known = {for (final drama in pool) '${drama.source}:${drama.id}'};
  final batch = [
    for (final drama in dedupeDramas(incoming))
      if (known.add('${drama.source}:${drama.id}')) drama,
  ]..shuffle(random);
  pool.addAll(batch);
  return batch.length;
}

/// 池子刷完且拉不到新内容时，把整池重新洗牌接上继续刷；
/// 避开尾部最近几条，避免刚看完又立刻撞上。
int reshufflePool(List<Drama> pool, Random random) {
  if (pool.length < 2) return 0;
  final tail = pool.length >= 3 ? pool.sublist(pool.length - 3) : const [];
  final batch = [...pool]..shuffle(random);
  final avoid = {for (final drama in tail) drama.id};
  batch.sort((a, b) {
    final aTail = avoid.contains(a.id) ? 1 : 0;
    final bTail = avoid.contains(b.id) ? 1 : 0;
    return aTail.compareTo(bTail);
  });
  pool.addAll(batch);
  return batch.length;
}
