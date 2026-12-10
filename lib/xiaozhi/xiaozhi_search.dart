import 'dart:async';

import '../core_bridge.dart';
import '../local_store.dart';
import '../models.dart';

/// 小智多站源聚合搜索：限并发逐源容错，超时先返回已到结果。
/// 红果模块与 catvod 爬虫模块同等参与；站源已按权限/开关过滤。
class XiaozhiSearch {
  XiaozhiSearch(this.repository, this.store);

  final AppRepository repository;
  final LocalStore store;

  static const _concurrency = 5;
  static const _timeout = Duration(seconds: 9);

  /// 语音识别同音错字纠正：只收剧场语境里几乎不会误伤的整词，
  /// 长词在前。剧名同音靠提示词让模型按发音猜，这里只纠题材和指令词。
  static String fixHomophones(String raw) {
    var text = raw;
    const fixes = {
      '先昏后爱': '先婚后爱',
      '鲜婚后爱': '先婚后爱',
      '热门帮单': '热门榜单',
      '热门榜但': '热门榜单',
      '猜我喜换': '猜我喜欢',
      '悬幻': '玄幻',
      '玄换': '玄幻',
      '玄疑': '悬疑',
      '逆习': '逆袭',
      '逆席': '逆袭',
      '复球': '复仇',
      '付仇': '复仇',
      '穿月': '穿越',
      '川越': '穿越',
      '鼓装': '古装',
      '古庄': '古装',
      '重升': '重生',
      '细统': '系统',
      '站神': '战神',
      '占神': '战神',
      '总才': '总裁',
      '中裁': '总裁',
      '蒙宝': '萌宝',
      '萌保': '萌宝',
      '工斗': '宫斗',
      '休仙': '修仙',
      '修先': '修仙',
      '甜冲': '甜宠',
      '天宠': '甜宠',
      '虐练': '虐恋',
      '略恋': '虐恋',
      '追七': '追妻',
      '追期': '追妻',
      '大女猪': '大女主',
      '大女住': '大女主',
      '爽局': '爽剧',
      '善婚': '闪婚',
      '山婚': '闪婚',
      '离昏': '离婚',
      '爸总': '霸总',
      '霸宗': '霸总',
      '赘续': '赘婿',
      '无西批': '无CP',
      '赞停': '暂停',
      '播发': '播放',
      '波放': '播放',
      '重拨': '重播',
      '虫播': '重播',
      '夏一集': '下一集',
      '推见': '推荐',
      '推建': '推荐',
      '追居': '追剧',
      '换一布': '换一部',
    };
    for (final entry in fixes.entries) {
      text = text.replaceAll(entry.key, entry.value);
    }
    return text;
  }

  /// 口语/网络词转片库标签，长词和否定式在前（不要刀要在发刀前）。
  static const spokenTags = {
    '女主搞事业': '大女主',
    '不要霸总': '甜宠',
    '不要虐': '甜宠',
    '不要刀': '甜宠',
    '别发刀': '甜宠',
    '不虐': '甜宠',
    '甜一点': '甜宠',
    '土甜': '甜宠',
    '磕糖': '甜宠',
    '嗑糖': '甜宠',
    '催泪': '虐恋',
    '发刀': '虐恋',
    '虐': '虐恋',
    '电子榨菜': '爽剧',
    '带劲': '爽剧',
    '得劲': '爽剧',
    '过瘾': '爽剧',
    '下饭': '爽剧',
    '火葬场': '追妻',
    '一胎': '萌宝',
    '霸总': '总裁',
    '仙侠': '修仙',
    '宫廷': '宫斗',
    '爽': '爽剧',
  };

  /// 关键词归一化：同音纠字、口语转标签、去后缀。
  static String normalizeKeyword(String raw) {
    var keyword = fixHomophones(raw.trim());
    for (final entry in spokenTags.entries) {
      if (keyword.contains(entry.key)) return entry.value;
    }
    keyword = keyword
        .replaceAll(RegExp(r'(短剧|电视剧|剧集|的剧|剧)$'), '')
        .replaceAll(RegExp(r'^(推荐|帮我找|找|搜索|搜|想看|看看)'), '')
        .trim();
    return keyword.isEmpty ? raw.trim() : keyword;
  }

  Future<List<Drama>> search(String rawKeyword, {int limit = 8}) async {
    final keyword = normalizeKeyword(rawKeyword);
    if (keyword.isEmpty) return const [];
    final sources = store.sources;
    if (sources.isEmpty) return const [];
    // 当前站源优先排前。
    final ordered = [
      ...sources.where((s) => s.id == store.source),
      ...sources.where((s) => s.id != store.source),
    ];
    final results = <String, List<Drama>>{};
    var next = 0;
    Future<void> worker() async {
      while (next < ordered.length) {
        final site = ordered[next++];
        try {
          final page = await repository
              .catalog(site.id, query: keyword)
              .timeout(_timeout);
          if (page.items.isNotEmpty) results[site.id] = page.items;
        } catch (_) {
          // 单源失败/超时不拖垮聚合。
        }
      }
    }

    await Future.wait(
      [for (var i = 0; i < _concurrency && i < ordered.length; i++) worker()],
    ).timeout(_timeout + const Duration(seconds: 2), onTimeout: () => const []);

    // 按站源顺序合并，去重（归一化标题+集数），当前站源与集数多者优先。
    final seen = <String>{};
    final merged = <Drama>[];
    for (final site in ordered) {
      final items = [...?results[site.id]]
        ..sort((a, b) => b.episodes.compareTo(a.episodes));
      for (final drama in items) {
        final key = '${_titleKey(drama.title)}|${drama.episodes}';
        if (!seen.add(key)) continue;
        merged.add(drama);
        if (merged.length >= limit) return merged;
      }
    }
    return merged;
  }

  static String _titleKey(String title) =>
      title.replaceAll(RegExp(r'[\s《》【】\[\]（）()]'), '').toLowerCase();
}
