import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'models.dart';

/// 本地文件 / 网址直连播放（借鉴 FongMi）。
///
/// 不走站源解析：Drama.source 标记为 [localSourceId]/[urlSourceId]，
/// Episode.raw['directUrl'] 带真实地址，PlaybackLoader 据此直接构造
/// PlaybackPlan。这两个 source 未注册为 SourceSite，LocalStore 的
/// allowsSource 恒为 false，观看历史/收藏/追剧天然隔离（saveWatch
/// 直接丢弃），不会写脏历史；PlaybackSession 对直连源另有显式隔离。

const localSourceId = 'local';
const urlSourceId = 'url';

bool isDirectSource(String source) =>
    source == localSourceId || source == urlSourceId;

const directVideoExtensions = [
  'mp4',
  'mkv',
  'avi',
  'mov',
  'webm',
  'flv',
  'ts',
  'm4v',
  'wmv',
  'mpg',
  'mpeg',
  '3gp',
  'rmvb',
  'm3u8',
];
const directAudioExtensions = [
  'mp3',
  'm4a',
  'aac',
  'flac',
  'wav',
  'ogg',
  'opus',
  'wma',
];

String _extensionOf(String nameOrUrl) {
  final path = Uri.tryParse(nameOrUrl)?.path ?? nameOrUrl;
  final name = path.split('/').last.split(r'\').last;
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

bool isDirectAudio(String nameOrUrl) =>
    directAudioExtensions.contains(_extensionOf(nameOrUrl));

/// 文件名去扩展名作集标题；无扩展名原样返回。
String directTitleOf(String name) {
  final base = name.split('/').last.split(r'\').last.trim();
  final dot = base.lastIndexOf('.');
  final title = dot > 0 ? base.substring(0, dot) : base;
  return title.isEmpty ? tr('本地文件') : title;
}

Episode _directEpisode({
  required int index,
  required String title,
  required String directUrl,
  required bool local,
}) => Episode({
  'id': 'direct-$index',
  'title': title,
  'currentEpisode': index + 1,
  'directUrl': directUrl,
  'directLocal': local,
  if (isDirectAudio(directUrl) || isDirectAudio(title)) 'mediaType': 'audio',
}, index + 1);

/// 多选本地文件作选集：单文件时剧名=文件名，多文件时剧名「本地文件」，
/// 每集标题为各自文件名。id 取首文件路径，保证同一批文件片头记忆稳定。
DramaDetail localFilesDetail(List<({String path, String name})> files) {
  final episodes = [
    for (var i = 0; i < files.length; i++)
      _directEpisode(
        index: i,
        title: directTitleOf(files[i].name),
        directUrl: files[i].path.startsWith('content://')
            ? files[i].path
            : Uri.file(files[i].path).toString(),
        local: true,
      ),
  ];
  return DramaDetail(
    Drama(
      id: 'local:${files.first.path}',
      source: localSourceId,
      title: files.length == 1 ? directTitleOf(files.first.name) : tr('本地文件'),
      episodes: episodes.length,
      category: tr('本地播放'),
    ),
    episodes,
  );
}

/// 校验并规范化用户输入的播放网址；无效返回 null。
/// 只接受 http/https（m3u8/mp4 等直链），不接受 file:// 等本地协议，
/// 本地文件请走文件选择，避免网址输入绕过文件权限。
String? normalizePlayUrl(String input) {
  final text = input.trim();
  if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(text);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri.toString();
}

String urlTitleOf(String url) {
  final uri = Uri.tryParse(url);
  // pathSegments 已解码一层；再解一层兼容双重编码，裸 Unicode 会抛错则用原样。
  var segment = uri == null || uri.pathSegments.isEmpty
      ? ''
      : uri.pathSegments.last;
  try {
    segment = Uri.decodeComponent(segment);
  } on ArgumentError {
    // 保持已解码的 segment。
  }
  if (segment.isNotEmpty) return directTitleOf(segment);
  return uri?.host ?? tr('网址播放');
}

DramaDetail urlDetail(String url, {String title = ''}) {
  final name = title.trim().isEmpty ? urlTitleOf(url) : title.trim();
  return DramaDetail(
    Drama(
      id: 'url:$url',
      source: urlSourceId,
      title: name,
      episodes: 1,
      category: tr('网址播放'),
    ),
    [_directEpisode(index: 0, title: name, directUrl: url, local: false)],
  );
}

/// PlaybackLoader 用：直连集直接构造计划，session 为空不占站源会话。
PlaybackPlan? directPlanOf(Drama drama, Episode episode) {
  if (!isDirectSource(drama.source)) return null;
  final url = episode.raw['directUrl'] as String? ?? '';
  if (url.isEmpty) return null;
  return PlaybackPlan(url: url, local: episode.raw['directLocal'] == true);
}

class UrlPlayEntry {
  const UrlPlayEntry({required this.url, required this.title, this.at = 0});

  final String url;
  final String title;
  final int at;

  Map<String, dynamic> toJson() => {'url': url, 'title': title, 'at': at};

  static UrlPlayEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final url = value['url'] as String? ?? '';
    if (normalizePlayUrl(url) == null) return null;
    return UrlPlayEntry(
      url: url,
      title: value['title'] as String? ?? '',
      at: value['at'] as int? ?? 0,
    );
  }
}

/// 最近播放网址历史，存 SharedPreferences 旁路键，可逐条删除。
class UrlPlayHistory {
  UrlPlayHistory(this.preferences);

  final SharedPreferences preferences;

  static const _key = 'directUrlHistory.v1';
  static const capacity = 30;

  List<UrlPlayEntry> get entries {
    try {
      final decoded = jsonDecode(preferences.getString(_key) ?? '[]');
      if (decoded is! List) return const [];
      return [for (final row in decoded) ?UrlPlayEntry.fromJson(row)]
          .take(capacity)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _write(List<UrlPlayEntry> rows) => preferences.setString(
    _key,
    jsonEncode([for (final row in rows.take(capacity)) row.toJson()]),
  );

  Future<void> add(String url, {String title = '', int? at}) => _write([
    UrlPlayEntry(
      url: url,
      title: title.trim(),
      at: at ?? DateTime.now().millisecondsSinceEpoch,
    ),
    for (final entry in entries)
      if (entry.url != url) entry,
  ]);

  Future<void> remove(String url) => _write([
    for (final entry in entries)
      if (entry.url != url) entry,
  ]);

  Future<void> clear() => preferences.remove(_key);
}
