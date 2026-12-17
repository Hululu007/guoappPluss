/// 落雪听歌数据模型。歌曲的 [musicInfo] 按落雪内部格式保存
/// （songmid/hash/strMediaMid 等平台字段原样透传给音源脚本），
/// 这样社区音源脚本拿到的数据与在落雪本体里一致。
library;

const musicPlatforms = <String, String>{
  'wy': '网易云',
  'kw': '酷我',
  'kg': '酷狗',
  'tx': 'QQ音乐',
  'mg': '咪咕',
};

/// 音质档位从低到高，选音质时在脚本声明与歌曲可用档位里取最接近目标的。
const musicQualities = ['128k', '320k', 'flac', 'flac24bit'];

class MusicSong {
  const MusicSong({
    required this.source,
    required this.name,
    required this.singer,
    this.albumName = '',
    this.img = '',
    this.interval = 0,
    this.musicInfo = const {},
  });

  final String source;
  final String name;
  final String singer;
  final String albumName;
  final String img;

  /// 时长（秒），0 表示未知。
  final int interval;
  final Map<String, Object?> musicInfo;

  String get key =>
      '$source:${musicInfo['songmid'] ?? musicInfo['hash'] ?? name}';
  String get platformName => musicPlatforms[source] ?? source;
  String get durationText {
    if (interval <= 0) return '';
    final minutes = interval ~/ 60;
    final seconds = (interval % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  List<String> get types {
    final raw = musicInfo['types'];
    if (raw is List) {
      return [
        for (final item in raw)
          if (item is Map && item['type'] is String) item['type'] as String,
      ];
    }
    return const [];
  }

  MusicSong copyWith({String? img}) => MusicSong(
    source: source,
    name: name,
    singer: singer,
    albumName: albumName,
    img: img ?? this.img,
    interval: interval,
    musicInfo: {...musicInfo, if (img != null) 'img': img},
  );

  Map<String, Object?> toJson() => {
    'source': source,
    'name': name,
    'singer': singer,
    'albumName': albumName,
    'img': img,
    'interval': interval,
    'musicInfo': musicInfo,
  };

  factory MusicSong.fromJson(Map<String, Object?> json) => MusicSong(
    source: json['source'] as String? ?? '',
    name: json['name'] as String? ?? '',
    singer: json['singer'] as String? ?? '',
    albumName: json['albumName'] as String? ?? '',
    img: json['img'] as String? ?? '',
    interval: (json['interval'] as num?)?.toInt() ?? 0,
    musicInfo: json['musicInfo'] is Map
        ? Map<String, Object?>.from(json['musicInfo'] as Map)
        : const {},
  );
}

/// 一个已导入的落雪音源脚本及其声明的平台能力。
class LxSourceScript {
  const LxSourceScript({
    required this.id,
    required this.name,
    this.version = '',
    this.author = '',
    this.description = '',
    required this.script,
    this.sources = const {},
    this.enabled = true,
    this.sourceUrl = '',
  });

  /// Go 侧脚本哈希，调用 lxRequest 时定位实例。
  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final String script;

  /// 平台 -> {name, actions, qualitys}
  final Map<String, Map<String, Object?>> sources;
  final bool enabled;

  /// 链接导入时的来源地址（粘贴/文件导入为空），自动保存便于更新重导。
  final String sourceUrl;

  bool supports(String platform, String action) {
    final declared = sources[platform];
    if (declared == null) return false;
    final actions = declared['actions'];
    return actions is List && actions.contains(action);
  }

  List<String> qualitysOf(String platform) {
    final raw = sources[platform]?['qualitys'];
    return raw is List ? [for (final item in raw) '$item'] : const [];
  }

  String get platformSummary => [
    for (final platform in sources.keys) musicPlatforms[platform] ?? platform,
  ].join(' · ');

  LxSourceScript copyWith({bool? enabled, String? sourceUrl}) => LxSourceScript(
    id: id,
    name: name,
    version: version,
    author: author,
    description: description,
    script: script,
    sources: sources,
    enabled: enabled ?? this.enabled,
    sourceUrl: sourceUrl ?? this.sourceUrl,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'author': author,
    'description': description,
    'script': script,
    'sources': sources,
    'enabled': enabled,
    'sourceUrl': sourceUrl,
  };

  factory LxSourceScript.fromJson(Map<String, Object?> json) => LxSourceScript(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '未命名音源',
    version: json['version'] as String? ?? '',
    author: json['author'] as String? ?? '',
    description: json['description'] as String? ?? '',
    script: json['script'] as String? ?? '',
    sources: json['sources'] is Map
        ? {
            for (final entry in (json['sources'] as Map).entries)
              '${entry.key}': entry.value is Map
                  ? Map<String, Object?>.from(entry.value as Map)
                  : <String, Object?>{},
          }
        : const {},
    enabled: json['enabled'] != false,
    sourceUrl: json['sourceUrl'] as String? ?? '',
  );
}

class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.name,
    this.songs = const [],
  });

  final String id;
  final String name;
  final List<MusicSong> songs;

  MusicPlaylist copyWith({String? name, List<MusicSong>? songs}) =>
      MusicPlaylist(
        id: id,
        name: name ?? this.name,
        songs: songs ?? this.songs,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'songs': [for (final song in songs) song.toJson()],
  };

  factory MusicPlaylist.fromJson(Map<String, Object?> json) => MusicPlaylist(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '未命名歌单',
    songs: json['songs'] is List
        ? [
            for (final item in json['songs'] as List)
              if (item is Map)
                MusicSong.fromJson(Map<String, Object?>.from(item)),
          ]
        : const [],
  );
}

/// 平台歌单（搜索结果，如网易云歌单），点开后拉歌曲。
class RemotePlaylist {
  const RemotePlaylist({
    required this.source,
    required this.id,
    required this.name,
    this.cover = '',
    this.count = 0,
    this.author = '',
  });

  final String source;
  final String id;
  final String name;
  final String cover;
  final int count;
  final String author;
}

class LyricLine {
  const LyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

/// 解析 LRC 歌词：支持 [mm:ss.xx] 多时间标签与 [offset:] 偏移。
List<LyricLine> parseLrc(String raw) {
  final tag = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]');
  final offsetMatch = RegExp(r'\[offset:\s*(-?\d+)\]').firstMatch(raw);
  final offset = offsetMatch == null ? 0 : int.parse(offsetMatch.group(1)!);
  final lines = <LyricLine>[];
  for (final row in raw.split('\n')) {
    final matches = tag.allMatches(row).toList();
    if (matches.isEmpty) continue;
    final text = row.replaceAll(tag, '').trim();
    if (text.isEmpty) continue;
    for (final match in matches) {
      final minutes = int.parse(match.group(1)!);
      final seconds = double.parse(match.group(2)!);
      final at = Duration(
        milliseconds: (minutes * 60 + seconds) * 1000 ~/ 1 + offset,
      );
      lines.add(LyricLine(at.isNegative ? Duration.zero : at, text));
    }
  }
  lines.sort((a, b) => a.time.compareTo(b.time));
  return lines;
}

/// 在脚本声明音质与歌曲可用音质中挑最接近 [preferred] 的一档：
/// 先取不高于目标的最高档，没有则取最低可用档。
String pickQuality(
  String preferred,
  List<String> declared,
  List<String> songTypes,
) {
  var available = declared.where(musicQualities.contains).toList();
  if (songTypes.isNotEmpty) {
    final both = available.where(songTypes.contains).toList();
    if (both.isNotEmpty) available = both;
  }
  if (available.isEmpty) return preferred;
  available.sort(
    (a, b) => musicQualities.indexOf(a).compareTo(musicQualities.indexOf(b)),
  );
  final target = musicQualities.indexOf(preferred);
  var chosen = available.first;
  for (final quality in available) {
    if (musicQualities.indexOf(quality) <= target) chosen = quality;
  }
  return chosen;
}
