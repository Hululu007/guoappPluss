import 'dart:convert';

import 'live_models.dart';

/// 直播播放列表解析：M3U / TXT（FongMi 风格）/ JSON（FongMi lives 与
/// 简单数组）。同分组同名频道合并为多线路，线路去重。

/// 自动识别格式并解析。[sourceId] 用于给展开的子订阅生成稳定 id。
LivePlaylist parseLivePlaylist(String text, {String sourceId = ''}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const LivePlaylist();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    final json = _tryJson(trimmed, sourceId);
    if (json != null) return json;
  }
  if (trimmed.contains('#EXTM3U') || trimmed.contains('#EXTINF')) {
    return _parseM3u(trimmed);
  }
  return _parseTxt(trimmed);
}

/// 合并同（分组, 名称）频道的多条线路，保持首次出现顺序。
List<LiveChannel> mergeLiveChannels(Iterable<LiveChannel> channels) {
  final order = <String>[];
  final byKey = <String, LiveChannel>{};
  for (final channel in channels) {
    if (channel.name.trim().isEmpty || channel.lines.isEmpty) continue;
    final key = '${channel.group}\u0000${channel.key}';
    final existing = byKey[key];
    if (existing == null) {
      order.add(key);
      byKey[key] = channel.copyWith(lines: _dedupeLines(channel.lines));
    } else {
      byKey[key] = existing.copyWith(
        logo: existing.logo.isNotEmpty ? existing.logo : channel.logo,
        tvgId: existing.tvgId.isNotEmpty ? existing.tvgId : channel.tvgId,
        lines: _dedupeLines([...existing.lines, ...channel.lines]),
      );
    }
  }
  return [for (final key in order) byKey[key]!];
}

List<LiveLine> _dedupeLines(List<LiveLine> lines) {
  final seen = <String>{};
  return [
    for (final line in lines)
      if (line.url.isNotEmpty && seen.add(line.url)) line,
  ];
}

/// 解析 `url|User-Agent=...&Referer=...` 管道头格式（TXT/M3U 常见）。
LiveLine parseLiveLine(String raw, [Map<String, String> base = const {}]) {
  final parts = raw.trim().split('|');
  final headers = {...base};
  for (final part in parts.skip(1)) {
    for (final pair in part.split('&')) {
      final index = pair.indexOf('=');
      if (index <= 0) continue;
      final name = pair.substring(0, index).trim();
      final value = pair.substring(index + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      headers[_canonicalHeader(name)] = value;
    }
  }
  return LiveLine(parts.first.trim(), headers);
}

String _canonicalHeader(String name) => switch (name.toLowerCase()) {
  'user-agent' || 'ua' => 'User-Agent',
  'referer' || 'referrer' => 'Referer',
  'cookie' => 'Cookie',
  'origin' => 'Origin',
  _ => name,
};

bool _isStreamUrl(String value) =>
    value.startsWith('http://') ||
    value.startsWith('https://') ||
    value.startsWith('rtmp://') ||
    value.startsWith('rtsp://') ||
    value.startsWith('udp://') ||
    value.startsWith('rtp://');

// ---------------------------------------------------------------- M3U

final _attrPattern = RegExp(r'([\w-]+)="([^"]*)"');

LivePlaylist _parseM3u(String text) {
  final channels = <LiveChannel>[];
  final epgUrls = <String>[];
  String? pendingName;
  var pendingGroup = '';
  var pendingLogo = '';
  var pendingTvgId = '';
  var pendingHeaders = <String, String>{};

  void reset() {
    pendingName = null;
    pendingGroup = '';
    pendingLogo = '';
    pendingTvgId = '';
    pendingHeaders = {};
  }

  for (final rawLine in const LineSplitter().convert(text)) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTM3U')) {
      for (final match in _attrPattern.allMatches(line)) {
        final key = match.group(1)!.toLowerCase();
        if (key == 'x-tvg-url' || key == 'url-tvg' || key == 'tvg-url') {
          epgUrls.addAll(
            match
                .group(2)!
                .split(',')
                .map((url) => url.trim())
                .where((url) => url.isNotEmpty),
          );
        }
      }
      continue;
    }
    if (line.startsWith('#EXTINF')) {
      reset();
      final attrs = {
        for (final match in _attrPattern.allMatches(line))
          match.group(1)!.toLowerCase(): match.group(2)!.trim(),
      };
      pendingTvgId = attrs['tvg-id'] ?? '';
      pendingLogo = attrs['tvg-logo'] ?? attrs['logo'] ?? '';
      // group-title 可能写多个分组（; 分隔），只进第一个，避免频道重复。
      pendingGroup = (attrs['group-title'] ?? '').split(';').first.trim();
      pendingName = _extinfName(line, attrs['tvg-name']);
      continue;
    }
    if (line.startsWith('#EXTVLCOPT:')) {
      final option = line.substring('#EXTVLCOPT:'.length);
      final index = option.indexOf('=');
      if (index > 0) {
        final key = option.substring(0, index).trim().toLowerCase();
        final value = option.substring(index + 1).trim();
        if (key == 'http-user-agent') pendingHeaders['User-Agent'] = value;
        if (key == 'http-referrer' || key == 'http-referer') {
          pendingHeaders['Referer'] = value;
        }
      }
      continue;
    }
    if (line.startsWith('#')) continue;
    final name = pendingName;
    if (name == null || name.isEmpty) {
      reset();
      continue;
    }
    channels.add(
      LiveChannel(
        name: name,
        group: pendingGroup,
        logo: pendingLogo,
        tvgId: pendingTvgId,
        lines: [parseLiveLine(line, pendingHeaders)],
      ),
    );
    reset();
  }
  return LivePlaylist(channels: mergeLiveChannels(channels), epgUrls: epgUrls);
}

/// #EXTINF:-1 attrs...,频道名 —— 名称是引号外最后一个逗号之后的部分。
String _extinfName(String line, String? tvgName) {
  var inQuotes = false;
  var comma = -1;
  for (var i = 0; i < line.length; i++) {
    final char = line[i];
    if (char == '"') inQuotes = !inQuotes;
    if (char == ',' && !inQuotes) comma = i;
  }
  final name = comma >= 0 ? line.substring(comma + 1).trim() : '';
  return name.isNotEmpty ? name : (tvgName ?? '').trim();
}

// ---------------------------------------------------------------- TXT

/// FongMi TXT：`分组名,#genre#` 开分组，`频道名,url` 一行一线路，
/// 同名多行合并；url 也可用 `#` 连接多条线路。
LivePlaylist _parseTxt(String text) {
  final channels = <LiveChannel>[];
  var group = '';
  for (final rawLine in const LineSplitter().convert(text)) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('//')) continue;
    final comma = line.indexOf(',');
    if (comma <= 0) continue;
    final name = line.substring(0, comma).trim();
    final rest = line.substring(comma + 1).trim();
    if (rest.toLowerCase().startsWith('#genre#')) {
      group = name;
      continue;
    }
    final lines = [
      for (final part in rest.split('#'))
        if (_isStreamUrl(part.trim().split('|').first.trim()))
          parseLiveLine(part),
    ];
    if (lines.isEmpty) continue;
    channels.add(LiveChannel(name: name, group: group, lines: lines));
  }
  return LivePlaylist(channels: mergeLiveChannels(channels));
}

// ---------------------------------------------------------------- JSON

LivePlaylist? _tryJson(String text, String sourceId) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is Map) {
    final map = Map<String, Object?>.from(decoded);
    final lives = map['lives'];
    if (lives is List) return _parseLives(lives, sourceId);
    for (final key in const ['channels', 'data', 'list', 'items']) {
      if (map[key] is List) return _parseChannelArray(map[key] as List);
    }
    return const LivePlaylist();
  }
  if (decoded is List) return _parseChannelArray(decoded);
  return const LivePlaylist();
}

/// FongMi lives：每项是一个子订阅源（url 指向 m3u/txt 播放列表）。
LivePlaylist _parseLives(List<Object?> lives, String sourceId) {
  final sources = <LiveSubscription>[];
  for (final (index, item) in lives.indexed) {
    if (item is! Map) continue;
    final map = Map<String, Object?>.from(item);
    final url = (map['url'] as String? ?? '').trim();
    if (url.isEmpty) continue;
    sources.add(
      LiveSubscription(
        id: '${sourceId.isEmpty ? 'live' : sourceId}-$index',
        name: (map['name'] as String? ?? '').trim().isEmpty
            ? '直播源 ${index + 1}'
            : (map['name'] as String).trim(),
        url: url,
        epgUrl: (map['epg'] as String? ?? '').trim(),
        logo: (map['logo'] as String? ?? '').trim(),
      ),
    );
  }
  return LivePlaylist(sources: sources);
}

/// 简单数组：[{name,url,logo,group}]，或分组嵌套
/// [{name/group, channels:[{name,url}]}]；url 可为数组或 `#` 连接。
LivePlaylist _parseChannelArray(List<Object?> rows) {
  final channels = <LiveChannel>[];
  for (final item in rows) {
    if (item is! Map) continue;
    final map = Map<String, Object?>.from(item);
    final nested = map['channels'] ?? map['list'] ?? map['items'];
    if (nested is List) {
      final group = (map['group'] as String? ?? map['name'] as String? ?? '')
          .trim();
      for (final child in nested) {
        if (child is Map) {
          final channel = _channelFromMap(
            Map<String, Object?>.from(child),
            group,
          );
          if (channel != null) channels.add(channel);
        }
      }
      continue;
    }
    final channel = _channelFromMap(map, '');
    if (channel != null) channels.add(channel);
  }
  return LivePlaylist(channels: mergeLiveChannels(channels));
}

LiveChannel? _channelFromMap(Map<String, Object?> map, String group) {
  final name = (map['name'] as String? ?? map['title'] as String? ?? '').trim();
  if (name.isEmpty) return null;
  final headers = <String, String>{
    if ((map['ua'] as String? ?? '').trim().isNotEmpty)
      'User-Agent': (map['ua'] as String).trim(),
    if ((map['referer'] as String? ?? '').trim().isNotEmpty)
      'Referer': (map['referer'] as String).trim(),
  };
  final rawUrls = <String>[];
  void collect(Object? value) {
    if (value is String) {
      rawUrls.addAll(value.split('#'));
    } else if (value is List) {
      for (final item in value) {
        collect(item);
      }
    }
  }

  collect(map['urls'] ?? map['url'] ?? map['src']);
  final lines = [
    for (final url in rawUrls)
      if (_isStreamUrl(url.trim().split('|').first.trim()))
        parseLiveLine(url, headers),
  ];
  if (lines.isEmpty) return null;
  return LiveChannel(
    name: name,
    group: (map['group'] as String? ?? '').trim().isNotEmpty
        ? (map['group'] as String).trim()
        : group,
    logo: (map['logo'] as String? ?? map['icon'] as String? ?? '').trim(),
    tvgId: (map['tvgId'] as String? ?? map['tvg-id'] as String? ?? '').trim(),
    lines: lines,
  );
}
