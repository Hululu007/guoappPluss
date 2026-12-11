import 'dart:async';

import '../core_bridge.dart';
import '../local_store.dart';
import '../models.dart';
import '../xiaozhi/xiaozhi_memory.dart';
import '../xiaozhi/xiaozhi_store.dart';
import '../xiaozhi/xiaozhi_taste.dart';
import '../xiaozhi/xiaozhi_tools.dart';

/// 看完无限流同类推荐（红果式）：刚看完这部是强信号，
/// 同题材/同风格优先，再叠加长期口味画像（收藏、播放记录、
/// 搜索、明确表态、被拒记录）排序；已看、被拒、明确不喜欢
/// 的题材、VIP 剧都不进自动播放候选，宁可少推不凑数。
abstract final class ReserveRecommend {
  /// 看完后浮层倒计时秒数，到点自动播放推荐剧。
  static const countdownSeconds = 5;

  /// 从候选池挑同类同风格：与当前剧共享标签越多个越靠前，
  /// 同分类再加成，长期口味分（[XiaozhiTasteProfile.score]）
  /// 决定同档次里谁更对他胃口。池子原顺序作最后 tie-break
  /// （站源推荐/榜单的热度顺序不丢）。
  static List<Drama> pick({
    required Drama current,
    required Iterable<Drama> pool,
    required XiaozhiTasteProfile taste,
    Set<String> excludeIds = const {},
    Set<String> excludeTitles = const {},
    int limit = 5,
  }) {
    final currentTags = XiaozhiTasteProfile.tagsOf(current).toSet();
    final seenTitles = <String>{};
    final rows = <({Drama drama, double score, int order})>[];
    var order = 0;
    for (final drama in pool) {
      order++;
      if (drama.id.isEmpty || drama.id == current.id || drama.vip) continue;
      if (excludeIds.contains(drama.id)) continue;
      final titleKey = XiaozhiTasteProfile.titleKeyOf(drama.title);
      if (excludeTitles.contains(titleKey)) continue;
      if (!seenTitles.add(titleKey)) continue;
      if (taste.isHardAvoid(drama)) continue;
      final shared = XiaozhiTasteProfile.tagsOf(drama)
          .where(currentTags.contains)
          .length;
      var score = shared * 3.0 + taste.score(drama);
      if (drama.category.isNotEmpty && drama.category == current.category) {
        score += 2;
      }
      // 同站源解析/播放链路刚验证过，轻微优先，少一次跨站失败。
      if (drama.source == current.source) score += 0.5;
      rows.add((drama: drama, score: score, order: order));
    }
    rows.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.order.compareTo(b.order);
    });
    return [for (final row in rows.take(limit)) row.drama];
  }

  /// 为什么推这部：只说真实命中的共享标签与口味点，不编。
  static List<String> reasons({
    required Drama current,
    required Drama candidate,
    required XiaozhiTasteProfile taste,
  }) {
    final currentTags = XiaozhiTasteProfile.tagsOf(current).toSet();
    final shared = [
      for (final tag in XiaozhiTasteProfile.tagsOf(candidate))
        if (currentTags.contains(tag)) tag,
    ];
    final reasons = <String>[...shared.take(2)];
    for (final reason in taste.reasonsFor(candidate)) {
      if (!reasons.contains(reason)) reasons.add(reason);
    }
    return reasons.take(3).toList();
  }

  /// 拉候选池并排序：口味推荐（站源推荐+爱看题材定向搜索+
  /// 榜单兜底）+ 同站同分类目录 + 当前剧标签定向搜索，三路
  /// 并行、单路失败不拖垮整体。无痕模式不读历史/被拒记录，
  /// 只按当前剧同类挑。
  static Future<({List<Drama> candidates, XiaozhiTasteProfile taste})> fetch({
    required AppRepository repository,
    required LocalStore store,
    required Drama current,
    Set<String> excludeIds = const {},
    Set<String> excludeTitles = const {},
  }) async {
    final xstore = XiaozhiStore(store);
    await xstore.load();
    final memory = XiaozhiMemory(xstore);
    final tools = XiaozhiTools(
      repository: repository,
      store: store,
      memory: memory,
    );
    final taste = tools.tasteProfile();
    final incognito = store.incognitoBrowse != 'off';

    final pool = <String, Drama>{};
    void addAll(Iterable<Drama> rows) {
      for (final drama in rows) {
        if (drama.id.isNotEmpty) pool.putIfAbsent(drama.id, () => drama);
      }
    }

    final currentTags = XiaozhiTasteProfile.tagsOf(current);
    // 定向搜索只用片库认的题材词，冷门标签搜了也白搜。
    final searchTags = [
      for (final tag in currentTags)
        if (XiaozhiTasteProfile.knownTags.contains(tag)) tag,
    ].take(2);

    await Future.wait([
      () async {
        try {
          addAll(await tools.recommendRows(limit: 12, profile: taste));
        } catch (_) {}
      }(),
      if (current.category.isNotEmpty)
        () async {
          try {
            final page = await repository
                .catalog(current.source, category: current.category)
                .timeout(const Duration(seconds: 8));
            addAll(page.items);
          } catch (_) {}
        }(),
      for (final tag in searchTags)
        () async {
          try {
            addAll(await tools.search.search(tag, limit: 8));
          } catch (_) {}
        }(),
    ]).timeout(const Duration(seconds: 12), onTimeout: () => const []);

    final candidates = pick(
      current: current,
      pool: pool.values,
      taste: taste,
      excludeIds: {
        ...excludeIds,
        if (!incognito) ...[
          for (final entry in store.history) entry.drama.id,
          for (final drama in memory.rejected) drama.id,
        ],
      },
      excludeTitles: {
        for (final title in excludeTitles)
          XiaozhiTasteProfile.titleKeyOf(title),
        if (!incognito) ...[
          for (final entry in store.history)
            XiaozhiTasteProfile.titleKeyOf(entry.drama.title),
          for (final drama in memory.rejected)
            XiaozhiTasteProfile.titleKeyOf(drama.title),
        ],
      },
    );
    return (candidates: candidates, taste: taste);
  }
}
