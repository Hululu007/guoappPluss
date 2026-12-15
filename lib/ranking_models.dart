import 'models.dart';

class RankingBoard {
  const RankingBoard({
    required this.id,
    required this.source,
    required this.name,
    this.description = '',
    this.group = '',
    this.groupName = '',
  });
  final String id;
  final String source;
  final String name;
  final String description;

  /// 两级分组：内容组标识/名称（如 all/全部、human/真人剧）。
  /// 无分组的站源为空，排行榜页退回单排胶囊。
  final String group;
  final String groupName;
  String get groupId => SourceSite.byId(source).groupId;

  /// 旧版榜单 id 的兼容声明（如红果旧四热播榜）：官方分组榜
  /// 存在时不在分组展示里重复出现，只保老缓存/旧入口可达。
  bool get isLegacy => group == 'legacy';

  /// 预约榜（未上线）：行点击走预约，不进普通详情。
  bool get isSubscribe =>
      id.startsWith('hongguo-rank:') && id.endsWith('_subscribe');

  factory RankingBoard.fromJson(Map<String, dynamic> json) => RankingBoard(
    id: json['id'] as String? ?? '',
    source: json['source'] as String? ?? '',
    name: json['name'] as String? ?? '',
    description: json['description'] as String? ?? '',
    group: json['group'] as String? ?? '',
    groupName: json['groupName'] as String? ?? '',
  );
}

/// 排行榜两级分组的一组：第一排内容组，第二排组内榜单。
class RankingGroup {
  const RankingGroup(this.id, this.name, this.boards);
  final String id;
  final String name;
  final List<RankingBoard> boards;
}

/// 按声明顺序分组。存在真实分组榜单时隐藏 legacy 兼容榜，
/// 避免同一热播榜在分组与旧入口重复出现；只有无分组/legacy
/// 榜单时退回单组（旧单排胶囊形态）。
List<RankingGroup> groupRankingBoards(List<RankingBoard> boards) {
  final grouped = boards.where((b) => b.group.isNotEmpty && !b.isLegacy);
  if (grouped.isEmpty) {
    return boards.isEmpty ? const [] : [RankingGroup('', '', boards)];
  }
  final order = <String>[];
  final byGroup = <String, List<RankingBoard>>{};
  final names = <String, String>{};
  for (final board in boards) {
    if (board.isLegacy) continue;
    final key = board.group;
    if (!byGroup.containsKey(key)) {
      order.add(key);
      byGroup[key] = [];
      names[key] = board.groupName.isNotEmpty ? board.groupName : key;
    }
    byGroup[key]!.add(board);
  }
  return [
    for (final key in order)
      RankingGroup(key, names[key] ?? key, byGroup[key]!),
  ];
}

class RankingItem {
  const RankingItem(
    this.rank,
    this.drama, {
    this.metric = '',
    this.metricType = '',
  });
  final int rank;
  final Drama drama;

  /// 指标原文（如「5290万热度」「681.9万人预约 · 预计12月18日上线」）。
  final String metric;

  /// 指标口径：heat/score/expect/share/collect/like，旧数据为空。
  final String metricType;

  /// 预约榜行（未上线）：点击走预约而非详情播放。
  bool get isUpcoming => metricType == 'expect';

  factory RankingItem.fromJson(Map<String, dynamic> json) => RankingItem(
    intValue(json['rank']),
    Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
    metric: json['metric'] as String? ?? '',
    metricType: json['metricType'] as String? ?? '',
  );
}

class RankingPage {
  const RankingPage({
    required this.items,
    this.page = 1,
    this.hasMore = false,
    this.warning = '',
    this.updatedText = '',
    this.stale = false,
  });
  final List<RankingItem> items;
  final int page;
  final bool hasMore;
  final String warning;
  final String updatedText;
  final bool stale;
  factory RankingPage.fromJson(Map<String, dynamic> json) => RankingPage(
    items: [
      for (final row in json['items'] as List? ?? [])
        RankingItem.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
    page: intValue(json['page']),
    hasMore: json['hasMore'] == true,
    warning: json['warning'] as String? ?? '',
    updatedText: json['updatedText'] as String? ?? '',
    stale: json['stale'] == true,
  );
}

/// 热度数值：heat/views 里的数字（含「万」换算），无榜单站源排序用。
double heatValue(Drama drama) {
  for (final raw in [drama.heat, drama.views]) {
    final match = RegExp(r'([\d.]+)\s*(万|亿)?').firstMatch(raw);
    if (match == null) continue;
    final value = double.tryParse(match.group(1)!) ?? 0;
    if (value <= 0) continue;
    return switch (match.group(2)) {
      '万' => value * 10000,
      '亿' => value * 100000000,
      _ => value,
    };
  }
  return 0;
}

/// 榜单刷新合并口径（与日历同规）：成功但空页不覆盖已有内容，
/// 上游瞬时空结果不能把旧榜清零；翻页空页保留已加载并停翻。
RankingPage mergeRankingPage(
  RankingPage? current,
  RankingPage page, {
  required bool more,
}) {
  if (page.items.isEmpty && current != null && current.items.isNotEmpty) {
    return RankingPage(
      items: current.items,
      page: current.page,
      hasMore: more ? false : current.hasMore,
      warning: current.warning,
      updatedText: current.updatedText,
      stale: true,
    );
  }
  if (more && current != null) {
    return RankingPage(
      items: [...current.items, ...page.items],
      page: page.page,
      hasMore: page.hasMore,
      warning: page.warning,
      updatedText: page.updatedText,
      stale: page.stale,
    );
  }
  return page;
}
