import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../lan_util.dart' show lanTokenMatches;
import '../models.dart';

/// 手机遥控电视的局域网协议（借鉴唐三果 PhoneConsole 的思路，全新实现）。
///
/// 发现：电视端每 2 秒 UDP 广播到 [remoteBeaconPort]，
/// 载荷 {app:'candy-remote', v:1, name, port}。
/// 配对：电视屏幕显示 6 位配对码，手机 POST /pair 换取令牌；
/// 之后 GET /state、POST /cmd 都带 x-remote-token 头。
/// 仅限局域网私网地址，配对失败多次会短暂锁定。
///
/// 自动连接（配对记忆）不能一上来就把持久令牌发给广播里自称
/// 是电视的地址：伪造广播可把手机引到攻击者主机骗走令牌。
/// 手机先 POST /verify 发随机 nonce，电视回 HMAC 证明（密钥
/// 即令牌本身，手机不发送令牌）；证明绑定 nonce+设备 id+
/// 目标 host:port，服务端用连接的 localAddress/localPort
/// 计算，攻击者把挑战转发给真电视也会因 host 不符被识破。
/// 验证通过后才带令牌请求。
const remoteBeaconPort = 48766;
const remoteAppTag = 'candy-remote';

/// 电视身份证明：HMAC-SHA256(key=配对令牌)。
String remoteVerifyProof({
  required String token,
  required String nonce,
  required String deviceId,
  required String host,
  required int port,
}) => Hmac(sha256, utf8.encode(token))
    .convert(
      utf8.encode('candy-remote-verify:v1:$nonce:$deviceId:$host:$port'),
    )
    .toString();

/// 令牌代次指纹：电视解除配对轮换令牌后指纹随之变化，手机
/// 据此区分「真电视令牌已轮换」与「对端根本不是那台电视」。
/// 截断到 16 位十六进制，只作代次标识不作凭证。
String remoteTokenEpoch({required String token, required String deviceId}) =>
    Hmac(sha256, utf8.encode(token))
        .convert(utf8.encode('candy-remote-epoch:v1:$deviceId'))
        .toString()
        .substring(0, 16);

/// 常量时间比较证明/指纹（长度不同直接不等）。
bool remoteProofMatches(String submitted, String expected) =>
    lanTokenMatches(submitted, expected);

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
    this.id = '',
  });

  final String name;
  // 电视持久设备 id：IP/端口变了也能认出是同一台，配对免重扫。
  final String id;
  final String host;
  final int port;

  String get address => '$host:$port';

  @override
  bool operator ==(Object other) =>
      other is RemoteDevice && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}

/// 扫码推送的影视接口地址校验：只收 http/https 且有主机名，
/// 长度封顶防把整段 JSON/垃圾塞进来（粘贴 JSON 走配置页）。
bool isValidConfigPushUrl(String raw) {
  final input = raw.trim();
  if (input.isEmpty || input.length > 4096) return false;
  final uri = Uri.tryParse(input);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// 手机扫码打开的推送页（电视局域网服务直接返回，无外部资源）：
/// 填 json 接口地址点推送，令牌从二维码链接的 t 参数读取，
/// 不写死在页面里；推送结果在页内显示，成功不用再看电视。
const configPushPageHtml = r'''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>推送影视配置到糖果</title>
<style>body{font-family:system-ui,sans-serif;margin:0;padding:24px;background:#14100d;color:#f5efe8}
h1{font-size:20px}input{width:100%;box-sizing:border-box;padding:14px;font-size:16px;border-radius:12px;border:1px solid #55483c;background:#221b15;color:#fff}
button{width:100%;margin-top:14px;padding:14px;font-size:17px;border:0;border-radius:12px;background:#ff7a1a;color:#fff}
button:disabled{opacity:.5}#msg{margin-top:16px;line-height:1.6;white-space:pre-wrap}.hint{color:#b8a894;font-size:13px;line-height:1.6}</style>
</head><body>
<h1>推送影视配置到糖果</h1>
<p class="hint">粘贴影视 json 接口地址，点推送后本机自动载入。仅载入信任的接口，换接口后旧接口站点消失。</p>
<input id="url" type="url" inputmode="url" placeholder="https://…/config.json" autocomplete="off">
<button id="go">推送到电视</button>
<div id="msg"></div>
<script>
const t=new URLSearchParams(location.search).get('t')||'';
const url=document.getElementById('url'),go=document.getElementById('go'),msg=document.getElementById('msg');
go.onclick=async()=>{const v=url.value.trim();if(!v){msg.textContent='先填接口地址';return;}
go.disabled=true;msg.textContent='正在推送，电视载入中…';
try{const r=await fetch('/config?t='+encodeURIComponent(t),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({url:v})});
const d=await r.json().catch(()=>({}));msg.textContent=d.message||(r.ok?'推送成功':'推送失败，请重试');}
catch(e){msg.textContent='连不上：确认手机和接收设备同一 Wi-Fi，再扫一次屏幕上的二维码。';}
go.disabled=false;};
</script></body></html>''';

/// 手机同步备份到电视前保留电视自己的显示形态：手机备份带
/// displayMode=phone，直接导入会把电视切成手机版。只改这一项，
/// 其余设置/记录原样；解析失败原样返回让导入校验报错。
String preserveDisplayModeInBackup(String backup, String displayMode) {
  try {
    final decoded = jsonDecode(backup);
    if (decoded is! Map) return backup;
    final data = Map<String, dynamic>.from(decoded);
    data['displayMode'] = displayMode;
    return jsonEncode(data);
  } catch (_) {
    return backup;
  }
}
