import '../app_language.dart';
import '../core_bridge.dart';
import '../models.dart';
import 'live_models.dart';

/// 直播播放适配：现有 PlaybackHandle/PlaybackPage 通过
/// AppRepository.resolve 取播放地址，直播频道是直链，所以包一层
/// repository：resolve 直接返回频道线路地址，其余委托内层。
///
/// 频道建模为 Drama、每条线路建模为一个 PlayLine（单集），播放页
/// 现有的线路切换 UI 直接可用；resolve 返回的 PlaybackPlan 带
/// routeIndex/routeCount，播放失败时会话的自动恢复会走 fallback
/// 切到下一条线路（最多 3 次，与普通剧集一致）。

const liveSourceId = 'live';

/// 频道 → DramaDetail（线路作 PlayLine，当前线路的单集作 episodes）。
DramaDetail liveDramaDetail(LiveChannel channel) {
  final lines = [
    for (final (index, line) in channel.lines.indexed)
      PlayLine(
        id: 'line$index',
        name: tr('线路 {0}', [index + 1]),
        episodes: [_liveEpisode(channel, line, index)],
      ),
  ];
  return DramaDetail(
    Drama(
      id: 'live:${channel.key}',
      source: liveSourceId,
      title: channel.name,
      cover: channel.logo,
      episodes: 1,
      category: channel.group,
      description: channel.group,
    ),
    lines.isEmpty ? const [] : lines.first.episodes,
    playLines: lines.length > 1 ? lines : const [],
    lineId: lines.isEmpty ? '' : lines.first.id,
  );
}

Episode _liveEpisode(LiveChannel channel, LiveLine line, int index) => Episode({
  'id': 'live:${channel.key}:$index',
  'title': channel.name,
  'currentEpisode': 1,
  'videoUrl': line.url,
  if (line.headers.isNotEmpty) 'headers': line.headers,
  // 全部线路随集携带，fallback 切线路时无需外部状态。
  'liveLines': [for (final item in channel.lines) item.toJson()],
  'liveLineIndex': index,
}, 1);

class LiveRepository extends AppRepository {
  LiveRepository(this.inner);

  final AppRepository inner;

  PlaybackPlan _plan(List<LiveLine> lines, int index) {
    final line = lines[index];
    return PlaybackPlan(
      url: line.url,
      headers: line.headers,
      // 非空 session + routeIndex/routeCount 让自动恢复走 fallback
      // 切下一条线路；session 只是标记，不对应 native 会话。
      session: 'live:$index',
      routeIndex: index,
      routeCount: lines.length,
    );
  }

  List<LiveLine> _linesOf(Episode episode) {
    final raw = episode.raw['liveLines'];
    if (raw is List && raw.isNotEmpty) {
      return [
        for (final item in raw)
          if (item is Map) LiveLine.fromJson(Map<String, Object?>.from(item)),
      ];
    }
    final url = episode.raw['videoUrl'] as String? ?? '';
    return url.isEmpty ? const [] : [LiveLine(url)];
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    if (drama.source != liveSourceId) {
      return inner.resolve(drama, episode, quality: quality);
    }
    final lines = _linesOf(episode);
    if (lines.isEmpty) throw AppFailure(tr('该频道没有可用线路'));
    _pendingLines = lines;
    final index = (episode.raw['liveLineIndex'] as num?)?.toInt() ?? 0;
    return _plan(lines, index.clamp(0, lines.length - 1));
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolve(drama, episode, quality: quality);

  /// 自动恢复切线路：session 里带当前线路下标，episode 不在手边，
  /// 所以线路列表由 [_pendingLines] 在 resolve 时暂存。
  List<LiveLine> _pendingLines = const [];

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    if (!current.session.startsWith('live:')) return inner.fallback(current);
    final next = current.routeIndex + 1;
    if (next >= _pendingLines.length) {
      throw AppFailure(tr('全部线路播放失败，请稍后重试或换一个频道'));
    }
    return _plan(_pendingLines, next);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    if (drama.source == liveSourceId) {
      // 直播不预开下一集（单集），也避免预加载占用线路连接。
      _pendingLines = _linesOf(episode);
      return null;
    }
    return inner.preload(drama, episode, quality: quality, online: online);
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      drama.source == liveSourceId ? null : inner.localPlayback(drama, episode);

  @override
  Future<void> cancelPlayback() => inner.cancelPlayback();

  @override
  Future<void> release(String session) async {
    if (session.startsWith('live:')) return;
    await inner.release(session);
  }

  @override
  Future<void> cancelPreload() => inner.cancelPreload();

  @override
  Future<void> reportPlaybackProgress(
    PlaybackPlan plan, {
    required double position,
    required double duration,
    required bool paused,
  }) async {
    if (plan.session.startsWith('live:')) return;
    await inner.reportPlaybackProgress(
      plan,
      position: position,
      duration: duration,
      paused: paused,
    );
  }

  // 直播不提供下载/投屏（supportsDownloads 默认 false 隐藏下载入口）。
  @override
  Future<List<CastDevice>> castDevices() => inner.castDevices();

  @override
  Future<CastStatus> castStatus() => inner.castStatus();

  @override
  Future<void> castControl(String command, {double position = 0}) =>
      inner.castControl(command, position: position);

  @override
  Future<void> initialize() => inner.initialize();

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) => inner.catalog(
    source,
    page: page,
    query: query,
    category: category,
    lane: lane,
    force: force,
  );

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) =>
      inner.cached(source, category: category);

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      inner.cover(drama, force: force);

  @override
  bool coverCached(Drama drama) => inner.coverCached(drama);

  @override
  String? knownCover(Drama drama) =>
      drama.source == liveSourceId && drama.cover.isNotEmpty
      ? drama.cover
      : inner.knownCover(drama);

  @override
  CoverAsset? cachedCover(Drama drama) => inner.cachedCover(drama);

  @override
  void forgetCover(Drama drama) => inner.forgetCover(drama);

  @override
  Future<DramaDetail> detail(Drama drama) => inner.detail(drama);
}
