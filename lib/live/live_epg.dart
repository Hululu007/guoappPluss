import 'live_models.dart';

/// XMLTV EPG 解析（纯 Dart 正则解析，不引入 xml 依赖）。
/// 频道以 id 与 display-name 双索引，匹配顺序：tvg-id → 名称归一化。

class EpgProgramme {
  const EpgProgramme({
    required this.channelId,
    required this.start,
    required this.stop,
    required this.title,
    this.description = '',
  });

  final String channelId;
  final DateTime start;
  final DateTime stop;
  final String title;
  final String description;

  bool isOnAt(DateTime time) => !time.isBefore(start) && time.isBefore(stop);
}

class EpgGuide {
  EpgGuide._(this._byChannel, this._nameToId);

  final Map<String, List<EpgProgramme>> _byChannel;
  final Map<String, String> _nameToId;

  bool get isEmpty => _byChannel.isEmpty;

  static final empty = EpgGuide._(const {}, const {});

  /// 合并多份 EPG（多订阅各自拉取），后到覆盖同频道。
  EpgGuide merged(EpgGuide other) {
    if (other.isEmpty) return this;
    if (isEmpty) return other;
    return EpgGuide._(
      {..._byChannel, ...other._byChannel},
      {..._nameToId, ...other._nameToId},
    );
  }

  List<EpgProgramme> programmesFor(LiveChannel channel) {
    final id = _resolveId(channel);
    if (id == null) return const [];
    return _byChannel[id] ?? const [];
  }

  String? _resolveId(LiveChannel channel) {
    if (channel.tvgId.isNotEmpty && _byChannel.containsKey(channel.tvgId)) {
      return channel.tvgId;
    }
    final byName = _nameToId[liveChannelKey(channel.name)];
    if (byName != null) return byName;
    if (channel.tvgId.isNotEmpty) {
      return _nameToId[liveChannelKey(channel.tvgId)];
    }
    return null;
  }

  /// 当前节目 + 下一节目（无则为 null）。
  ({EpgProgramme? current, EpgProgramme? next}) nowNext(
    LiveChannel channel, {
    DateTime? at,
  }) {
    final time = at ?? DateTime.now();
    EpgProgramme? current;
    EpgProgramme? next;
    for (final programme in programmesFor(channel)) {
      if (programme.isOnAt(time)) {
        current = programme;
      } else if (programme.start.isAfter(time)) {
        next = programme;
        break;
      }
    }
    return (current: current, next: next);
  }

  /// 某一天的节目单（默认今天），按开始时间排序。
  List<EpgProgramme> dayProgrammes(LiveChannel channel, {DateTime? day}) {
    final date = day ?? DateTime.now();
    return [
      for (final programme in programmesFor(channel))
        if (programme.start.year == date.year &&
            programme.start.month == date.month &&
            programme.start.day == date.day)
          programme,
    ];
  }
}

final _channelPattern = RegExp(
  r'<channel\s+[^>]*id="([^"]*)"[^>]*>(.*?)</channel>',
  dotAll: true,
);
final _displayNamePattern = RegExp(
  r'<display-name[^>]*>(.*?)</display-name>',
  dotAll: true,
);
final _programmePattern = RegExp(
  r'<programme\s+([^>]*)>(.*?)</programme>',
  dotAll: true,
);
final _attrPattern = RegExp(r'([\w-]+)="([^"]*)"');
final _titlePattern = RegExp(r'<title[^>]*>(.*?)</title>', dotAll: true);
final _descPattern = RegExp(r'<desc[^>]*>(.*?)</desc>', dotAll: true);

EpgGuide parseXmltv(String text) {
  final nameToId = <String, String>{};
  for (final match in _channelPattern.allMatches(text)) {
    final id = _unescape(match.group(1)!.trim());
    if (id.isEmpty) continue;
    nameToId[liveChannelKey(id)] = id;
    for (final name in _displayNamePattern.allMatches(match.group(2)!)) {
      final display = _unescape(name.group(1)!.trim());
      if (display.isNotEmpty) nameToId[liveChannelKey(display)] = id;
    }
  }
  final byChannel = <String, List<EpgProgramme>>{};
  for (final match in _programmePattern.allMatches(text)) {
    final attrs = {
      for (final attr in _attrPattern.allMatches(match.group(1)!))
        attr.group(1)!.toLowerCase(): attr.group(2)!.trim(),
    };
    final channelId = _unescape(attrs['channel'] ?? '');
    final start = parseXmltvTime(attrs['start'] ?? '');
    final stop = parseXmltvTime(attrs['stop'] ?? '');
    if (channelId.isEmpty || start == null || stop == null) continue;
    final body = match.group(2)!;
    final title = _unescape(
      _titlePattern.firstMatch(body)?.group(1)?.trim() ?? '',
    );
    if (title.isEmpty) continue;
    byChannel
        .putIfAbsent(channelId, () => [])
        .add(
          EpgProgramme(
            channelId: channelId,
            start: start,
            stop: stop,
            title: title,
            description: _unescape(
              _descPattern.firstMatch(body)?.group(1)?.trim() ?? '',
            ),
          ),
        );
  }
  for (final programmes in byChannel.values) {
    programmes.sort((a, b) => a.start.compareTo(b.start));
  }
  if (byChannel.isEmpty) return EpgGuide.empty;
  return EpgGuide._(byChannel, nameToId);
}

/// XMLTV 时间：`yyyyMMddHHmmss +0800`（时区可缺省，按本地时间）。
DateTime? parseXmltvTime(String raw) {
  final match = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?$',
  ).firstMatch(raw.trim());
  if (match == null) return null;
  int part(int index) => int.parse(match.group(index)!);
  final zone = match.group(7);
  if (zone == null) {
    return DateTime(
      part(1),
      part(2),
      part(3),
      part(4),
      part(5),
      match.group(6) == null ? 0 : part(6),
    );
  }
  final sign = zone.startsWith('-') ? -1 : 1;
  final offset = Duration(
    hours: int.parse(zone.substring(1, 3)),
    minutes: int.parse(zone.substring(3, 5)),
  );
  return DateTime.utc(
    part(1),
    part(2),
    part(3),
    part(4),
    part(5),
    match.group(6) == null ? 0 : part(6),
  ).subtract(offset * sign).toLocal();
}

String _unescape(String text) => text
    .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (match) {
      final code = int.tryParse(match.group(1)!, radix: 16);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    })
    .replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
      final code = int.tryParse(match.group(1)!);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    })
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');
