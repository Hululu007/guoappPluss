import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'app_language.dart';
import 'models.dart';

class EmbyFailure implements Exception {
  const EmbyFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class EmbyServer {
  const EmbyServer({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.username,
    required this.userId,
    required this.token,
    this.allowInsecure = false,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String username;
  final String userId;
  final String token;
  final bool allowInsecure;

  SourceSite get site => SourceSite(
    id,
    name,
    tr('Emby 媒体库 · {0}', [username]),
    group: 'emby',
    groupLabel: 'Emby',
    pagedSearch: true,
    searchSuggestions: true,
    recommends: true,
    seasons: true,
    vipPrompt: false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'username': username,
    'userId': userId,
    'token': token,
    'allowInsecure': allowInsecure,
  };

  factory EmbyServer.fromJson(Map<String, dynamic> json) => EmbyServer(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? 'Emby',
    baseUrl: json['baseUrl'] as String? ?? '',
    username: json['username'] as String? ?? '',
    userId: json['userId'] as String? ?? '',
    token: json['token'] as String? ?? '',
    allowInsecure: json['allowInsecure'] == true,
  );
}

String normalizeEmbyBaseUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) throw EmbyFailure(tr('请输入 Emby 服务器地址'));
  if (!value.contains('://')) value = 'http://$value';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw EmbyFailure(tr('Emby 服务器地址无效'));
  }
  var path = uri.path.replaceAll(RegExp(r'/+$'), '');
  if (path.toLowerCase().endsWith('/emby')) {
    path = path.substring(0, path.length - 5);
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: path,
  ).toString().replaceAll(RegExp(r'/+$'), '');
}

String embySourceId(String baseUrl, String username) {
  final digest = sha256.convert(utf8.encode('$baseUrl\n$username')).toString();
  return 'emby-${digest.substring(0, 16)}';
}

class _ActivePlayback {
  _ActivePlayback(
    this.server,
    this.itemId,
    this.mediaSourceId,
    this.playSessionId,
    this.method,
  );
  final EmbyServer server;
  final String itemId;
  final String mediaSourceId;
  final String playSessionId;
  final String method;
  bool started = false;
  double position = 0;
  double duration = 0;
  bool paused = false;
}

class EmbyService {
  static const _fields =
      'Overview,Genres,ProductionYear,CommunityRating,RunTimeTicks,ChildCount,RecursiveItemCount,UserData,ImageTags,BackdropImageTags,SeriesName,ParentIndexNumber,IndexNumber,PremiereDate,Status,MediaSources';
  static const _pageSize = 60;

  File? _file;
  List<EmbyServer> _servers = const [];
  final _active = <String, _ActivePlayback>{};
  final _recommendOffsets = <String, int>{};

  List<EmbyServer> get servers => List.unmodifiable(_servers);
  List<SourceSite> get sites => [for (final server in _servers) server.site];
  bool isEmbySource(String source) =>
      _servers.any((server) => server.id == source);

  EmbyServer serverForSource(String source) {
    final server = _servers.where((item) => item.id == source).firstOrNull;
    if (server == null) throw EmbyFailure(tr('Emby 服务器不存在或已被删除'));
    return server;
  }

  Future<void> load(Directory supportDirectory) async {
    _file = File('${supportDirectory.path}/emby-servers.json');
    try {
      final file = _file!;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      final rows = decoded is Map ? decoded['servers'] : decoded;
      _servers =
          [
                for (final row in rows as List? ?? const [])
                  if (row is Map)
                    EmbyServer.fromJson(Map<String, dynamic>.from(row)),
              ]
              .where(
                (server) => server.id.isNotEmpty && server.token.isNotEmpty,
              )
              .toList();
    } catch (_) {
      _servers = const [];
    }
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null) throw EmbyFailure(tr('Emby 配置尚未初始化'));
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'servers': [for (final server in _servers) server.toJson()],
      }),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  Future<EmbyServer> addServer({
    required String name,
    required String address,
    required String username,
    required String password,
    bool allowInsecure = false,
  }) async {
    final baseUrl = normalizeEmbyBaseUrl(address);
    final user = username.trim();
    if (user.isEmpty) throw EmbyFailure(tr('请输入 Emby 用户名'));
    final id = embySourceId(baseUrl, user);
    final draft = EmbyServer(
      id: id,
      name: name.trim().isEmpty ? 'Emby' : name.trim(),
      baseUrl: baseUrl,
      username: user,
      userId: '',
      token: '',
      allowInsecure: allowInsecure,
    );
    final result = await _request(
      draft,
      'POST',
      '/emby/Users/AuthenticateByName',
      body: {'Username': user, 'Pw': password},
      auth: false,
    );
    final map = _map(result);
    final token = map['AccessToken'] as String? ?? '';
    final account = _map(map['User']);
    final userId = account['Id'] as String? ?? '';
    if (token.isEmpty || userId.isEmpty) {
      throw EmbyFailure(tr('Emby 登录失败，请检查账号和密码'));
    }
    var serverName = name.trim();
    var server = EmbyServer(
      id: id,
      name: serverName.isEmpty ? 'Emby' : serverName,
      baseUrl: baseUrl,
      username: account['Name'] as String? ?? user,
      userId: userId,
      token: token,
      allowInsecure: allowInsecure,
    );
    if (serverName.isEmpty) {
      try {
        final info = _map(await _request(server, 'GET', '/emby/System/Info'));
        serverName = info['ServerName'] as String? ?? '';
      } catch (_) {}
      if (serverName.isEmpty) serverName = Uri.parse(baseUrl).host;
      server = EmbyServer(
        id: server.id,
        name: serverName,
        baseUrl: server.baseUrl,
        username: server.username,
        userId: server.userId,
        token: server.token,
        allowInsecure: server.allowInsecure,
      );
    }
    _servers = [
      for (final item in _servers)
        if (item.id != server.id) item,
      server,
    ];
    await _save();
    return server;
  }

  Future<void> clear() async {
    _servers = const [];
    _active.clear();
    _recommendOffsets.clear();
    final file = _file;
    if (file != null && await file.exists()) await file.delete();
  }

  Future<void> removeServer(String id) async {
    _servers = [
      for (final server in _servers)
        if (server.id != id) server,
    ];
    _recommendOffsets.remove(id);
    await _save();
  }

  Future<List<CatalogCategory>> categories(String source) async {
    final server = serverForSource(source);
    final result = _map(
      await _request(
        server,
        'GET',
        '/emby/Users/${server.userId}/Views',
        query: {'Fields': 'CollectionType'},
      ),
    );
    final views = _items(result).where((item) {
      final type = (item['CollectionType'] as String? ?? '').toLowerCase();
      return const {
        '',
        'movies',
        'tvshows',
        'mixed',
        'homevideos',
      }.contains(type);
    });
    return [
          CatalogCategory.all,
          for (final item in views)
            CatalogCategory(
              item['Id'] as String? ?? '',
              item['Name'] as String? ?? 'Emby',
            ),
        ]
        .where((category) => category.id.isNotEmpty || category.name == '全部')
        .toList();
  }

  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
  }) async {
    final server = serverForSource(source);
    final start = (page - 1).clamp(0, 100000) * _pageSize;
    final result = _map(
      await _request(
        server,
        'GET',
        '/emby/Users/${server.userId}/Items',
        query: {
          'Recursive': 'true',
          'IncludeItemTypes': query.isEmpty
              ? 'Movie,Series'
              : 'Movie,Series,Episode',
          'Fields': _fields,
          'SortBy': query.isEmpty ? 'DateCreated' : 'SortName',
          'SortOrder': query.isEmpty ? 'Descending' : 'Ascending',
          'StartIndex': '$start',
          'Limit': '$_pageSize',
          if (category.isNotEmpty) 'ParentId': category,
          if (query.isNotEmpty) 'SearchTerm': query,
        },
      ),
    );
    final items = [for (final item in _items(result)) _drama(server, item)];
    final total = intValue(result['TotalRecordCount']);
    return CatalogPage(
      items,
      hasMore: total > start + items.length,
      page: page,
      fresh: true,
    );
  }

  Future<CatalogPage> recommendations(
    String source, {
    bool more = false,
    bool force = false,
  }) async {
    final server = serverForSource(source);
    if (force || !more) _recommendOffsets[source] = 0;
    final start = _recommendOffsets[source] ?? 0;
    const limit = 30;
    final result = _map(
      await _request(
        server,
        'GET',
        '/emby/Users/${server.userId}/Items',
        query: {
          'Recursive': 'true',
          'IncludeItemTypes': 'Movie,Series',
          'Fields': _fields,
          'SortBy': 'DateCreated',
          'SortOrder': 'Descending',
          'StartIndex': '$start',
          'Limit': '$limit',
        },
      ),
    );
    final items = [for (final item in _items(result)) _drama(server, item)];
    _recommendOffsets[source] = start + items.length;
    final total = intValue(result['TotalRecordCount']);
    return CatalogPage(
      items,
      hasMore: total > start + items.length,
      fresh: true,
    );
  }

  Future<List<String>> suggestions(String source, String query) async {
    if (query.trim().isEmpty) return const [];
    final page = await catalog(source, query: query.trim());
    return page.items.map((item) => item.title).take(10).toList();
  }

  Future<DramaDetail> detail(Drama drama) async {
    final server = serverForSource(drama.source);
    final item = await _item(server, drama.sourceId);
    final type = item['Type'] as String? ?? '';
    final fresh = _drama(server, item);
    if (type == 'Series' || type == 'Season') {
      final episodes = await _episodes(server, item);
      return DramaDetail(
        fresh,
        episodes,
        warning: episodes.isEmpty ? tr('该剧集暂无可播放分集') : '',
      );
    }
    return DramaDetail(fresh, [_episode(server, item, 1)]);
  }

  Future<List<DramaSeason>> seasons(Drama drama) async {
    final server = serverForSource(drama.source);
    final item = await _item(server, drama.sourceId);
    if (item['Type'] != 'Series') return const [];
    final result = _map(
      await _request(
        server,
        'GET',
        '/emby/Shows/${drama.sourceId}/Seasons',
        query: {'UserId': server.userId, 'Fields': _fields},
      ),
    );
    final seasons = _items(result)
      ..sort(
        (a, b) =>
            intValue(a['IndexNumber']).compareTo(intValue(b['IndexNumber'])),
      );
    return [
      for (final season in seasons)
        DramaSeason(
          number: intValue(season['IndexNumber']),
          drama: _drama(server, season),
        ),
    ];
  }

  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    final server = serverForSource(drama.source);
    final itemId = episode.raw['embyItemId'] as String? ?? drama.sourceId;
    final result = _map(
      await _request(
        server,
        'POST',
        '/emby/Items/$itemId/PlaybackInfo',
        query: {'UserId': server.userId},
        body: {
          'UserId': server.userId,
          'MaxStreamingBitrate': 120000000,
          'StartTimeTicks': 0,
          'IsPlayback': true,
          'AutoOpenLiveStream': true,
          'DeviceProfile': {
            'MaxStreamingBitrate': 120000000,
            'DirectPlayProfiles': [
              {'Container': '', 'Type': 'Video'},
            ],
            'TranscodingProfiles': [
              {
                'Container': 'ts',
                'Type': 'Video',
                'VideoCodec': 'h264',
                'AudioCodec': 'aac',
                'Protocol': 'hls',
              },
            ],
            'SubtitleProfiles': [
              {'Format': 'srt', 'Method': 'External'},
              {'Format': 'ass', 'Method': 'External'},
              {'Format': 'vtt', 'Method': 'External'},
              {'Format': 'ttml', 'Method': 'External'},
            ],
          },
        },
      ),
    );
    final sources = [
      for (final row in result['MediaSources'] as List? ?? const [])
        if (row is Map) Map<String, dynamic>.from(row),
    ];
    if (sources.isEmpty) throw EmbyFailure(tr('Emby 未返回可播放的媒体源'));
    final source = _chooseMediaSource(sources, quality);
    final mediaSourceId = source['Id'] as String? ?? itemId;
    final playSessionId = result['PlaySessionId'] as String? ?? '';
    final height = _mediaHeight(source);
    final transcode = quality > 0 && height > quality;
    final String url;
    final String method;
    if (transcode) {
      method = 'Transcode';
      final transcodingUrl = source['TranscodingUrl'] as String? ?? '';
      url = transcodingUrl.isNotEmpty && quality == 0
          ? _absolute(server, transcodingUrl)
          : _uri(server, '/emby/Videos/$itemId/master.m3u8', {
              'MediaSourceId': mediaSourceId,
              'PlaySessionId': playSessionId,
              'VideoCodec': 'h264',
              'AudioCodec': 'aac',
              'MaxHeight': '$quality',
              'TranscodingMaxAudioChannels': '2',
              'api_key': server.token,
            }).toString();
    } else {
      method = 'DirectPlay';
      final direct = source['DirectStreamUrl'] as String? ?? '';
      url = direct.isNotEmpty
          ? _withToken(server, _absolute(server, direct))
          : _uri(server, '/emby/Videos/$itemId/stream', {
              'static': 'true',
              'MediaSourceId': mediaSourceId,
              'PlaySessionId': playSessionId,
              'api_key': server.token,
            }).toString();
    }
    final session = _encodeSession(
      server,
      itemId,
      mediaSourceId,
      playSessionId,
      method,
    );
    _active[session] = _ActivePlayback(
      server,
      itemId,
      mediaSourceId,
      playSessionId,
      method,
    );
    final qualities = <int>{
      for (final item in sources)
        if (_mediaHeight(item) > 0) _mediaHeight(item),
      if (height > 1080) 1080,
      if (height > 720) 720,
      if (height > 480) 480,
    }.toList()..sort((a, b) => b.compareTo(a));
    return PlaybackPlan(
      url: url,
      headers: {'X-Emby-Token': server.token},
      quality: transcode ? quality : height,
      qualities: qualities,
      session: session,
      subtitles: _subtitles(server, itemId, source),
    );
  }

  Future<List<int>> coverBytes(Drama drama) async {
    final server = serverForSource(drama.source);
    final parts = drama.cover.split(':');
    if (parts.length < 4 || parts.first != 'emby-image') {
      throw EmbyFailure(tr('海报暂不可用'));
    }
    final itemId = parts[1];
    final imageType = parts[2];
    final tag = parts.sublist(3).join(':');
    return _bytes(
      server,
      '/emby/Items/$itemId/Images/$imageType',
      query: {
        if (tag.isNotEmpty) 'tag': tag,
        'maxWidth': '720',
        'quality': '90',
      },
    );
  }

  Future<void> reportProgress(
    PlaybackPlan plan, {
    required double position,
    required double duration,
    required bool paused,
  }) async {
    final active = _active[plan.session];
    if (active == null || position < 0) return;
    active
      ..position = position
      ..duration = duration
      ..paused = paused;
    try {
      if (!active.started) {
        await _request(
          active.server,
          'POST',
          '/emby/Sessions/Playing',
          body: _playbackBody(active, position, paused),
        );
        active.started = true;
      }
      await _request(
        active.server,
        'POST',
        '/emby/Sessions/Playing/Progress',
        body: _playbackBody(active, position, paused),
      );
    } catch (_) {}
  }

  Future<void> release(String session) async {
    final active = _active.remove(session);
    if (active == null || !active.started) return;
    try {
      await _request(
        active.server,
        'POST',
        '/emby/Sessions/Playing/Stopped',
        body: _playbackBody(active, active.position, true),
      );
    } catch (_) {}
  }

  Map<String, dynamic> _playbackBody(
    _ActivePlayback active,
    double position,
    bool paused,
  ) => {
    'ItemId': active.itemId,
    'MediaSourceId': active.mediaSourceId,
    'PlaySessionId': active.playSessionId,
    'PositionTicks': (position * 10000000).round(),
    'IsPaused': paused,
    'IsMuted': false,
    'PlayMethod': active.method,
    'RepeatMode': 'RepeatNone',
    'PlaybackRate': 1.0,
    'EventName': paused ? 'Pause' : 'TimeUpdate',
  };

  Future<Map<String, dynamic>> _item(EmbyServer server, String itemId) async =>
      _map(
        await _request(
          server,
          'GET',
          '/emby/Users/${server.userId}/Items/$itemId',
          query: {'Fields': _fields},
        ),
      );

  Future<List<Episode>> _episodes(
    EmbyServer server,
    Map<String, dynamic> item,
  ) async {
    final type = item['Type'] as String? ?? '';
    final Map<String, dynamic> result;
    if (type == 'Season') {
      result = _map(
        await _request(
          server,
          'GET',
          '/emby/Users/${server.userId}/Items',
          query: {
            'ParentId': item['Id'] as String? ?? '',
            'IncludeItemTypes': 'Episode',
            'Fields': _fields,
            'SortBy': 'IndexNumber',
            'SortOrder': 'Ascending',
          },
        ),
      );
    } else {
      result = _map(
        await _request(
          server,
          'GET',
          '/emby/Shows/${item['Id']}/Episodes',
          query: {'UserId': server.userId, 'Fields': _fields},
        ),
      );
    }
    final rows = _items(result)
      ..sort((a, b) {
        final season = intValue(a['ParentIndexNumber'])
            .compareTo(intValue(b['ParentIndexNumber']));
        return season != 0
            ? season
            : intValue(a['IndexNumber']).compareTo(intValue(b['IndexNumber']));
      });
    return [
      for (var i = 0; i < rows.length; i++) _episode(server, rows[i], i + 1),
    ];
  }

  Episode _episode(EmbyServer server, Map<String, dynamic> item, int number) {
    final itemId = item['Id'] as String? ?? '';
    final season = intValue(item['ParentIndexNumber']);
    final index = intValue(item['IndexNumber']);
    final name = item['Name'] as String? ?? '';
    final title = item['Type'] == 'Episode' && index > 0
        ? 'S${season.toString().padLeft(2, '0')}E${index.toString().padLeft(2, '0')}${name.isEmpty ? '' : ' $name'}'
        : name.isEmpty
        ? tr('播放')
        : name;
    return Episode({
      'id': '${server.id}:${item['SeriesId'] ?? itemId}:$itemId',
      'title': title,
      'currentEpisode': number,
      'embyItemId': itemId,
      'embySeriesId': item['SeriesId'] as String? ?? '',
      'season': season,
      'episodeNumber': index,
      'durationTicks': intValue(item['RunTimeTicks']),
    }, number);
  }

  Drama _drama(EmbyServer server, Map<String, dynamic> item) {
    final itemId = item['Id'] as String? ?? '';
    final type = item['Type'] as String? ?? '';
    final genres = [
      for (final genre in item['Genres'] as List? ?? const [])
        if (genre is String && genre.isNotEmpty) genre,
    ];
    final imageTags = _map(item['ImageTags']);
    final backdropTags = item['BackdropImageTags'] as List? ?? const [];
    final cover = imageTags['Primary'] is String
        ? 'emby-image:$itemId:Primary:${imageTags['Primary']}'
        : backdropTags.isNotEmpty
        ? 'emby-image:$itemId:Backdrop:${backdropTags.first}'
        : '';
    final userData = _map(item['UserData']);
    final year = intValue(item['ProductionYear']);
    final rating = item['CommunityRating'];
    final title = type == 'Episode'
        ? (item['SeriesName'] as String? ?? item['Name'] as String? ?? 'Emby')
        : item['Name'] as String? ?? 'Emby';
    return Drama(
      id: '${server.id}:$itemId',
      source: server.id,
      sourceId: itemId,
      title: title,
      description: item['Overview'] as String? ?? '',
      cover: cover,
      episodes: type == 'Movie' || type == 'Episode'
          ? 1
          : intValue(item['RecursiveItemCount']) > 0
          ? intValue(item['RecursiveItemCount'])
          : intValue(item['ChildCount']),
      category:
          genres.firstOrNull ??
          switch (type) {
            'Movie' => tr('电影'),
            'Series' => tr('剧集'),
            'Season' => tr('季'),
            _ => 'Emby',
          },
      vip: false,
      heat: year > 0 ? '$year' : '',
      onlineDate: (item['PremiereDate'] as String? ?? '').split('T').first,
      score: rating is num ? rating.toStringAsFixed(1) : '',
      tags: genres,
      releaseStatus: switch (item['Status']) {
        'Continuing' => 'ongoing',
        'Ended' => 'finished',
        _ => '',
      },
      badge: userData['Played'] == true ? tr('已看') : '',
    );
  }

  Map<String, dynamic> _chooseMediaSource(
    List<Map<String, dynamic>> sources,
    int quality,
  ) {
    final sorted = [...sources]
      ..sort((a, b) {
        int rank(Map<String, dynamic> source) =>
            (source['SupportsDirectPlay'] == true ? 2 : 0) +
            (source['SupportsDirectStream'] == true ? 1 : 0);
        final direct = rank(b).compareTo(rank(a));
        return direct != 0
            ? direct
            : _mediaHeight(b).compareTo(_mediaHeight(a));
      });
    if (quality > 0) {
      final fitting = sorted.where((source) {
        final height = _mediaHeight(source);
        return height > 0 && height <= quality;
      }).firstOrNull;
      if (fitting != null) return fitting;
    }
    return sorted.first;
  }

  int _mediaHeight(Map<String, dynamic> source) {
    var height = intValue(source['Height']);
    for (final row in source['MediaStreams'] as List? ?? const []) {
      if (row is! Map) continue;
      final stream = Map<String, dynamic>.from(row);
      if (stream['Type'] == 'Video') {
        height = height > intValue(stream['Height'])
            ? height
            : intValue(stream['Height']);
      }
    }
    return height;
  }

  List<ExternalSubtitle> _subtitles(
    EmbyServer server,
    String itemId,
    Map<String, dynamic> source,
  ) {
    final mediaSourceId = source['Id'] as String? ?? itemId;
    final subtitles = <ExternalSubtitle>[];
    for (final row in source['MediaStreams'] as List? ?? const []) {
      if (row is! Map) continue;
      final stream = Map<String, dynamic>.from(row);
      if (stream['Type'] != 'Subtitle') continue;
      final external =
          stream['IsExternal'] == true ||
          stream['DeliveryMethod'] == 'External';
      if (!external) continue;
      final index = intValue(stream['Index']);
      final codec = (stream['Codec'] as String? ?? 'srt').toLowerCase();
      final delivery = stream['DeliveryUrl'] as String? ?? '';
      final url = delivery.isNotEmpty
          ? _withToken(server, _absolute(server, delivery))
          : _uri(
              server,
              '/emby/Videos/$itemId/$mediaSourceId/Subtitles/$index/Stream.$codec',
              {'api_key': server.token},
            ).toString();
      subtitles.add(
        ExternalSubtitle(
          url: url,
          title:
              stream['DisplayTitle'] as String? ??
              stream['Title'] as String? ??
              stream['Language'] as String? ??
              tr('字幕'),
          language: stream['Language'] as String? ?? '',
          codec: codec,
          isDefault: stream['IsDefault'] == true,
        ),
      );
    }
    subtitles.sort((a, b) {
      if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
      int chinese(ExternalSubtitle subtitle) =>
          subtitle.language.toLowerCase().startsWith('zh') ||
              subtitle.language.toLowerCase().contains('chi') ||
              subtitle.title.contains('中文') ||
              subtitle.title.contains('简体') ||
              subtitle.title.contains('繁体')
          ? 0
          : 1;
      return chinese(a).compareTo(chinese(b));
    });
    return subtitles;
  }

  String _encodeSession(
    EmbyServer server,
    String itemId,
    String mediaSourceId,
    String playSessionId,
    String method,
  ) =>
      'emby:${base64Url.encode(utf8.encode(jsonEncode({'server': server.id, 'item': itemId, 'source': mediaSourceId, 'playSession': playSessionId, 'method': method})))}';

  Uri _uri(EmbyServer server, String path, Map<String, String> query) {
    final base = Uri.parse(server.baseUrl);
    return base.replace(path: '${base.path}$path', queryParameters: query);
  }

  String _absolute(EmbyServer server, String value) {
    if (value.startsWith('http://') || value.startsWith('https://'))
      return value;
    final base = Uri.parse(server.baseUrl);
    return base.resolve(value).toString();
  }

  String _withToken(EmbyServer server, String value) {
    final uri = Uri.parse(value);
    if (uri.queryParameters.containsKey('api_key')) return value;
    return uri
        .replace(
          queryParameters: {...uri.queryParameters, 'api_key': server.token},
        )
        .toString();
  }

  Future<dynamic> _request(
    EmbyServer server,
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, dynamic>? body,
    bool auth = true,
  }) async {
    final bytes = await _send(
      server,
      method,
      path,
      query: query,
      body: body,
      auth: auth,
    );
    if (bytes.isEmpty) return const <String, dynamic>{};
    try {
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw EmbyFailure(tr('Emby 服务器返回了无法识别的数据'));
    }
  }

  Future<List<int>> _bytes(
    EmbyServer server,
    String path, {
    Map<String, String> query = const {},
  }) => _send(server, 'GET', path, query: query);

  Future<List<int>> _send(
    EmbyServer server,
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, dynamic>? body,
    bool auth = true,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback = server.allowInsecure
          ? (certificate, host, port) => true
          : null;
    try {
      final request = await client.openUrl(method, _uri(server, path, query));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set(
          'X-Emby-Authorization',
          'MediaBrowser Client="Candy", Device="Candy", DeviceId="${server.id}", Version="2.2.0"',
        );
      if (auth && server.token.isNotEmpty) {
        request.headers.set('X-Emby-Token', server.token);
      }
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.headers
          ..contentType = ContentType.json
          ..contentLength = encoded.length;
        request.add(encoded);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final bytes = await response.fold<List<int>>(
        [],
        (all, chunk) => all..addAll(chunk),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw EmbyFailure(switch (response.statusCode) {
          401 || 403 => tr('Emby 登录已失效，请重新添加服务器'),
          404 => tr('Emby 内容不存在或已被删除'),
          _ => tr('Emby 请求失败（{0}）', [response.statusCode]),
        });
      }
      return bytes;
    } on EmbyFailure {
      rethrow;
    } on TimeoutException {
      throw EmbyFailure(tr('连接 Emby 服务器超时'));
    } on SocketException {
      throw EmbyFailure(tr('无法连接 Emby 服务器，请检查地址和网络'));
    } on HandshakeException {
      throw EmbyFailure(tr('Emby 服务器证书校验失败'));
    } finally {
      client.close(force: true);
    }
  }

  Map<String, dynamic> _map(Object? value) => value is Map
      ? Map<String, dynamic>.from(value)
      : const <String, dynamic>{};

  List<Map<String, dynamic>> _items(Map<String, dynamic> result) => [
    for (final row in result['Items'] as List? ?? const [])
      if (row is Map) Map<String, dynamic>.from(row),
  ];
}
