/// 直播数据模型（借鉴 FongMi lives 结构，糖果自有实现）。
/// 纯 Dart，不依赖 Flutter，便于单测。
library;

/// 一条播放线路：地址 + 可选请求头（UA/Referer 等）。
class LiveLine {
  const LiveLine(this.url, [this.headers = const {}]);

  final String url;
  final Map<String, String> headers;

  Map<String, Object?> toJson() => {
    'url': url,
    if (headers.isNotEmpty) 'headers': headers,
  };

  factory LiveLine.fromJson(Map<String, Object?> json) =>
      LiveLine(json['url'] as String? ?? '', {
        for (final entry in (json['headers'] as Map? ?? const {}).entries)
          entry.key.toString(): entry.value.toString(),
      });

  @override
  bool operator ==(Object other) =>
      other is LiveLine &&
      other.url == url &&
      _mapEquals(other.headers, headers);

  @override
  int get hashCode => Object.hash(url, headers.length);
}

bool _mapEquals(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// 一个频道：多条线路（同名合并），带分组/台标/EPG 匹配 id。
class LiveChannel {
  const LiveChannel({
    required this.name,
    this.group = '',
    this.logo = '',
    this.tvgId = '',
    this.lines = const [],
  });

  final String name;
  final String group;
  final String logo;

  /// M3U tvg-id，用于匹配 XMLTV EPG；为空时按名称匹配。
  final String tvgId;
  final List<LiveLine> lines;

  /// 收藏/去重键：名称归一化（去空白、小写），跨订阅刷新保持稳定。
  String get key => liveChannelKey(name);

  LiveChannel copyWith({
    String? group,
    String? logo,
    String? tvgId,
    List<LiveLine>? lines,
  }) => LiveChannel(
    name: name,
    group: group ?? this.group,
    logo: logo ?? this.logo,
    tvgId: tvgId ?? this.tvgId,
    lines: lines ?? this.lines,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    if (group.isNotEmpty) 'group': group,
    if (logo.isNotEmpty) 'logo': logo,
    if (tvgId.isNotEmpty) 'tvgId': tvgId,
    'lines': [for (final line in lines) line.toJson()],
  };

  factory LiveChannel.fromJson(Map<String, Object?> json) => LiveChannel(
    name: json['name'] as String? ?? '',
    group: json['group'] as String? ?? '',
    logo: json['logo'] as String? ?? '',
    tvgId: json['tvgId'] as String? ?? '',
    lines: [
      for (final item in json['lines'] as List? ?? const [])
        if (item is Map) LiveLine.fromJson(Map<String, Object?>.from(item)),
    ].where((line) => line.url.isNotEmpty).toList(),
  );
}

String liveChannelKey(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');

/// 一个直播订阅：来源（URL/粘贴文本/本地文件）+ 缓存的频道 + EPG 地址。
class LiveSubscription {
  const LiveSubscription({
    required this.id,
    required this.name,
    this.url = '',
    this.epgUrl = '',
    this.logo = '',
    this.channels = const [],
    this.updatedAt = 0,
    this.error = '',
  });

  final String id;
  final String name;

  /// 订阅地址；粘贴文本/本地文件导入时为空（不可刷新，只能重新导入）。
  final String url;

  /// XMLTV EPG 地址，随订阅保存；可来自 FongMi lives 的 epg 字段或手动填写。
  final String epgUrl;
  final String logo;
  final List<LiveChannel> channels;

  /// 最近一次成功拉取的毫秒时间戳。
  final int updatedAt;

  /// 最近一次刷新失败原因（成功后清空）。
  final String error;

  bool get refreshable => url.isNotEmpty;

  LiveSubscription copyWith({
    String? name,
    String? url,
    String? epgUrl,
    String? logo,
    List<LiveChannel>? channels,
    int? updatedAt,
    String? error,
  }) => LiveSubscription(
    id: id,
    name: name ?? this.name,
    url: url ?? this.url,
    epgUrl: epgUrl ?? this.epgUrl,
    logo: logo ?? this.logo,
    channels: channels ?? this.channels,
    updatedAt: updatedAt ?? this.updatedAt,
    error: error ?? this.error,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (url.isNotEmpty) 'url': url,
    if (epgUrl.isNotEmpty) 'epgUrl': epgUrl,
    if (logo.isNotEmpty) 'logo': logo,
    'updatedAt': updatedAt,
    if (error.isNotEmpty) 'error': error,
    'channels': [for (final channel in channels) channel.toJson()],
  };

  factory LiveSubscription.fromJson(Map<String, Object?> json) =>
      LiveSubscription(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        url: json['url'] as String? ?? '',
        epgUrl: json['epgUrl'] as String? ?? '',
        logo: json['logo'] as String? ?? '',
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
        error: json['error'] as String? ?? '',
        channels: [
          for (final item in json['channels'] as List? ?? const [])
            if (item is Map)
              LiveChannel.fromJson(Map<String, Object?>.from(item)),
        ].where((channel) => channel.lines.isNotEmpty).toList(),
      );
}

/// 收藏频道：存频道快照，订阅被删/刷新后仍可播放。
typedef LiveFavorite = LiveChannel;

List<LiveFavorite> liveFavoritesFromJson(Object? raw) => [
  for (final item in raw as List? ?? const [])
    if (item is Map) LiveChannel.fromJson(Map<String, Object?>.from(item)),
].where((channel) => channel.lines.isNotEmpty).toList();

List<Map<String, Object?>> liveFavoritesToJson(List<LiveFavorite> favorites) =>
    [for (final channel in favorites) channel.toJson()];

/// 解析结果：频道列表，或 FongMi lives 展开出的子订阅源。
class LivePlaylist {
  const LivePlaylist({
    this.channels = const [],
    this.sources = const [],
    this.epgUrls = const [],
  });

  final List<LiveChannel> channels;

  /// FongMi `{lives:[...]}` 格式展开的子订阅（name/url/epg/logo）。
  final List<LiveSubscription> sources;

  /// 播放列表头部声明的 EPG 地址（M3U x-tvg-url / url-tvg）。
  final List<String> epgUrls;

  bool get isEmpty => channels.isEmpty && sources.isEmpty;
}
