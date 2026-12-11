import '../models.dart';
import 'xiaozhi_search.dart';

/// 小智口味画像：把收藏、播放记录（看到哪/完播/弃剧）、搜索记录、
/// 明确说过的喜欢/不喜欢、推了被拒的剧，统计成可解释的权重。
/// 推荐不许盲推：没信号就老实冷启动，有信号就按权重排序并给出理由，
/// 明确不喜欢的题材硬避雷，宁可少推也不凑数。
class XiaozhiTasteProfile {
  XiaozhiTasteProfile._({
    required this.weights,
    required this.hardAvoids,
    required this.finishedBias,
    required this.lengthBias,
    required this.favoriteCount,
    required this.watchedCount,
    required this.finishedCount,
    required this.abandonedCount,
    required this.searchCount,
  });

  /// 题材/标签权重，正=爱看，负=少推。
  final Map<String, double> weights;

  /// 明确说过不喜欢的题材：候选带这个标签直接排除，不凑数。
  final Set<String> hardAvoids;

  /// >0 偏好已完结（完结党），<0 偏好连载追更。
  final double finishedBias;

  /// 集数偏好：short/medium/long 的权重。
  final Map<String, double> lengthBias;

  final int favoriteCount;
  final int watchedCount;
  final int finishedCount;
  final int abandonedCount;
  final int searchCount;

  bool get hasSignal =>
      weights.values.any((w) => w.abs() >= 1) || hardAvoids.isNotEmpty;

  /// 常见题材词表：搜索记录里只认这些词，剧名搜索不污染画像。
  static const knownTags = [
    '玄幻',
    '逆袭',
    '复仇',
    '穿越',
    '古装',
    '都市',
    '爱情',
    '悬疑',
    '重生',
    '系统',
    '战神',
    '总裁',
    '萌宝',
    '年代',
    '宫斗',
    '修仙',
    '甜宠',
    '虐恋',
    '先婚后爱',
    '追妻',
    '大女主',
    '爽剧',
    '闪婚',
    '离婚',
    '赘婿',
    '替身',
    '马甲',
    '打脸',
    '带球跑',
    '白月光',
    '无CP',
    '漫剧',
    '真人剧',
    '家庭',
    '伦理',
    '喜剧',
    '搞笑',
    '武侠',
    '仙侠',
    '科幻',
    '恐怖',
    '惊悚',
    '犯罪',
    '军旅',
    '乡村',
    '职场',
    '校园',
    '青春',
    '历史',
    '战争',
    '谍战',
    '探案',
    '美食',
    '萌娃',
    '团宠',
    '豪门',
    '婆媳',
    '种田',
    '末世',
    '灵异',
    '风水',
    '神医',
    '鉴宝',
    '直播',
    '电竞',
    '体育',
  ];

  static const _generic = {
    '',
    '短剧',
    '电视剧',
    '剧集',
    '全部',
    '其他',
    '未知',
    '热播',
    '热门',
    '推荐',
    '精选',
    '本地播放',
    '网址播放',
  };

  /// 一部剧的题材标签（分类拆分 + tags），去掉泛词。
  static List<String> tagsOf(Drama drama) {
    final tags = <String>{};
    for (final raw in [drama.category, ...drama.tags]) {
      for (final part in raw.split(RegExp(r'[,，、/|·\s]+'))) {
        final tag = part.trim();
        if (!_generic.contains(tag) && tag.length <= 8) tags.add(tag);
      }
    }
    return tags.toList();
  }

  static String _lengthBucket(int episodes) => switch (episodes) {
    <= 0 => '',
    <= 40 => 'short',
    <= 90 => 'medium',
    _ => 'long',
  };

  static const _lengthLabels = {
    'short': '集数短的',
    'medium': '集数适中的',
    'long': '长集数的',
  };

  factory XiaozhiTasteProfile.build({
    List<Drama> favorites = const [],
    List<WatchEntry> history = const [],
    List<String> recentSearches = const [],
    List<Drama> rejected = const [],
    Map<String, double> explicitLikes = const {},
    Map<String, double> explicitAvoids = const {},
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final weights = <String, double>{};
    final lengthBias = <String, double>{};
    var finishedBias = 0.0;
    var finishedCount = 0;
    var abandonedCount = 0;

    void add(Drama drama, double weight) {
      for (final tag in tagsOf(drama)) {
        weights[tag] = (weights[tag] ?? 0) + weight;
      }
    }

    void style(Drama drama, double weight) {
      if (const {'finished', 'completed'}.contains(drama.releaseStatus)) {
        finishedBias += weight;
      } else if (drama.releaseStatus == 'ongoing') {
        finishedBias -= weight;
      }
      final bucket = _lengthBucket(drama.episodes);
      if (bucket.isNotEmpty) {
        lengthBias[bucket] = (lengthBias[bucket] ?? 0) + weight;
      }
    }

    // 收藏：强信号，越新越重（favorites 已按新到旧排）。
    for (var i = 0; i < favorites.length; i++) {
      final weight = 3.0 / (1 + i * 0.08);
      add(favorites[i], weight);
      style(favorites[i], weight * 0.4);
    }

    // 播放记录：看得越深、越近、越完播，权重越高；早早弃掉的反着记。
    for (final entry in history.take(60)) {
      final drama = entry.drama;
      final ageDays = at.difference(entry.updatedAt).inDays;
      final recency = ageDays <= 0 ? 1.0 : 1 / (1 + ageDays / 30);
      final total = drama.episodes;
      final depth = total > 0
          ? (entry.episode / total).clamp(0.0, 1.0).toDouble()
          : (entry.episode.clamp(0, 50) / 50);
      final epProgress = entry.duration > 1
          ? (entry.position / entry.duration).clamp(0.0, 1.0).toDouble()
          : 0.0;
      final finishedSeries =
          total > 0 && entry.episode >= total && entry.finished;
      // 弃剧：只看了头两集、进度低、且放了好几天没再碰。
      final abandoned = entry.episode <= 2 && epProgress < 0.35 && ageDays >= 3;
      if (finishedSeries) {
        finishedCount++;
        add(drama, 3.2 * recency + 0.8);
        style(drama, 1.2 * recency);
      } else if (abandoned) {
        abandonedCount++;
        add(drama, -1.1 * recency);
      } else {
        final engagement = 0.4 + depth * 1.8 + epProgress * 0.4;
        add(drama, engagement * recency);
        style(drama, engagement * recency * 0.4);
      }
    }

    // 搜索记录：只抽题材词；“不要虐”这类是否定，记避雷不记喜欢。
    var searchHits = 0;
    for (var i = 0; i < recentSearches.length && i < 20; i++) {
      final query = XiaozhiSearch.fixHomophones(recentSearches[i].trim());
      if (query.isEmpty) continue;
      final weight = 1.3 / (1 + i * 0.15);
      final negated = RegExp(r'(不要|不看|不喜欢|讨厌|别来|拒绝)').hasMatch(query);
      var hit = false;
      for (final tag in knownTags) {
        if (!query.contains(tag)) continue;
        weights[tag] = (weights[tag] ?? 0) + (negated ? -weight : weight);
        hit = true;
      }
      if (!hit && !negated) {
        for (final entry in XiaozhiSearch.spokenTags.entries) {
          if (query.contains(entry.key)) {
            weights[entry.value] = (weights[entry.value] ?? 0) + weight;
            hit = true;
            break;
          }
        }
      }
      if (hit) searchHits++;
    }

    // 推了被拒：这部剧的题材降权，越近拒的越重；单次拒绝不硬封题材。
    for (var i = 0; i < rejected.length && i < 24; i++) {
      add(rejected[i], -1.2 / (1 + i * 0.2));
    }

    // 明确表态：权重最高，不喜欢的直接进硬避雷。
    explicitLikes.forEach((tag, count) {
      weights[tag] = (weights[tag] ?? 0) + 4 * count;
    });
    final hardAvoids = <String>{};
    explicitAvoids.forEach((tag, count) {
      final clean = tag.trim();
      if (clean.isEmpty) return;
      weights[clean] = (weights[clean] ?? 0) - 4 * count;
      if (count >= 1) hardAvoids.add(clean);
    });

    return XiaozhiTasteProfile._(
      weights: weights,
      hardAvoids: hardAvoids,
      finishedBias: finishedBias,
      lengthBias: lengthBias,
      favoriteCount: favorites.length,
      watchedCount: history.length,
      finishedCount: finishedCount,
      abandonedCount: abandonedCount,
      searchCount: searchHits,
    );
  }

  List<String> get topLikes {
    final rows = weights.entries.where((e) => e.value >= 1).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [for (final e in rows.take(4)) e.key];
  }

  List<String> get topAvoids {
    final rows = weights.entries.where((e) => e.value <= -1).toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final tags = [for (final e in rows.take(4)) e.key];
    for (final tag in hardAvoids) {
      if (!tags.contains(tag)) tags.add(tag);
    }
    return tags.take(4).toList();
  }

  bool isHardAvoid(Drama drama) {
    if (hardAvoids.isEmpty) return false;
    // 精确命中之外，标签与避雷词互为子串也算（避“虐恋”时
    // “虐恋情深”不能漏网）；单字词只认精确，防误杀一片。
    for (final tag in tagsOf(drama)) {
      for (final avoid in hardAvoids) {
        if (tag == avoid) return true;
        if (tag.length >= 2 &&
            avoid.length >= 2 &&
            (tag.contains(avoid) || avoid.contains(tag)))
          return true;
      }
    }
    return false;
  }

  /// 候选得分：标签权重递减叠加 + 完结/集数风格 + 评分小加成。
  double score(Drama drama) {
    final tagWeights = [for (final tag in tagsOf(drama)) weights[tag] ?? 0.0]
      ..sort((a, b) => b.abs().compareTo(a.abs()));
    var value = 0.0;
    const factors = [1.0, 0.6, 0.4, 0.25];
    for (var i = 0; i < tagWeights.length; i++) {
      value += tagWeights[i] * (i < factors.length ? factors[i] : 0.15);
    }
    if (const {'finished', 'completed'}.contains(drama.releaseStatus)) {
      value += finishedBias.clamp(-2.0, 2.0).toDouble() * 0.5;
    } else if (drama.releaseStatus == 'ongoing') {
      value -= finishedBias.clamp(-2.0, 2.0).toDouble() * 0.5;
    }
    final bucket = _lengthBucket(drama.episodes);
    if (bucket.isNotEmpty) {
      value += (lengthBias[bucket] ?? 0).clamp(-2.0, 2.0).toDouble() * 0.3;
    }
    final rating = double.tryParse(drama.score);
    if (rating != null && rating > 0) value += (rating - 7) * 0.15;
    return value;
  }

  /// 这部为什么对味：只说真实命中的点，供模型转述/调侃，不许编。
  List<String> reasonsFor(Drama drama) {
    final reasons = <String>[];
    final hits = [
      for (final tag in tagsOf(drama))
        if ((weights[tag] ?? 0) >= 1) tag,
    ]..sort((a, b) => (weights[b] ?? 0).compareTo(weights[a] ?? 0));
    reasons.addAll(hits.take(2));
    if (finishedBias >= 1.5 &&
        const {'finished', 'completed'}.contains(drama.releaseStatus)) {
      reasons.add('已完结不用等更');
    } else if (finishedBias <= -1.5 && drama.releaseStatus == 'ongoing') {
      reasons.add('连载中能追更');
    }
    final bucket = _lengthBucket(drama.episodes);
    if (bucket.isNotEmpty && (lengthBias[bucket] ?? 0) >= 1.5) {
      reasons.add(_lengthLabels[bucket]!);
    }
    return reasons;
  }

  /// 排序：排除已看/被拒/硬避雷，刚推过的降权，贪心多样性防八部一个味。
  /// 冷启动（没信号）保持池子原顺序（站源推荐/榜单），只做多样性。
  List<Drama> rank(
    List<Drama> pool, {
    Set<String> excludeIds = const {},
    Set<String> excludeTitles = const {},
    Set<String> pushedIds = const {},
    int limit = 8,
  }) {
    final seenTitles = <String>{};
    final candidates = <({Drama drama, double score, int order})>[];
    for (var i = 0; i < pool.length; i++) {
      final drama = pool[i];
      if (excludeIds.contains(drama.id)) continue;
      final titleKey = _titleKey(drama.title);
      if (excludeTitles.contains(titleKey)) continue;
      if (!seenTitles.add(titleKey)) continue;
      if (isHardAvoid(drama)) continue;
      var value = hasSignal ? score(drama) : 0.0;
      if (pushedIds.contains(drama.id)) value -= 6;
      candidates.add((drama: drama, score: value, order: i));
    }
    final picked = <Drama>[];
    final pickedTags = <String, int>{};
    while (picked.length < limit && candidates.isNotEmpty) {
      candidates.sort((a, b) {
        double adjusted(({Drama drama, double score, int order}) row) {
          var value = row.score;
          for (final tag in tagsOf(row.drama)) {
            value -= (pickedTags[tag] ?? 0) * 0.9;
          }
          return value;
        }

        final byScore = adjusted(b).compareTo(adjusted(a));
        return byScore != 0 ? byScore : a.order.compareTo(b.order);
      });
      final next = candidates.removeAt(0);
      picked.add(next.drama);
      for (final tag in tagsOf(next.drama)) {
        pickedTags[tag] = (pickedTags[tag] ?? 0) + 1;
      }
    }
    return picked;
  }

  static String titleKeyOf(String title) => _titleKey(title);

  static String _titleKey(String title) =>
      title.replaceAll(RegExp(r'[\s《》\[\]（）()]'), '').toLowerCase();

  /// 给模型的口味依据（聚合统计，不带具体剧名）。冷启动老实说不了解。
  String summaryLine() {
    if (!hasSignal) {
      return '还不了解他的口味（记录太少），这次只能按热门/站源推荐试探，'
          '别装懂他；可以顺手问一句他爱看什么题材，记下来下次就准了。';
    }
    final parts = <String>[
      if (topLikes.isNotEmpty) '爱看：${topLikes.join('、')}',
      if (topAvoids.isNotEmpty) '少推/不推：${topAvoids.join('、')}',
      if (finishedBias >= 1.5) '偏好已完结' else if (finishedBias <= -1.5) '爱追连载',
      // 口味依据会随工具结果发给服务端模型：只给聚合题材，
      // 不带具体剧名，也不带精确计数。
      '依据是他长期的收藏与观看偏好',
    ];
    return '${parts.join('；')}。推荐要对着这些挑并说出对味的点，'
        '像朋友调侃他“你就吃这套”，不要提画像/算法/统计，也不要报数字。'
        '明确不喜欢的题材绝不推；他说换一批就换真不一样的，别换汤不换药。';
  }
}
