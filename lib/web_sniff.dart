import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 网页嗅探解析（FongMi parse=1）：playerContent 返回的是播放网页
/// 而不是直链时，宿主加载网页并找出其中的媒体地址再播放。
///
/// 两段式：先 HTTP 拉页面静态提取（HTML/JS 里的 m3u8/mp4 等直链、
/// iframe 递归），不行再走安卓原生 WebView 真加载嗅探（拦截请求
/// + 页面 video 元素），覆盖 JS 动态拼地址的解析站。
/// 非安卓只有静态提取一段。

const webSniffChannelName = 'com.guoapp/spider';

/// 嗅探目标是否非公网地址（字面量判定）：解析站/iframe 地址由
/// 站源脚本给出，不可信，不能拿它去打路由器/内网服务（SSRF），
/// 也不能把 Cookie 带进内网。域名解析到私网（DNS rebinding）
/// 字面量判定拦不住，属残余风险。
bool isNonPublicSniffHost(String host) {
  final value = host.trim().toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  if (value.isEmpty ||
      value == 'localhost' ||
      value.endsWith('.local') ||
      value.endsWith('.internal')) {
    return true;
  }
  if (value.contains(':')) {
    // IPv6 字面量：回环/未指定/链路本地/唯一本地一律拦。
    return value == '::1' ||
        value == '::' ||
        value.startsWith('fe8') ||
        value.startsWith('fe9') ||
        value.startsWith('fea') ||
        value.startsWith('feb') ||
        value.startsWith('fc') ||
        value.startsWith('fd');
  }
  final parts = value.split('.');
  if (parts.length != 4) return false;
  final octets = [for (final part in parts) int.tryParse(part)];
  if (octets.any((o) => o == null || o < 0 || o > 255)) return true;
  final a = octets[0]!;
  final b = octets[1]!;
  return a == 0 ||
      a == 10 ||
      a == 127 ||
      (a == 100 && b >= 64 && b <= 127) ||
      (a == 169 && b == 254) ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      a >= 224;
}

bool _sniffableUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      !isNonPublicSniffHost(uri.host);
}

/// 是否可直接播放的媒体直链（嗅探命中判定，与 FongMi 口径接近：
/// 常见流媒体扩展名 + 抖音/头条系无扩展名视频路径）。
bool isSniffMediaUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  final path = uri.path.toLowerCase();
  // 分片/图片/脚本不是播放地址，拦掉防误命中。
  if (RegExp(r'\.(ts|jpg|jpeg|png|gif|webp|svg|ico|css|js|json|woff2?|ttf)$')
      .hasMatch(path)) {
    return false;
  }
  if (RegExp(r'\.(m3u8|mp4|mkv|flv|mov|webm|m4v|avi)$').hasMatch(path)) {
    return true;
  }
  // 无扩展名直链：抖音/火山/头条视频 CDN、Google videoplayback 等。
  final whole = url.toLowerCase();
  return whole.contains('video/tos/') ||
      whole.contains('videoplayback') ||
      whole.contains('mime=video') ||
      whole.contains('mime_type=video') ||
      whole.contains('/obj/tos-') && whole.contains('video');
}

/// 从页面 HTML/JS 文本里提取媒体直链候选（已按 m3u8 优先排序）。
/// 处理 \/ 转义、&amp;、相对地址按页面地址补全。
List<String> extractSniffMediaUrls(String html, String pageUrl) {
  final base = Uri.tryParse(pageUrl);
  final text = html
      .replaceAll(r'\/', '/')
      .replaceAll('&amp;', '&')
      .replaceAll(r'\u0026', '&');
  final found = <String>{};
  void add(String candidate) {
    var value = candidate.trim();
    // 截断尾随的引号/括号等包裹字符。
    value = value.replaceAll(RegExp(r'''["'<>\\\s]+$'''), '');
    if (value.isEmpty) return;
    if (value.startsWith('//')) value = '${base?.scheme ?? 'https'}:$value';
    final resolved = base?.resolve(value).toString() ?? value;
    if (isSniffMediaUrl(resolved)) found.add(resolved);
  }

  for (final match in RegExp(r'''https?://[^\s"'<>\\]+''').allMatches(text)) {
    add(match.group(0)!);
  }
  // 相对/协议相对的媒体路径（src/href/data-* 或 JS 字符串里）。
  for (final match in RegExp(
    r'''["']((?:/|\./|\.\./|//)[^"'\s<>]+\.(?:m3u8|mp4|mkv|flv|mov|webm|m4v)(?:\?[^"'\s<>]*)?)["']''',
    caseSensitive: false,
  ).allMatches(text)) {
    add(match.group(1)!);
  }
  final urls = found.toList();
  urls.sort((a, b) {
    int rank(String url) => url.toLowerCase().contains('.m3u8') ? 0 : 1;
    return rank(a).compareTo(rank(b));
  });
  return urls;
}

/// 页面里的 iframe/frame 地址（解析站常用 iframe 嵌播放器）。
List<String> extractSniffFrameUrls(String html, String pageUrl) {
  final base = Uri.tryParse(pageUrl);
  final urls = <String>{};
  for (final match in RegExp(
    r'''<(?:iframe|frame)\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  ).allMatches(html.replaceAll('&amp;', '&'))) {
    final value = match.group(1)!.trim();
    if (value.isEmpty || value.startsWith('javascript:')) continue;
    final resolved = base?.resolve(value).toString() ?? value;
    if (_sniffableUrl(resolved)) urls.add(resolved);
  }
  return urls.toList();
}

/// 嗅探入口：返回媒体直链，找不到返回 null（上层报错提示换线路）。
/// [headers] 为 playerContent 返回的 header（Referer/Cookie/UA 等），
/// 静态拉取与 WebView 加载都带上。
/// [proxyUrl] 为用户显式设置的代理（手动/mihomo）：静态拉取经
/// HttpClient.findProxy 走代理；安卓 WebView 段原生侧暂无代理
/// 注入通道，设了代理时跳过该段，宁可嗅探失败也不直连泄漏。
Future<String?> sniffMediaUrl(
  String pageUrl,
  Map<String, String> headers, {
  MethodChannel? channel,
  bool? android,
  String? proxyUrl,
  Future<String?> Function(String url, Map<String, String> headers)?
  pageFetcher,
}) async {
  if (isSniffMediaUrl(pageUrl) && _sniffableUrl(pageUrl)) return pageUrl;
  if (!_sniffableUrl(pageUrl)) return null;
  final originHost = Uri.parse(pageUrl).host.toLowerCase();
  // 第一段：静态提取（全平台，iframe 递归两层、总页数封顶防失控）。
  final fetch =
      pageFetcher ?? (url, scoped) => _fetchPage(url, scoped, proxyUrl);
  final queue = <(String, int)>[(pageUrl, 0)];
  final seen = <String>{};
  var pages = 0;
  while (queue.isNotEmpty && pages < 6) {
    final (url, depth) = queue.removeAt(0);
    if (!seen.add(url)) continue;
    pages++;
    if (!_sniffableUrl(url)) continue;
    // Cookie/Authorization 只发给原始页面同 host：iframe 指向
    // 第三方时不能把站源会话凭据带过去。
    final sameHost = Uri.parse(url).host.toLowerCase() == originHost;
    final scoped = sameHost
        ? headers
        : {
            for (final entry in headers.entries)
              if (!const {
                'cookie',
                'authorization',
              }.contains(entry.key.toLowerCase()))
                entry.key: entry.value,
          };
    final html = await fetch(url, scoped);
    if (html == null || html.isEmpty) continue;
    final media = extractSniffMediaUrls(
      html,
      url,
    ).where(_sniffableUrl).toList();
    if (media.isNotEmpty) return media.first;
    if (depth < 2) {
      for (final frame in extractSniffFrameUrls(html, url)) {
        queue.add((frame, depth + 1));
      }
    }
  }
  // 第二段：安卓 WebView 真加载嗅探（JS 动态拼地址/点击后出流）。
  // 显式代理时 WebView 无法注入代理，跳过防直连（见上）。
  if ((proxyUrl == null || proxyUrl.isEmpty) &&
      (android ?? Platform.isAndroid)) {
    try {
      final result = await (channel ?? const MethodChannel(webSniffChannelName))
          .invokeMethod<String>('sniff', {'url': pageUrl, 'headers': headers})
          .timeout(const Duration(seconds: 30));
      if (result != null && isSniffMediaUrl(result) && _sniffableUrl(result)) {
        return result;
      }
    } catch (_) {
      // 通道缺失/超时/嗅探失败都按未找到处理，上层统一提示。
    }
  }
  return null;
}

Future<String?> _fetchPage(
  String url,
  Map<String, String> headers,
  String? proxyUrl,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  if (proxyUrl != null && proxyUrl.isNotEmpty) {
    // HttpClient 只支持 HTTP 代理（findProxy 的 PROXY 指令）；
    // socks 等不支持的代理形态宁可不拉取，也不静默直连。
    final proxy = Uri.tryParse(proxyUrl);
    if (proxy == null ||
        (proxy.scheme != 'http' && proxy.scheme != 'https') ||
        proxy.host.isEmpty) {
      client.close(force: true);
      return null;
    }
    final port = proxy.hasPort ? proxy.port : 80;
    client.findProxy = (_) => 'PROXY ${proxy.host}:$port';
    if (proxy.userInfo.isNotEmpty) {
      final split = proxy.userInfo.indexOf(':');
      client.addProxyCredentials(
        proxy.host,
        port,
        '',
        HttpClientBasicCredentials(
          Uri.decodeComponent(
            split < 0 ? proxy.userInfo : proxy.userInfo.substring(0, split),
          ),
          split < 0
              ? ''
              : Uri.decodeComponent(proxy.userInfo.substring(split + 1)),
        ),
      );
    }
  }
  try {
    var current = url;
    var currentHeaders = headers;
    // 手动跟随重定向（最多 3 跳）：每跳复查私网地址，跨 host
    // 剥离 Cookie/Authorization，防解析站 302 把凭据转交第三方
    // 或把请求打进内网。
    for (var hop = 0; hop <= 3; hop++) {
      if (!_sniffableUrl(current)) return null;
      final request = await client
          .getUrl(Uri.parse(current))
          .timeout(const Duration(seconds: 12));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        currentHeaders['User-Agent'] ??
            currentHeaders['user-agent'] ??
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
      );
      request.headers.set(
        HttpHeaders.refererHeader,
        currentHeaders['Referer'] ?? current,
      );
      for (final entry in currentHeaders.entries) {
        final key = entry.key.toLowerCase();
        if (key == 'user-agent' || key == 'referer' || key == 'host') {
          continue;
        }
        try {
          request.headers.set(entry.key, entry.value);
        } catch (_) {}
      }
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>().catchError((_) {});
        if (location == null || hop == 3) return null;
        final next = Uri.parse(current).resolve(location).toString();
        if (Uri.parse(next).host.toLowerCase() !=
            Uri.parse(current).host.toLowerCase()) {
          currentHeaders = {
            for (final entry in currentHeaders.entries)
              if (!const {
                'cookie',
                'authorization',
              }.contains(entry.key.toLowerCase()))
                entry.key: entry.value,
          };
        }
        current = next;
        continue;
      }
      if (response.statusCode < 200 || response.statusCode >= 400) {
        await response.drain<void>().catchError((_) {});
        return null;
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 12))) {
        bytes.addAll(chunk);
        if (bytes.length > 2 << 20) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}
