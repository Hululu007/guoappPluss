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

/// 刷一刷分类池：推荐不限；真人只收真人拍摄；漫剧只收动画漫剧；
/// AI 剧/AI 漫剧/AI 真人等 AI 生成内容只进 AI 池，不塞漫剧/真人。
enum SwipePoolKind { recommend, live, ai, comic }

String _swipeCategoryName(String raw) =>
    raw.replaceAll(RegExp(r'\s+'), '').toUpperCase();

bool swipeCategoryMatches(SwipePoolKind kind, String rawCategory) {
  final name = _swipeCategoryName(rawCategory);
  if (name.isEmpty) return kind == SwipePoolKind.recommend;
  final ai = name.contains('AI');
  return switch (kind) {
    SwipePoolKind.recommend => true,
    SwipePoolKind.live => name.contains('真人') && !name.contains('漫') && !ai,
    SwipePoolKind.comic =>
      (name.contains('漫剧') || name.contains('动漫')) &&
          !name.contains('真人') &&
          !ai,
    SwipePoolKind.ai => ai,
  };
}

int swipeCategoryRank(SwipePoolKind kind, String rawCategory) {
  final name = _swipeCategoryName(rawCategory);
  return switch (kind) {
    SwipePoolKind.recommend => 0,
    SwipePoolKind.live => name == '真人剧' ? 0 : (name == '真人' ? 1 : 2),
    SwipePoolKind.comic => name == '漫剧' ? 0 : (name == '动漫' ? 1 : 2),
    SwipePoolKind.ai => name == 'AI剧'
        ? 0
        : (name == 'AI短剧' ? 1 : (name == 'AI漫剧' ? 2 : 3)),
  };
}

/// 分类源拉回的条目二次核对：条目分类明确指向某一类时必须与池一致，
/// 题材名（如霸总/重生）不带类型信号时信任站源分类本身。
bool swipeItemBelongs(SwipePoolKind kind, String rawCategory) {
  if (kind == SwipePoolKind.recommend) return true;
  final name = _swipeCategoryName(rawCategory);
  if (name.isEmpty) return true;
  final explicit =
      name.contains('真人') ||
      name.contains('漫剧') ||
      name.contains('动漫') ||
      name.contains('AI') ||
      name == '短剧';
  if (!explicit) return true;
  return swipeCategoryMatches(kind, rawCategory);
}

/// 未刷尾部整段重洗：新一批与剩余旧条目混在一起，
/// 不按排行榜/目录顺序往下刷。keepThrough 之前的
/// 当前条与下一条（已预取详情）不动。
void shufflePoolTail(List<Drama> pool, int keepThrough, Random random) {
  final start = keepThrough + 1 < 0 ? 0 : keepThrough + 1;
  if (start >= pool.length - 1) return;
  final tail = pool.sublist(start)..shuffle(random);
  pool.replaceRange(start, pool.length, tail);
}

/// 历史题材得分转随机权重：得分越高越容易排前面，
/// 但仍是随机抽样，不是按得分/排行榜顺序排队。
double swipeWeight(double score) => exp(score.clamp(-3.0, 4.0).toDouble());

List<Drama> _weightedOrder(
  List<Drama> items,
  Random random,
  double Function(Drama drama) scoreOf,
) {
  final keyed = <(double, Drama)>[
    for (final drama in items)
      (
        pow(1.0 - random.nextDouble(), 1.0 / swipeWeight(scoreOf(drama)))
            .toDouble(),
        drama,
      ),
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final entry in keyed) entry.$2];
}

/// 推荐池续批：按历史题材加权随机接上，不按顺序排队。
int appendWeighted(
  List<Drama> pool,
  Iterable<Drama> incoming,
  Random random,
  double Function(Drama drama) scoreOf,
) {
  final known = {for (final drama in pool) '${drama.source}:${drama.id}'};
  final batch = [
    for (final drama in dedupeDramas(incoming))
      if (known.add('${drama.source}:${drama.id}')) drama,
  ];
  pool.addAll(_weightedOrder(batch, random, scoreOf));
  return batch.length;
}

/// 推荐池未刷尾部按历史题材加权随机重排（混批+对味）。
void reorderPoolTailWeighted(
  List<Drama> pool,
  int keepThrough,
  Random random,
  double Function(Drama drama) scoreOf,
) {
  final start = keepThrough + 1 < 0 ? 0 : keepThrough + 1;
  if (start >= pool.length - 1) return;
  final tail = _weightedOrder(pool.sublist(start), random, scoreOf);
  pool.replaceRange(start, pool.length, tail);
}

/// 推荐池首批：加权随机，不按首页/排行榜顺序。
List<Drama> weightedDramas(
  Iterable<Drama> items,
  Random random,
  double Function(Drama drama) scoreOf,
) => _weightedOrder(dedupeDramas(items), random, scoreOf);
