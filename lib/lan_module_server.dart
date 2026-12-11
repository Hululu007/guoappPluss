import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'app_language.dart';

import 'package:path/path.dart' as path;

sealed class LanModulePayload {
  const LanModulePayload();
}

final class LanModuleUrl extends LanModulePayload {
  const LanModuleUrl(this.url);
  final String url;
}

final class LanModuleFile extends LanModulePayload {
  const LanModuleFile(this.path);
  final String path;
}

const _maxUploadBytes = 8 * 1024 * 1024;
const _maxUrlLength = 2048;

bool isPrivateIpv4(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return false;
  final octets = [for (final part in parts) int.tryParse(part)];
  if (octets.any((value) => value == null || value < 0 || value > 255)) {
    return false;
  }
  final a = octets[0]!;
  final b = octets[1]!;
  if (a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

/// IPv6 私网/回环：::1、fd00::/8（ULA）、fe80::/10（链路本地），
/// 以及双栈监听下 IPv4 映射形态 ::ffff:a.b.c.d（按内嵌 IPv4 判）。
bool isPrivateIpv6(String address) {
  var host = address.trim().toLowerCase();
  final zone = host.indexOf('%');
  if (zone >= 0) host = host.substring(0, zone);
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (!host.contains(':')) return false;
  // IPv4 映射/兼容尾巴：::ffff:192.168.1.2
  final lastColon = host.lastIndexOf(':');
  final tail = host.substring(lastColon + 1);
  if (tail.contains('.')) {
    if (!isPrivateIpv4(tail) && tail != '127.0.0.1') return false;
    final head = host.substring(0, lastColon);
    return head == '::ffff' || head == '::' || head.isEmpty;
  }
  final groups = _expandIpv6(host);
  if (groups == null) return false;
  final first = groups[0];
  if (groups.every((g) => g == 0)) return false; // :: 未指定
  if (first == 0 && groups.sublist(1, 7).every((g) => g == 0)) {
    return groups[7] == 1; // ::1 回环
  }
  if (first & 0xff00 == 0xfd00) return true; // fd00::/8 ULA
  if (first & 0xffc0 == 0xfe80) return true; // fe80::/10 链路本地
  return false;
}

List<int>? _expandIpv6(String host) {
  final halves = host.split('::');
  if (halves.length > 2) return null;
  List<int>? parseSide(String side) {
    if (side.isEmpty) return const [];
    final values = <int>[];
    for (final part in side.split(':')) {
      if (part.isEmpty || part.length > 4) return null;
      final value = int.tryParse(part, radix: 16);
      if (value == null) return null;
      values.add(value);
    }
    return values;
  }

  if (halves.length == 1) {
    final groups = parseSide(host);
    return groups != null && groups.length == 8 ? groups : null;
  }
  final head = parseSide(halves[0]);
  final tail = parseSide(halves[1]);
  if (head == null || tail == null) return null;
  final missing = 8 - head.length - tail.length;
  if (missing < 1) return null;
  return [...head, ...List.filled(missing, 0), ...tail];
}

/// 地址是否局域网/回环来源（IPv4 私网 + IPv6 私网/回环）。
bool isLanAddress(String address) =>
    isPrivateIpv4(address) || address == '127.0.0.1' || isPrivateIpv6(address);

/// 局域网服务统一入口校验：只接受私网/回环来源。服务双栈监听，
/// 设备有公网地址或端口被转发时不能只靠验证码兜底。
bool isLanRemote(HttpRequest request) {
  final remote = request.connectionInfo?.remoteAddress.address ?? '';
  return isLanAddress(remote);
}

/// 局域网 HTTP 服务监听：优先双栈（IPv6-only 网络的对端也能连，
/// IPv4 对端以 ::ffff: 映射形态进来），平台不支持时回落 IPv4。
Future<HttpServer> bindLanHttpServer({InternetAddress? bindAddress}) async {
  if (bindAddress != null) return HttpServer.bind(bindAddress, 0);
  try {
    return await HttpServer.bind(InternetAddress.anyIPv6, 0, v6Only: false);
  } catch (_) {
    return HttpServer.bind(InternetAddress.anyIPv4, 0);
  }
}

/// 令牌定长常量时间比较（长度不同直接不等）。
bool lanTokenMatches(String submitted, String expected) {
  if (submitted.length != expected.length) return false;
  var difference = 0;
  for (var i = 0; i < submitted.length; i++) {
    difference |= submitted.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return difference == 0;
}

/// 上传类接口校验 Origin：浏览器跨站 POST 必带 Origin（且
/// SameSite=Strict 的会话 Cookie 也不会随跨站请求发出），
/// 来源与 Host 不一致直接拒。无 Origin 的非浏览器请求放行，
/// 仍须过下面的会话 Cookie。
bool lanOriginOk(HttpRequest request) {
  final fetchSite = request.headers.value('sec-fetch-site');
  if (fetchSite != null && fetchSite != 'same-origin' && fetchSite != 'none') {
    return false;
  }
  final origin = request.headers.value('origin');
  if (origin == null || origin.isEmpty) return true;
  final uri = Uri.tryParse(origin);
  final host = request.headers.value(HttpHeaders.hostHeader);
  return uri != null &&
      uri.scheme == 'http' &&
      host != null &&
      uri.authority.toLowerCase() == host.toLowerCase();
}

enum LanUnlockResult { ok, badCode, locked }

/// 局域网页面访问门：地址（二维码/链接）不带任何令牌，
/// 设备屏幕另行显示 6 位验证码，用户在页面填码换取
/// HttpOnly 会话 Cookie 后才能看表单/提交。验证码在服务
/// 存续期内可重复使用（Cookie 丢失刷新重填即可，不成死路），
/// 失败按来源分桶计数、5 次锁 60 秒，防局域网内批量猜码。
class LanAccessGate {
  LanAccessGate(this.cookieName)
    : code = List.generate(6, (_) => Random.secure().nextInt(10)).join(),
      _session = List.generate(
        24,
        (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();

  final String cookieName;

  /// 设备屏幕显示、用户在网页填写的 6 位验证码。
  final String code;
  final String _session;
  final _failures = <String, int>{};
  final _lockedUntil = <String, DateTime>{};

  bool authorized(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.cookieHeader) ?? '';
    for (final part in header.split(';')) {
      final pair = part.trim();
      if (pair.startsWith('$cookieName=')) {
        return lanTokenMatches(pair.substring(cookieName.length + 1), _session);
      }
    }
    return false;
  }

  LanUnlockResult tryUnlock(HttpRequest request, String submitted) {
    final remote = request.connectionInfo?.remoteAddress.address ?? '';
    final lockedUntil = _lockedUntil[remote];
    if (lockedUntil != null) {
      if (DateTime.now().isBefore(lockedUntil)) {
        return LanUnlockResult.locked;
      }
      _lockedUntil.remove(remote);
    }
    if (lanTokenMatches(submitted.trim(), code)) {
      _failures.remove(remote);
      return LanUnlockResult.ok;
    }
    if (!_failures.containsKey(remote) && _failures.length >= 128) {
      _failures.removeWhere((host, _) => !_lockedUntil.containsKey(host));
    }
    final failures = (_failures[remote] ?? 0) + 1;
    if (failures >= 5) {
      _failures.remove(remote);
      _lockedUntil[remote] = DateTime.now().add(const Duration(seconds: 60));
    } else {
      _failures[remote] = failures;
    }
    return LanUnlockResult.badCode;
  }

  void applyCookie(HttpHeaders headers) {
    headers.add(
      HttpHeaders.setCookieHeader,
      '$cookieName=$_session; HttpOnly; SameSite=Strict; Path=/; Max-Age=1800',
    );
  }
}

/// 未验证时只给填码页：不预填任何配置、不暴露表单内容。
String lanUnlockPageHtml(String title) =>
    '''<!doctype html>
<html lang="${englishActive ? 'en' : 'zh-CN'}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$title</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:24px 16px;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#f5f5f7;color:#1d1d1f}
main{max-width:460px;margin:0 auto;display:grid;gap:16px}
h1{margin:0;font-size:22px}
.card{background:#fff;border-radius:16px;padding:18px;box-shadow:0 1px 4px rgba(0,0,0,.06);display:grid;gap:12px}
input{width:100%;padding:12px;border:1px solid #d2d2d7;border-radius:10px;font-size:20px;letter-spacing:6px;text-align:center;background:#fff}
button{width:100%;padding:12px;border:0;border-radius:10px;background:#0071e3;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
button:disabled{opacity:.5;cursor:default}
#msg{min-height:24px;font-size:14px;color:#d70015}
.hint{margin:0;font-size:13px;color:#6e6e73}
</style>
</head>
<body>
<main>
<h1>$title</h1>
<p class="hint">${tr('请输入设备上显示的 6 位验证码')}</p>
<section class="card">
<input id="code" type="text" inputmode="numeric" autocomplete="one-time-code" maxlength="6" placeholder="------">
<button id="unlock" type="button">${tr('验证')}</button>
</section>
<div id="msg" role="status"></div>
</main>
<script>
const btn = document.getElementById('unlock');
const msg = document.getElementById('msg');
async function unlock() {
  const value = document.getElementById('code').value.trim();
  if (!value) { msg.textContent = ${jsonEncode(tr('请输入设备上显示的 6 位验证码'))}; return; }
  btn.disabled = true;
  try {
    const res = await fetch('/unlock', { method: 'POST', headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: value });
    if (res.ok) { location.reload(); return; }
    msg.textContent = await res.text();
  } catch (e) {
    msg.textContent = ${jsonEncode(tr('发送失败，请确认与目标设备在同一局域网'))};
  }
  btn.disabled = false;
}
btn.onclick = unlock;
document.getElementById('code').addEventListener('keydown', (e) => { if (e.key === 'Enter') unlock(); });
</script>
</body>
</html>
''';

Future<List<String>> localLanAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );
  final preferred = <String>[];
  final fallback = <String>[];
  for (final interface in interfaces) {
    for (final address in interface.addresses) {
      final host = address.address;
      if (host.startsWith('169.254.') || host.startsWith('127.')) continue;
      if (isPrivateIpv4(host)) {
        if (!preferred.contains(host)) preferred.add(host);
      } else {
        if (!fallback.contains(host)) fallback.add(host);
      }
    }
  }
  return [...preferred, ...fallback];
}

class LanModuleServer {
  LanModuleServer._(this._server, this.addresses, this._directory)
    : _gate = LanAccessGate('candy_lan_module') {
    _server.listen(_handle, onError: (_, _) {});
  }

  final HttpServer _server;
  final LanAccessGate _gate;

  /// 设备屏幕显示的 6 位验证码，网页填码换会话 Cookie。
  String get code => _gate.code;
  final List<String> addresses;
  final Directory _directory;
  final _received = Completer<LanModulePayload>();
  var _closed = false;
  var _uploadClaimed = false;

  int get port => _server.port;

  Future<LanModulePayload> get received => _received.future;

  /// 地址不带令牌：扫码/打开后在页面填 [code] 验证。
  List<String> get urls => [
    for (final host in addresses) 'http://$host:$port/',
  ];

  static Future<LanModuleServer> start({
    required Directory cacheDirectory,
    Future<List<String>> Function()? resolveAddresses,
    InternetAddress? bindAddress,
  }) async {
    final addresses = await (resolveAddresses ?? localLanAddresses)();
    final server = await bindLanHttpServer(bindAddress: bindAddress);
    return LanModuleServer._(server, addresses, cacheDirectory);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (!isLanRemote(request)) {
        await _respond(request, HttpStatus.forbidden, tr('仅限局域网内使用'));
        return;
      }
      final route = request.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .join('/');
      if (request.method == 'GET' && route.isEmpty) {
        await _respond(
          request,
          HttpStatus.ok,
          _gate.authorized(request)
              ? _pageHtml()
              : lanUnlockPageHtml(tr('局域网安装模块')),
          contentType: ContentType.html,
        );
        return;
      }
      if (request.method == 'POST' && route == 'unlock') {
        await _handleUnlock(request);
        return;
      }
      if (request.method == 'POST' && (route == 'url' || route == 'upload')) {
        if (!lanOriginOk(request)) {
          await _respond(
            request,
            HttpStatus.forbidden,
            tr('请求来源无效，请从扫码打开的页面操作'),
          );
          return;
        }
        if (!_gate.authorized(request)) {
          await _respond(
            request,
            HttpStatus.unauthorized,
            tr('请先输入设备上显示的 6 位验证码'),
          );
          return;
        }
        if (route == 'url') {
          await _handleUrl(request);
        } else {
          await _handleUpload(request);
        }
        return;
      }
      if (route.isNotEmpty) {
        await _respond(request, HttpStatus.notFound, tr('页面不存在'));
        return;
      }
      await _respond(request, HttpStatus.methodNotAllowed, tr('不支持的请求'));
    } catch (_) {
      try {
        await _respond(request, HttpStatus.internalServerError, tr('处理失败，请重试'));
      } catch (_) {}
    }
  }

  Future<void> _handleUnlock(HttpRequest request) async {
    if (!lanOriginOk(request)) {
      await _respond(request, HttpStatus.forbidden, tr('请求来源无效，请从扫码打开的页面操作'));
      return;
    }
    final bytes = await _readLimited(
      request,
      64,
    ).timeout(const Duration(seconds: 15));
    final submitted = bytes == null
        ? ''
        : utf8.decode(bytes, allowMalformed: true);
    switch (_gate.tryUnlock(request, submitted)) {
      case LanUnlockResult.ok:
        await _respond(
          request,
          HttpStatus.ok,
          tr('验证通过'),
          headers: _gate.applyCookie,
        );
      case LanUnlockResult.locked:
        await _respond(request, HttpStatus.tooManyRequests, tr('尝试次数过多，请稍后再试'));
      case LanUnlockResult.badCode:
        await _respond(
          request,
          HttpStatus.unauthorized,
          tr('验证码不对，请核对设备上显示的数字'),
        );
    }
  }

  Future<void> _handleUrl(HttpRequest request) async {
    if (_received.isCompleted) {
      await _respond(request, HttpStatus.conflict, tr('已收到安装包，请在目标设备确认'));
      return;
    }
    final bytes = await _readLimited(
      request,
      _maxUrlLength * 4,
    ).timeout(const Duration(seconds: 15));
    if (bytes == null) {
      await _respond(request, HttpStatus.requestEntityTooLarge, tr('地址过长'));
      return;
    }
    final contentType = request.headers.contentType?.mimeType ?? '';
    String raw;
    if (contentType == 'application/x-www-form-urlencoded') {
      raw =
          Uri.splitQueryString(
            utf8.decode(bytes, allowMalformed: true),
          )['url'] ??
          '';
    } else {
      raw = utf8.decode(bytes, allowMalformed: true);
    }
    final trimmed = raw.trim();
    final parsed = Uri.tryParse(trimmed);
    if (trimmed.isEmpty ||
        trimmed.length > _maxUrlLength ||
        parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      await _respond(
        request,
        HttpStatus.badRequest,
        tr('请填写以 http:// 或 https:// 开头的下载地址'),
      );
      return;
    }
    // 并发提交只有一个能赢：读 body 期间可能已被另一请求抢先。
    if (_received.isCompleted) {
      await _respond(request, HttpStatus.conflict, tr('已收到安装包，请在目标设备确认'));
      return;
    }
    _received.complete(LanModuleUrl(trimmed));
    await _respond(request, HttpStatus.ok, tr('已发送下载地址，请在设备屏幕上确认安装'));
  }

  Future<void> _handleUpload(HttpRequest request) async {
    if (_received.isCompleted) {
      await _respond(request, HttpStatus.conflict, tr('已收到安装包，请在目标设备确认'));
      return;
    }
    final declared = request.contentLength;
    if (declared > _maxUploadBytes) {
      await _respond(
        request,
        HttpStatus.requestEntityTooLarge,
        tr('文件超过 8 MB'),
      );
      return;
    }
    final bytes = await _readLimited(
      request,
      _maxUploadBytes,
    ).timeout(const Duration(seconds: 60));
    if (bytes == null) {
      await _respond(
        request,
        HttpStatus.requestEntityTooLarge,
        tr('文件超过 8 MB'),
      );
      return;
    }
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
      await _respond(request, HttpStatus.badRequest, tr('请选择有效的 .zip 模块安装包'));
      return;
    }
    // 写文件前同步占位，防并发上传同名文件互踩、后到者冒充已收。
    if (_received.isCompleted || _uploadClaimed) {
      await _respond(request, HttpStatus.conflict, tr('已收到安装包，请在目标设备确认'));
      return;
    }
    _uploadClaimed = true;
    if (!await _directory.exists()) {
      await _directory.create(recursive: true);
    }
    final file = File(
      path.join(
        _directory.path,
        'module-lan-${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    _received.complete(LanModuleFile(file.path));
    await _respond(request, HttpStatus.ok, tr('已上传安装包，请在设备屏幕上确认安装'));
  }

  Future<List<int>?> _readLimited(HttpRequest request, int limit) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    String body, {
    ContentType? contentType,
    void Function(HttpHeaders headers)? headers,
  }) async {
    headers?.call(request.response.headers);
    request.response
      ..statusCode = status
      ..headers.contentType = contentType ?? ContentType.text
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(body);
    await request.response.close();
  }
}

String _pageHtml() =>
    '''<!doctype html>
<html lang="${englishActive ? 'en' : 'zh-CN'}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${tr('局域网安装模块')}</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:24px 16px;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#f5f5f7;color:#1d1d1f}
main{max-width:460px;margin:0 auto;display:grid;gap:16px}
h1{margin:0;font-size:22px}
.card{background:#fff;border-radius:16px;padding:18px;box-shadow:0 1px 4px rgba(0,0,0,.06);display:grid;gap:12px}
h2{margin:0;font-size:16px}
input[type=url],input[type=file]{width:100%;padding:12px;border:1px solid #d2d2d7;border-radius:10px;font-size:15px;background:#fff}
button{width:100%;padding:12px;border:0;border-radius:10px;background:#0071e3;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
button:disabled{opacity:.5;cursor:default}
#msg{min-height:24px;font-size:14px;color:#0071e3}
#msg.err{color:#d70015}
.hint{margin:0;font-size:13px;color:#6e6e73}
</style>
</head>
<body>
<main>
<h1>${tr('局域网安装模块')}</h1>
<p class="hint">${tr('提交模块下载地址或本地 .zip 安装包，提交后请在目标设备确认安装。')}</p>
<section class="card">
<h2>${tr('发送下载地址')}</h2>
<input id="url" type="url" placeholder="https://…/module.zip" autocomplete="off">
<button id="sendUrl" type="button">${tr('发送地址')}</button>
</section>
<section class="card">
<h2>${tr('上传本地安装包')}</h2>
<input id="file" type="file" accept=".zip,application/zip">
<button id="sendFile" type="button">${tr('上传 .zip 文件')}</button>
</section>
<div id="msg" role="status"></div>
</main>
<script>
const base = '/';
const msg = document.getElementById('msg');
const urlBtn = document.getElementById('sendUrl');
const fileBtn = document.getElementById('sendFile');
function setMsg(text, err) {
  msg.textContent = text;
  msg.className = err ? 'err' : '';
}
function lock(on) {
  urlBtn.disabled = on;
  fileBtn.disabled = on;
}
urlBtn.onclick = async () => {
  const value = document.getElementById('url').value.trim();
  if (!value) return setMsg(${jsonEncode(tr('请先输入下载地址'))}, true);
  lock(true);
  setMsg(${jsonEncode(tr('正在发送…'))}, false);
  try {
    const res = await fetch(base + 'url', { method: 'POST', headers: { 'Content-Type': 'text/plain; charset=utf-8' }, body: value });
    const text = await res.text();
    setMsg(text, !res.ok);
    if (!res.ok) lock(false);
  } catch (e) {
    setMsg(${jsonEncode(tr('发送失败，请确认与目标设备在同一局域网'))}, true);
    lock(false);
  }
};
fileBtn.onclick = async () => {
  const file = document.getElementById('file').files[0];
  if (!file) return setMsg(${jsonEncode(tr('请先选择 .zip 文件'))}, true);
  if (file.size > 8 * 1024 * 1024) return setMsg(${jsonEncode(tr('文件超过 8 MB'))}, true);
  lock(true);
  setMsg(${jsonEncode(tr('正在上传…'))}, false);
  try {
    const res = await fetch(base + 'upload', { method: 'POST', headers: { 'Content-Type': 'application/octet-stream' }, body: file });
    const text = await res.text();
    setMsg(text, !res.ok);
    if (!res.ok) lock(false);
  } catch (e) {
    setMsg(${jsonEncode(tr('上传失败，请确认与目标设备在同一局域网'))}, true);
    lock(false);
  }
};
</script>
</body>
</html>
''';
