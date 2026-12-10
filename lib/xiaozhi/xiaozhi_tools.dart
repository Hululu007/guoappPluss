import 'dart:async';

import '../core_bridge.dart';
import '../current_playback.dart';
import '../local_store.dart';
import '../models.dart';
import 'xiaozhi_memory.dart';
import 'xiaozhi_search.dart';
import 'xiaozhi_taste.dart';

/// MCP 工具结果：text 发服务端模型；cards/open/action 是本地副作用。
class XiaozhiToolResult {
  const XiaozhiToolResult(
    this.text, {
    this.cards = const [],
    this.label = '',
    this.openDrama,
    this.openEpisode,
    this.action = '',
  });
  final String text;
  final List<Drama> cards;
  final String label;
  final Drama? openDrama;
  final int? openEpisode;

  /// play/pause/next/previous/repeat/episode:N，由面板在 UI 线程执行。
  final String action;
}

/// 7 个 MCP 工具，数据源是糖果站源模块（红果/catvod 同等参与）。
class XiaozhiTools {
  XiaozhiTools({
    required this.repository,
    required this.store,
    required this.memory,
  }) : search = XiaozhiSearch(repository, store);

  final AppRepository repository;
  final LocalStore store;
  final XiaozhiMemory memory;
  final XiaozhiSearch search;

  bool get _incognito => store.incognitoBrowse != 'off';

  /// 当前口味画像：收藏+播放（完播/弃剧）+搜索+明确表态+拒绝记录。
  /// 无痕模式不读任何记录，画像为空、推荐退回热门试探。
  XiaozhiTasteProfile tasteProfile() {
    if (_incognito) return XiaozhiTasteProfile.build();
    final explicit = memory.explicitTaste;
    return XiaozhiTasteProfile.build(
      favorites: store.favorites,
      history: store.history,
      recentSearches: store.recentSearches,
      rejected: memory.rejected,
      explicitLikes: explicit.likes,
      explicitAvoids: explicit.avoids,
    );
  }

  Future<XiaozhiToolResult> call(String name, Map<String, dynamic> args) async {
    // 工具执行前快照记忆+口味依据，拼进结果文本；无痕不注入。
    final context = _incognito
        ? ''
        : [
            memory.contextLine(),
            tasteProfile().summaryLine(),
          ].where((line) => line.isNotEmpty).join('\n');
    final result = switch (name) {
      'self.drama.search' => await _search(args['keyword']?.toString() ?? ''),
      'self.drama.recommend' => await _recommend(),
      'self.drama.trending' => await _trending(),
      'self.drama.play' => await _play(args['title']?.toString() ?? ''),
      'self.player.control' => _control(
        args['action']?.toString() ?? '',
        (args['episode'] as num?)?.toInt(),
      ),
      'self.drama.continue_watching' => _continueWatching(),
      'self.drama.reservations' => _reservations(),
      _ => XiaozhiToolResult('未知工具：$name'),
    };
    if (!_incognito) _note(name, args, result);
    return XiaozhiToolResult(
      context.isEmpty ? result.text : '$context\n${result.text}',
      cards: result.cards,
      label: result.label,
      openDrama: result.openDrama,
      openEpisode: result.openEpisode,
      action: result.action,
    );
  }

  void _note(String name, Map<String, dynamic> args, XiaozhiToolResult result) {
    switch (name) {
      case 'self.drama.search':
        memory.rememberQuery(args['keyword']?.toString() ?? '');
        memory.rememberPushed(result.cards);
      case 'self.drama.recommend':
      case 'self.drama.trending':
      case 'self.drama.continue_watching':
      case 'self.drama.reservations':
        memory.rememberPushed(result.cards);
      case 'self.drama.play':
        if (result.openDrama != null) memory.rememberOpened(result.openDrama!);
      case 'self.player.control':
        final current = memory.current;
        if (current == null) return;
        final episode = switch (result.action) {
          final a when a.startsWith('episode:') =>
            int.tryParse(a.substring(8)) ?? current.episode,
          'next' => current.episode + 1,
          'previous' => current.episode > 1 ? current.episode - 1 : 1,
          _ => current.episode,
        };
        memory.rememberViewing(current.drama, episode);
    }
  }

  String _describe(List<Drama> rows, String label) {
    if (rows.isEmpty)
      return '片库里没找到合适的，卡片没有展示。可以换一个更宽的标签再搜一次（只许一次）；还搜不到就跟用户说没找到，问他换个题材试试，不要编剧名。';
    final names = rows.take(3).map((d) => '《${d.title}》').join('、');
    return '已找到 ${rows.length} 部（$label），卡片已展示在界面上。'
        '真实片名只有这些，最多原样引用 3 个：$names。不要逐条念，不要编造其他剧名。';
  }

  Future<XiaozhiToolResult> _search(String keyword) async {
    var rows = await search.search(keyword);
    // 搜的是题材（不是剧名）时，同一题材里把更对他口味的排前面；
    // 明确不喜欢的题材不出现在推荐位，但点名搜剧名不拦。
    final normalized = XiaozhiSearch.normalizeKeyword(keyword);
    final profile = tasteProfile();
    if (profile.hasSignal &&
        XiaozhiTasteProfile.knownTags.contains(normalized)) {
      final order = {for (var i = 0; i < rows.length; i++) rows[i].id: i};
      rows = [...rows]
        ..sort((a, b) {
          final byScore = profile.score(b).compareTo(profile.score(a));
          return byScore != 0
              ? byScore
              : (order[a.id] ?? 0).compareTo(order[b.id] ?? 0);
        });
    }
    return XiaozhiToolResult(
      _describe(rows, '搜索“$keyword”'),
      cards: rows,
      label: '搜索“$keyword”',
    );
  }

  Future<XiaozhiToolResult> _recommend() async {
    final profile = tasteProfile();
    final rows = await recommendRows(profile: profile);
    final reasons = [
      for (final drama in rows.take(2))
        if (profile.reasonsFor(drama).isNotEmpty)
          '《${drama.title}》对味的点：${profile.reasonsFor(drama).join('、')}',
    ];
    return XiaozhiToolResult(
      [
        _describe(rows, profile.hasSignal ? '按你的口味推荐' : '热门试探推荐'),
        if (reasons.isNotEmpty)
          '${reasons.join('；')}。主推第一部，用朋友调侃的口吻说清为什么对他胃口，'
              '理由只能用上面这些，不要编剧情/评分，也不要提画像算法。',
        if (!profile.hasSignal && rows.isNotEmpty)
          '还不了解他的口味，别装懂：就说先按热门给他试探，顺手问一句爱看什么题材。',
      ].join('\n'),
      cards: rows,
      label: profile.hasSignal ? '按你的口味推荐' : '热门推荐',
    );
  }

  /// 精准推荐：画像定方向，候选池 = 站源推荐 + 他爱看题材的定向搜索
  /// + 榜单兜底；排序排除已看/被拒/明确不喜欢，刚推过的降权，
  /// 再做多样性，避免八部一个味。宁可少推，不拿避雷题材凑数。
  Future<List<Drama>> recommendRows({
    int limit = 8,
    XiaozhiTasteProfile? profile,
  }) async {
    final taste = profile ?? tasteProfile();
    final pool = <String, Drama>{};
    void addAll(Iterable<Drama> rows) {
      for (final drama in rows) {
        if (drama.id.isNotEmpty) pool[drama.id] = drama;
      }
    }

    final recommendSources = store.sources.where((s) => s.recommends).take(4);
    await Future.wait([
      for (final site in recommendSources)
        () async {
          try {
            final page = await repository
                .recommendations(site.id, 'find_drama')
                .timeout(const Duration(seconds: 8));
            addAll(page.items);
          } catch (_) {}
        }(),
      // 按他最爱看的两个题材定向扩池，池子里才有真正对味的候选。
      for (final tag in taste.topLikes.take(2))
        () async {
          try {
            addAll(await search.search(tag, limit: 8));
          } catch (_) {}
        }(),
    ]);
    if (pool.length < limit * 2) {
      addAll(await trendingRows(limit: 20));
    }
    return taste.rank(
      pool.values.toList(),
      excludeIds: _incognito
          ? const {}
          : {
              for (final entry in store.history) entry.drama.id,
              for (final drama in memory.rejected) drama.id,
            },
      excludeTitles: _incognito
          ? const {}
          : {
              for (final entry in store.history)
                XiaozhiTasteProfile.titleKeyOf(entry.drama.title),
              for (final drama in memory.rejected)
                XiaozhiTasteProfile.titleKeyOf(drama.title),
            },
      pushedIds: {for (final drama in memory.pushed) drama.id},
      limit: limit,
    );
  }

  Future<List<Drama>> trendingRows({int limit = 8}) async {
    try {
      final boards = await repository.rankingBoards().timeout(
        const Duration(seconds: 8),
      );
      for (final board in boards) {
        if (!store.allowsSource(board.source)) continue;
        try {
          final page = await repository
              .rankings(board)
              .timeout(const Duration(seconds: 8));
          final rows = [for (final item in page.items) item.drama];
          if (rows.isNotEmpty) return rows.take(limit).toList();
        } catch (_) {}
      }
    } catch (_) {}
    return const [];
  }

  Future<XiaozhiToolResult> _trending() async {
    final rows = await trendingRows();
    return XiaozhiToolResult(
      _describe(rows, '热门榜单'),
      cards: rows,
      label: '热门榜单',
    );
  }

  Future<XiaozhiToolResult> _play(String title) async {
    final clean = title.trim();
    if (clean.isEmpty) {
      final history = store.history.firstOrNull;
      if (history == null) {
        return const XiaozhiToolResult('还没有观看记录。让用户先说一部想看的剧，不要编剧名。');
      }
      return XiaozhiToolResult(
        '已打开《${history.drama.title}》继续播放（第${history.episode}集）。简短确认一句即可。',
        cards: [history.drama],
        label: '继续观看',
        openDrama: history.drama,
      );
    }
    final rows = await search.search(clean, limit: 4);
    if (rows.isEmpty) {
      return XiaozhiToolResult('片库里没找到《$clean》。跟用户说没找到，不要编造。');
    }
    return XiaozhiToolResult(
      '已打开《${rows.first.title}》播放。简短确认一句即可，不要念其他片名。',
      cards: rows,
      label: '播放',
      openDrama: rows.first,
    );
  }

  XiaozhiToolResult _control(String action, int? episode) {
    final session = CurrentPlayback.session;
    if (session == null) {
      return const XiaozhiToolResult('当前没有正在播放的剧。让用户先选一部播放。');
    }
    final normalized = switch (action) {
      'resume' => 'play',
      'episode' when episode != null && episode > 0 => 'episode:$episode',
      'play' || 'pause' || 'next' || 'previous' || 'repeat' => action,
      _ => '',
    };
    if (normalized.isEmpty) {
      return XiaozhiToolResult('不支持的播放指令：$action');
    }
    return XiaozhiToolResult(
      '已执行播放指令（$normalized），正在看《${session.detail.drama.title}》。简短确认一句即可。',
      action: normalized,
    );
  }

  XiaozhiToolResult _continueWatching() {
    final entries = store.history.take(8).toList();
    if (entries.isEmpty) {
      return const XiaozhiToolResult('还没有观看记录。跟用户说还没看过剧，问他想看什么题材。');
    }
    final rows = [for (final e in entries) e.drama];
    final lines = entries
        .take(3)
        .map((e) => '《${e.drama.title}》看到第${e.episode}集')
        .join('、');
    return XiaozhiToolResult(
      '观看进度卡片已展示。真实记录：$lines。最多提 3 部，不要编造。',
      cards: rows,
      label: '继续观看',
    );
  }

  XiaozhiToolResult _reservations() {
    final updated = <Drama>[];
    final notes = <String>[];
    for (final drama in store.favorites) {
      final state = store.following(drama.id);
      if (state == null || !state.hasUpdates) continue;
      updated.add(drama);
      if (notes.length < 3) {
        notes.add('《${drama.title}》${state.updateBadge ?? '有更新'}');
      }
    }
    if (updated.isEmpty) {
      return const XiaozhiToolResult('追剧暂时没有新更新。简短告诉用户即可，不要编造更新。');
    }
    return XiaozhiToolResult(
      '追剧更新卡片已展示。真实更新：${notes.join('、')}。最多提 3 部，不要编造。',
      cards: updated.take(8).toList(),
      label: '追剧有更新',
    );
  }
}
