import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_language.dart';
import 'models.dart';

/// TMDB 每周趋势（借鉴 WeBox 首页板块）。
///
/// 只用用户自己填的 TMDB API key 拉公开趋势数据：没填 key、key 无效
/// 或拉取失败时返回空，首页降级为现有榜单（今日热门），不造假数据。
/// 趋势条目不是站源内容，点击跳当前站源按片名搜索。
class TmdbTrend {
  const TmdbTrend({
    required this.id,
    required this.mediaType,
    required this.title,
    this.originalTitle = '',
    this.posterPath = '',
    this.backdropPath = '',
    this.voteAverage = 0,
    this.voteCount = 0,
    this.year = '',
    this.overview = '',
  });

  final int id;

  /// movie / tv。
  final String mediaType;
  final String title;
  final String originalTitle;
  final String posterPath;
  final String backdropPath;
  final double voteAverage;
  final int voteCount;
  final String year;
  final String overview;

  bool get isMovie => mediaType == 'movie';

  /// 评分文案（一位小数）；无评分返回空，UI 不显示徽章。
  String get scoreLabel =>
      voteAverage > 0 ? voteAverage.toStringAsFixed(1) : '';

  String get posterUrl =>
      posterPath.isEmpty ? '' : 'https://image.tmdb.org/t/p/w500$posterPath';

  String get backdropUrl => backdropPath.isEmpty
      ? ''
      : 'https://image.tmdb.org/t/p/w780$backdropPath';

  /// 转成首页海报卡用的 Drama：source 固定 tmdb，封面走
  /// core_bridge 的 TMDB 直链分支，评分徽章直接用 drama.score。
  Drama toDrama() => Drama(
    id: 'tmdb:$mediaType:$id',
    source: tmdbSourceId,
    title: title,
    description: overview,
    cover: posterUrl,
    category: [
      if (year.isNotEmpty) year,
      isMovie ? tr('电影') : tr('剧集'),
    ].join(' · '),
    onlineDate: year,
    score: scoreLabel,
  );

  static TmdbTrend? fromJson(Map<String, dynamic> json) {
    final mediaType = json['media_type'] as String? ?? '';
    if (mediaType != 'movie' && mediaType != 'tv') return null;
    final title = (json['title'] as String? ?? json['name'] as String? ?? '')
        .trim();
    final poster = json['poster_path'] as String? ?? '';
    if (title.isEmpty || poster.isEmpty) return null;
    final date =
        json['release_date'] as String? ??
        json['first_air_date'] as String? ??
        '';
    return TmdbTrend(
      id: (json['id'] as num?)?.toInt() ?? 0,
      mediaType: mediaType,
      title: title,
      originalTitle:
          (json['original_title'] as String? ??
                  json['original_name'] as String? ??
                  '')
              .trim(),
      posterPath: poster,
      backdropPath: json['backdrop_path'] as String? ?? '',
      voteAverage: (json['vote_average'] as num?)?.toDouble() ?? 0,
      voteCount: (json['vote_count'] as num?)?.toInt() ?? 0,
      year: date.length >= 4 ? date.substring(0, 4) : '',
      overview: (json['overview'] as String? ?? '').trim(),
    );
  }
}

/// 趋势条目的伪站源 id（只用于封面直链与点击分流，不是真站源）。
const tmdbSourceId = 'tmdb';

class TmdbFailure implements Exception {
  TmdbFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class TmdbService {
  TmdbService({HttpClient Function()? httpClientFactory})
    : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final HttpClient Function() _httpClientFactory;

  static const _cacheTtl = Duration(hours: 6);
  static List<TmdbTrend>? _cached;
  static String _cachedKey = '';
  static DateTime? _cachedAt;
  static Future<List<TmdbTrend>>? _inflight;
  static String _inflightKey = '';

  /// 片名归一化：小写、去空白与常见标点，用于趋势与站源条目匹配评分。
  static String normalizeTitle(String title) => title.toLowerCase().replaceAll(
    RegExp(r'[\s《》「」『』【】\[\]()（）:：·・\-—_.,，。!！?？\u0027\u2019\u0022]'),
    '',
  );

  /// 按片名在趋势里找评分（中文名或原名命中才算，不猜）。
  static String? matchedScore(List<TmdbTrend> trends, String title) {
    final wanted = normalizeTitle(title);
    if (wanted.isEmpty) return null;
    for (final trend in trends) {
      if (trend.scoreLabel.isEmpty) continue;
      if (normalizeTitle(trend.title) == wanted ||
          normalizeTitle(trend.originalTitle) == wanted) {
        return trend.scoreLabel;
      }
    }
    return null;
  }

  static List<TmdbTrend> parseTrending(Object? decoded) {
    if (decoded is! Map) return const [];
    final results = decoded['results'];
    if (results is! List) return const [];
    final seen = <String>{};
    return [
      for (final row in results)
        if (row is Map)
          if (TmdbTrend.fromJson(Map<String, dynamic>.from(row))
              case final trend?)
            if (seen.add('${trend.mediaType}:${trend.id}')) trend,
    ].take(20).toList();
  }

  /// 拉每周趋势。key 为空直接返回空（首页降级现有榜单）；
  /// 支持 v3 api_key 与 v4 读访问令牌（eyJ 开头走 Bearer）。
  Future<List<TmdbTrend>> trendingWeek(
    String apiKey, {
    bool force = false,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) return const [];
    final now = DateTime.now();
    if (!force &&
        _cached != null &&
        _cachedKey == key &&
        _cachedAt != null &&
        now.difference(_cachedAt!) < _cacheTtl) {
      return _cached!;
    }
    if (_inflight != null && _inflightKey == key) return _inflight!;
    final future = _fetch(key);
    _inflight = future;
    _inflightKey = key;
    try {
      final trends = await future;
      _cached = trends;
      _cachedKey = key;
      _cachedAt = DateTime.now();
      return trends;
    } finally {
      if (identical(_inflight, future)) _inflight = null;
    }
  }

  Future<List<TmdbTrend>> _fetch(String key) async {
    final bearer = key.startsWith('eyJ');
    final uri = Uri.https('api.themoviedb.org', '/3/trending/all/week', {
      'language': 'zh-CN',
      if (!bearer) 'api_key': key,
    });
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearer) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw TmdbFailure(tr('TMDB API key 无效，请在设置里检查'));
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw TmdbFailure(tr('TMDB 请求失败（{0}）', [response.statusCode]));
      }
      return parseTrending(jsonDecode(body));
    } on TmdbFailure {
      rethrow;
    } on TimeoutException {
      throw TmdbFailure(tr('连接 TMDB 超时'));
    } on SocketException {
      throw TmdbFailure(tr('无法连接 TMDB，请检查网络'));
    } on FormatException {
      throw TmdbFailure(tr('TMDB 返回了无法识别的数据'));
    } finally {
      client.close(force: true);
    }
  }
}
