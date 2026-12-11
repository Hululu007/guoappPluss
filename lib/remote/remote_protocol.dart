import '../models.dart';

/// 手机遥控电视的局域网协议（借鉴唐三果 PhoneConsole 的思路，全新实现）。
///
/// 发现：电视端每 2 秒 UDP 广播到 [remoteBeaconPort]，
/// 载荷 {app:'candy-remote', v:1, name, port}。
/// 配对：电视屏幕显示 6 位配对码，手机 POST /pair 换取令牌；
/// 之后 GET /state、POST /cmd 都带 x-remote-token 头。
/// 仅限局域网私网地址，配对失败多次会短暂锁定。
const remoteBeaconPort = 48766;
const remoteAppTag = 'candy-remote';

/// 遥控指令。open 携带 drama（手机选剧推到电视播）。
enum RemoteCommand {
  play,
  pause,
  toggle,
  next,
  previous,
  seekBy,
  seekTo,
  episode,
  volume,
  mute,
  speed,
  open;

  static RemoteCommand? byName(String? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// 电视端当前播放状态快照，手机面板轮询展示。
class RemoteState {
  const RemoteState({
    required this.idle,
    this.title = '',
    this.dramaId = '',
    this.cover = '',
    this.episodeLabel = '',
    this.episodeIndex = 0,
    this.episodeCount = 0,
    this.positionSeconds = 0,
    this.durationSeconds = 0,
    this.playing = false,
    this.volume = 100,
    this.speed = 1,
    this.listenOnly = false,
  });

  /// 没有正在播放的内容（只能推剧或等电视端开播）。
  final bool idle;
  final String title;
  final String dramaId;
  final String cover;
  final String episodeLabel;
  final int episodeIndex;
  final int episodeCount;
  final double positionSeconds;
  final double durationSeconds;
  final bool playing;
  final double volume;
  final double speed;
  final bool listenOnly;

  Map<String, dynamic> toJson() => {
    'idle': idle,
    'title': title,
    'dramaId': dramaId,
    'cover': cover,
    'episodeLabel': episodeLabel,
    'episodeIndex': episodeIndex,
    'episodeCount': episodeCount,
    'positionSeconds': positionSeconds,
    'durationSeconds': durationSeconds,
    'playing': playing,
    'volume': volume,
    'speed': speed,
    'listenOnly': listenOnly,
  };

  factory RemoteState.fromJson(Map<String, dynamic> json) => RemoteState(
    idle: json['idle'] == true,
    title: json['title'] as String? ?? '',
    dramaId: json['dramaId'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    episodeLabel: json['episodeLabel'] as String? ?? '',
    episodeIndex: (json['episodeIndex'] as num?)?.toInt() ?? 0,
    episodeCount: (json['episodeCount'] as num?)?.toInt() ?? 0,
    positionSeconds: (json['positionSeconds'] as num?)?.toDouble() ?? 0,
    durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0,
    playing: json['playing'] == true,
    volume: (json['volume'] as num?)?.toDouble() ?? 100,
    speed: (json['speed'] as num?)?.toDouble() ?? 1,
    listenOnly: json['listenOnly'] == true,
  );
}

/// 一次指令请求体：{cmd, value?, drama?}。
class RemoteRequest {
  const RemoteRequest({required this.command, this.value, this.drama});

  final RemoteCommand command;

  /// seekBy 秒数 / seekTo 秒数 / episode 集下标 / volume 增量 / speed 倍速。
  final double? value;
  final Drama? drama;

  Map<String, dynamic> toJson() => {
    'cmd': command.name,
    if (value != null) 'value': value,
    if (drama != null) 'drama': drama!.toJson(),
  };

  static RemoteRequest? fromJson(Map<String, dynamic> json) {
    final command = RemoteCommand.byName(
      json['cmd'] is String ? json['cmd'] as String : null,
    );
    if (command == null) return null;
    Drama? drama;
    final rawDrama = json['drama'];
    if (rawDrama is Map) {
      try {
        drama = Drama.fromJson(Map<String, dynamic>.from(rawDrama));
      } catch (_) {
        return null;
      }
      if (drama.id.isEmpty) drama = null;
    }
    if (command == RemoteCommand.open && drama == null) return null;
    final rawValue = json['value'];
    final value = rawValue is num ? rawValue.toDouble() : null;
    // 1e999 等会解成 Infinity，后续 round/clamp 直接抛错。
    if (value != null && !value.isFinite) return null;
    return RemoteRequest(command: command, value: value, drama: drama);
  }
}

/// 发现到的一台可遥控设备。
class RemoteDevice {
  const RemoteDevice({
    required this.name,
    required this.host,
    required this.port,
  });

  final String name;
  final String host;
  final int port;

  String get address => '$host:$port';

  @override
  bool operator ==(Object other) =>
      other is RemoteDevice && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}
