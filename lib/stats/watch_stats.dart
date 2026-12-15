import '../models.dart';

/// 观看统计聚合：全部由本地历史/追剧推导，不联网、不上报。
///
/// 时长口径：历史每部剧只留最新进度，总时长按
/// 「已看集数 × 单集时长」估算（单集时长取当前集 duration，
/// 缺失时按 2 分钟短剧常见值），页面标注为估算；
/// 每日真实时长见 watch_log.dart 的日志。
class WatchStats {
  const WatchStats({
    required this.dramaCount,
    required this.episodeCount,
    required this.finishedCount,
    required this.followingCount,
    required this.estimatedSeconds,
    required this.categories,
    required this.sources,
    required this.hours,
    required this.top,
  });

  /// 看过的剧数（历史条数）。
  final int dramaCount;

  /// 累计看到的集数（各剧当前集号之和）。
  final int episodeCount;

  /// 已看完的剧数（看到最后一集且播完）。
  final int finishedCount;

  final int followingCount;

  /// 估算总观看秒数。
  final int estimatedSeconds;

  /// 偏爱类型：按估算时长加权，降序。
  final List<({String name, int seconds, int dramas})> categories;

  /// 站源分布：按剧数降序。
  final List<({String source, int dramas, int seconds})> sources;

  /// 活跃时段：24 小时各有多少部剧的最后观看落在该小时。
  final List<int> hours;

  /// 看得最久的剧（估算时长降序，最多 10 部）。
  final List<({WatchEntry entry, int seconds})> top;

  static const fallbackEpisodeSeconds = 120;

  /// 一部剧的估算已看秒数。
  static int estimateSeconds(WatchEntry entry) {
    final perEpisode = entry.duration > 10
        ? entry.duration
        : fallbackEpisodeSeconds.toDouble();
    final watchedEpisodes = entry.episode > 0 ? entry.episode - 1 : 0;
    final current = entry.position.clamp(0, perEpisode);
    return (watchedEpisodes * perEpisode + current).round();
  }

  factory WatchStats.of({
    required List<WatchEntry> history,
    required int followingCount,
  }) {
    var episodes = 0;
    var finished = 0;
    var total = 0;
    final categorySeconds = <String, int>{};
    final categoryDramas = <String, int>{};
    final sourceDramas = <String, int>{};
    final sourceSeconds = <String, int>{};
    final hours = List<int>.filled(24, 0);
    final ranked = <({WatchEntry entry, int seconds})>[];

    for (final entry in history) {
      final seconds = estimateSeconds(entry);
      total += seconds;
      episodes += entry.episode > 0 ? entry.episode : 0;
      final totalEpisodes = entry.drama.episodes;
      if (totalEpisodes > 0 &&
          entry.episode >= totalEpisodes &&
          entry.finished) {
        finished++;
      }
      // 类型偏爱：category 优先，泛称（短剧/真人剧等）时退到第一个标签。
      final genre = _genreOf(entry.drama);
      if (genre.isNotEmpty) {
        categorySeconds[genre] = (categorySeconds[genre] ?? 0) + seconds;
        categoryDramas[genre] = (categoryDramas[genre] ?? 0) + 1;
      }
      final source = entry.drama.source;
      sourceDramas[source] = (sourceDramas[source] ?? 0) + 1;
      sourceSeconds[source] = (sourceSeconds[source] ?? 0) + seconds;
      hours[entry.updatedAt.toLocal().hour]++;
      ranked.add((entry: entry, seconds: seconds));
    }

    final categories = [
      for (final name in categorySeconds.keys)
        (
          name: name,
          seconds: categorySeconds[name]!,
          dramas: categoryDramas[name] ?? 0,
        ),
    ]..sort((a, b) => b.seconds.compareTo(a.seconds));

    final sources = [
      for (final source in sourceDramas.keys)
        (
          source: source,
          dramas: sourceDramas[source]!,
          seconds: sourceSeconds[source] ?? 0,
        ),
    ]..sort((a, b) => b.dramas.compareTo(a.dramas));

    ranked.sort((a, b) => b.seconds.compareTo(a.seconds));

    return WatchStats(
      dramaCount: history.length,
      episodeCount: episodes,
      finishedCount: finished,
      followingCount: followingCount,
      estimatedSeconds: total,
      categories: categories,
      sources: sources,
      hours: hours,
      top: ranked.take(10).toList(),
    );
  }

  static const _genericGenres = {
    '短剧',
    '真人剧',
    '漫剧',
    'AI剧',
    'AI 剧',
    'AI短剧',
    'AI 短剧',
    'AI漫剧',
    'AI 漫剧',
    '电视剧',
    '电影',
    '动漫',
    '综艺',
  };

  static String _genreOf(Drama drama) {
    final category = drama.category.trim();
    if (category.isNotEmpty && !_genericGenres.contains(category)) {
      return category;
    }
    for (final tag in drama.displayTags) {
      final value = tag.trim();
      if (value.isNotEmpty && !_genericGenres.contains(value)) return value;
    }
    return category;
  }
}

/// 秒数格式化为「x 小时 y 分钟」/「y 分钟」。
String formatWatchDuration(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes 分钟';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分钟';
}
