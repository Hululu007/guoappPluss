import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'local_store.dart';
import 'source_modules.dart';

/// 在线仓库 / 影视接口链接诊断（做实版）。
///
/// 只诊断能自动修复的：仓库与影视接口逐线路检测（原地址、
/// GitHub 镜像、备用地址），原地址坏、镜像/备用可用时自动
/// 切换并落盘，不再等用户点「一键切换」；全部线路都坏才
/// 标红报原因。模块 manifest 这类换不了、只能给建议的
/// 诊断已删除，不再列一堆无用坏链。启动时轻量检查
/// （6 小时内不重复、不阻塞启动），坏链数经 [brokenCount]
/// 供模块中心入口红点提示。
enum LinkKind { repo, module, config }

class LinkTarget {
  const LinkTarget({
    required this.kind,
    required this.name,
    required this.url,
    this.alternates = const [],
  });

  final LinkKind kind;
  final String name;
  final String url;

  /// 备用地址（备用仓库/历史接口等），主地址与镜像都失败时再试。
  final List<String> alternates;

  String get kindLabel => switch (kind) {
    LinkKind.repo => tr('在线仓库'),
    LinkKind.module => tr('模块'),
    LinkKind.config => tr('影视接口'),
  };
}

class LinkCheckResult {
  const LinkCheckResult({
    required this.target,
    required this.ok,
    required this.statusCode,
    required this.elapsedMs,
    required this.contentKind,
    required this.reason,
    required this.suggestion,
    required this.workingUrl,
  });

  final LinkTarget target;
  final bool ok;

  /// 0 = 没拿到 HTTP 响应（超时/DNS/连接失败）。
  final int statusCode;
  final int elapsedMs;

  /// json / html / text / zip / binary / empty / unknown
  final String contentKind;
  final String reason;
  final String suggestion;

  /// 实际可用的地址（可能是镜像/备用）；全失败为空。
  final String workingUrl;

  bool get switched => ok && workingUrl.isNotEmpty && workingUrl != target.url;

  Map<String, Object?> toJson() => {
    'kind': target.kind.name,
    'name': target.name,
    'url': target.url,
    'ok': ok,
    'status': statusCode,
    'ms': elapsedMs,
    'content': contentKind,
    'reason': reason,
    'suggestion': suggestion,
    'workingUrl': workingUrl,
  };
}

/// 内容形态识别（纯函数，可测）：看前几百字节即可。
String classifyLinkContent(List<int> bytes, String contentType) {
  if (bytes.isEmpty) return 'empty';
  if (bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
    return 'zip';
  }
  final head = utf8.decode(bytes.take(512).toList(), allowMalformed: true);
  final trimmed = head.trimLeft().toLowerCase();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) return 'json';
  if (trimmed.startsWith('<!doctype html') || trimmed.startsWith('<html')) {
    return 'html';
  }
  if (contentType.contains('json')) return 'json';
  if (contentType.contains('html')) return 'html';
  final printable = head.runes
      .where((r) => r == 9 || r == 10 || r == 13 || (r >= 32 && r != 127))
      .length;
  return head.isNotEmpty && printable / head.length > 0.9 ? 'text' : 'binary';
}

/// 一个地址的全部尝试线路：原地址、GitHub 镜像（gh-proxy 等）、
/// jsDelivr 派生、备用地址（同样展开镜像）。去重保序。
List<String> linkRoutes(String url, [List<String> alternates = const []]) {
  final routes = <String>[];
  void add(String value) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty && !routes.contains(trimmed)) routes.add(trimmed);
  }

  void addWithMirrors(String value) {
    add(value);
    // GitHub 地址派生加速镜像（国内/电视盒子直连常超时）。
    final host = Uri.tryParse(value)?.host.toLowerCase() ?? '';
    if (host == 'github.com' ||
        host.endsWith('.github.com') ||
        host.endsWith('githubusercontent.com')) {
      for (final prefix in const [
        'https://ghproxy.imciel.com/',
        'https://gh-proxy.org/',
        'https://gh.nny.de5.net/',
        'https://gh.llkk.cc/',
        'https://edgeone.gh-proxy.org/',
        'https://ghfast.top/',
        'https://gh-proxy.com/',
      ]) {
        add('$prefix$value');
      }
    }
    final uri = Uri.tryParse(value);
    if (uri != null && uri.host == 'raw.githubusercontent.com') {
      final parts = uri.pathSegments;
      if (parts.length >= 4) {
        final repo = '${parts[0]}/${parts[1]}';
        final branch = parts[2];
        final file = parts.sublist(3).join('/');
        for (final host in const [
          'cdn.jsdelivr.net',
          'fastly.jsdelivr.net',
          'testingcf.jsdelivr.net',
        ]) {
          add('https://$host/gh/$repo@$branch/$file');
        }
      }
    }
  }

  addWithMirrors(url);
  for (final alternate in alternates) {
    addWithMirrors(alternate);
  }
  return routes;
}

String _reasonFor(int status, String contentKind, Object? error) {
  if (error is TimeoutException) return tr('连接超时');
  if (error is SocketException) return tr('无法连接（DNS 或网络不通）');
  if (error is HandshakeException) return tr('TLS 握手失败（证书或被拦截）');
  if (error != null) return tr('请求失败：{0}', [error]);
  return switch (status) {
    200 || 206 =>
      contentKind == 'html'
          ? tr('返回的是网页而非数据（可能被拦截或地址已变更）')
          : contentKind == 'empty'
          ? tr('返回内容为空')
          : '',
    401 || 403 => tr('需要登录或无权限（HTTP {0}）', [status]),
    404 => tr('地址不存在（HTTP 404，仓库或文件可能已删除/改名）'),
    >= 500 => tr('服务器错误（HTTP {0}）', [status]),
    _ => tr('HTTP {0}', [status]),
  };
}

String _suggestionFor(LinkTarget target, bool ok, bool switched) {
  if (ok && switched) return tr('原地址不可用，已自动切换到可用镜像/备用地址');
  if (ok) return '';
  return switch (target.kind) {
    LinkKind.repo => tr('在模块中心切换到另一个在线仓库（官方/个人）'),
    LinkKind.module => tr('到在线仓库检查更新，或卸载后从其他仓库重装'),
    LinkKind.config => tr('接口可能已失效，换一条影视接口地址重新载入'),
  };
}

/// 检测单个目标：逐线路尝试，任一返回 200/206 且内容非空非
/// 网页即视为可用（接口/索引返回 HTML 基本是拦截页或落地页）。
Future<LinkCheckResult> checkLink(
  LinkTarget target, {
  Duration timeout = const Duration(seconds: 8),
  HttpClient Function()? clientFactory,
}) async {
  final watch = Stopwatch()..start();
  var lastStatus = 0;
  var lastKind = 'unknown';
  Object? lastError;
  for (final route in linkRoutes(target.url, target.alternates)) {
    final client = (clientFactory ?? HttpClient.new)()
      ..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(Uri.parse(route)).timeout(timeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'okhttp/4.12.0');
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-65535');
      final response = await request.close().timeout(timeout);
      lastStatus = response.statusCode;
      final bytes = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length >= 65536) break;
      }
      lastKind = classifyLinkContent(
        bytes,
        response.headers.contentType?.mimeType ?? '',
      );
      final ok =
          (lastStatus == 200 || lastStatus == 206) &&
          lastKind != 'empty' &&
          lastKind != 'html';
      if (ok) {
        watch.stop();
        return LinkCheckResult(
          target: target,
          ok: true,
          statusCode: lastStatus,
          elapsedMs: watch.elapsedMilliseconds,
          contentKind: lastKind,
          reason: route == target.url ? '' : _reasonFor(0, lastKind, lastError),
          suggestion: _suggestionFor(target, true, route != target.url),
          workingUrl: route,
        );
      }
      lastError = null;
    } catch (error) {
      lastError = error;
      lastStatus = 0;
    } finally {
      client.close(force: true);
    }
  }
  watch.stop();
  return LinkCheckResult(
    target: target,
    ok: false,
    statusCode: lastStatus,
    elapsedMs: watch.elapsedMilliseconds,
    contentKind: lastKind,
    reason: _reasonFor(lastStatus, lastKind, lastError),
    suggestion: _suggestionFor(target, false, false),
    workingUrl: '',
  );
}

/// 收集诊断目标：只收能自动切换的在线仓库与影视接口
/// （当前+历史作备用）。模块类换不了的诊断已删，
/// [installed]/[index] 参数保留兼容调用方，不再生成目标。
List<LinkTarget> collectLinkTargets(
  LocalStore store, {
  List<SourceModule> installed = const [],
  List<ModuleIndexEntry> index = const [],
}) {
  final targets = <LinkTarget>[];
  final seen = <String>{};
  void add(LinkTarget target) {
    if (target.url.trim().isEmpty || !seen.add(target.url)) return;
    targets.add(target);
  }

  // 在线仓库（index.json）：只保留官方 + 个人，当前选中优先，
  // 另一个作备用；旧版存的第三方/自定义地址回落官方仓库。
  const indexRepos = [
    'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json',
    'https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json',
  ];
  final savedIndexUrl = store.preferences.getString('moduleIndexUrl');
  final indexUrl =
      savedIndexUrl != null &&
          (indexRepos.any(
                (repo) =>
                    savedIndexUrl == repo || savedIndexUrl.endsWith(repo),
              ) ||
              (savedIndexUrl.startsWith('http') &&
                  Uri.tryParse(savedIndexUrl)?.path.toLowerCase().endsWith(
                        '/index.json',
                      ) ==
                      true))
      ? savedIndexUrl
      : indexRepos.first;
  add(
    LinkTarget(
      kind: LinkKind.repo,
      // 只显示仓库名，不显示内置仓库地址。
      name: indexUrl.endsWith(indexRepos.last)
          ? tr('xg-modules 个人仓库')
          : indexUrl.endsWith(indexRepos.first)
          ? tr('官方仓库')
          : tr('自定义仓库'),
      url: indexUrl,
      alternates: [
        for (final other in indexRepos)
          if (other != indexUrl) other,
      ],
    ),
  );
  final config = store.vodConfigAddress;
  if (config.startsWith('http')) {
    add(
      LinkTarget(
        kind: LinkKind.config,
        name: Uri.tryParse(config)?.host ?? config,
        url: config,
        alternates: [
          for (final item in store.catvodImportHistory)
            if (item != config && item.startsWith('http')) item,
        ],
      ),
    );
  }
  return targets;
}

class LinkDiagnostics {
  LinkDiagnostics._();

  /// 最近一次检查的坏链数（模块中心入口红点）。
  static final brokenCount = ValueNotifier<int>(0);
  static List<LinkCheckResult> lastResults = const [];
  static bool _running = false;

  static const _summaryKey = 'linkDiagSummary';

  static void restore(LocalStore store) {
    final raw = store.preferences.getString(_summaryKey);
    if (raw == null) return;
    try {
      final summary = jsonDecode(raw) as Map<String, dynamic>;
      brokenCount.value = (summary['broken'] as num?)?.toInt() ?? 0;
    } catch (_) {
      // 摘要损坏当没查过，不挡启动。
    }
  }

  /// 全量检查（并发 4），结果持久化摘要并更新红点。
  static Future<List<LinkCheckResult>> runAll(
    LocalStore store, {
    List<SourceModule> installed = const [],
    List<ModuleIndexEntry> index = const [],
    bool light = false,
  }) async {
    if (_running) return lastResults;
    _running = true;
    try {
      var targets = collectLinkTargets(
        store,
        installed: installed,
        index: index,
      );
      if (light) {
        // 启动轻量检查只查仓库/接口/运行时目录，不查每个模块。
        targets = targets
            .where((target) => target.kind != LinkKind.module)
            .toList();
      }
      final results = List<LinkCheckResult?>.filled(targets.length, null);
      var next = 0;
      Future<void> worker() async {
        while (next < targets.length) {
          final slot = next++;
          results[slot] = await checkLink(
            targets[slot],
            timeout: light
                ? const Duration(seconds: 5)
                : const Duration(seconds: 8),
          );
        }
      }

      await Future.wait([
        for (var i = 0; i < 4 && i < targets.length; i++) worker(),
      ]);
      lastResults = results.whereType<LinkCheckResult>().toList();
      // 做实：坏站源找到可用镜像/备用就自动切换落盘，
      // 不等用户再点一键切换；仓库与接口都同口径。
      for (final result in lastResults) {
        if (!result.switched) continue;
        try {
          switch (result.target.kind) {
            case LinkKind.repo:
              await store.preferences.setString(
                'moduleIndexUrl',
                result.workingUrl,
              );
            case LinkKind.config:
              await store.setVodConfigAddress(result.workingUrl);
              await store.addCatvodImportHistory(result.workingUrl);
            case LinkKind.module:
              break;
          }
        } catch (_) {
          // 落盘失败不挡诊断结果，下次检查会再试。
        }
      }
      final broken = lastResults.where((result) => !result.ok).length;
      brokenCount.value = broken;
      await store.preferences.setString(
        _summaryKey,
        jsonEncode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'total': lastResults.length,
          'broken': broken,
          'results': [for (final result in lastResults) result.toJson()],
        }),
      );
      return lastResults;
    } finally {
      _running = false;
    }
  }

  /// 启动时轻量检查：延迟执行、6 小时内不重复，失败不打扰。
  static void scheduleLightCheck(LocalStore store) {
    restore(store);
    final raw = store.preferences.getString(_summaryKey);
    if (raw != null) {
      try {
        final at =
            ((jsonDecode(raw) as Map<String, dynamic>)['at'] as num?)
                ?.toInt() ??
            0;
        if (DateTime.now().millisecondsSinceEpoch - at <
            const Duration(hours: 6).inMilliseconds) {
          return;
        }
      } catch (_) {}
    }
    Future<void>.delayed(const Duration(seconds: 8), () async {
      try {
        await runAll(store, light: true);
      } catch (_) {
        // 轻量检查失败静默，手动诊断时再报。
      }
    });
  }

  static String exportText(List<LinkCheckResult> results) {
    final buffer = StringBuffer()
      ..writeln(tr('链接诊断 {0}', [DateTime.now().toIso8601String()]));
    for (final result in results) {
      buffer.writeln(
        '[${result.ok ? 'OK' : 'FAIL'}] ${result.target.kindLabel} '
        '${result.target.name} ${result.target.url} '
        'status=${result.statusCode} ${result.elapsedMs}ms '
        'content=${result.contentKind}'
        '${result.reason.isEmpty ? '' : ' reason=${result.reason}'}'
        '${result.switched ? ' working=${result.workingUrl}' : ''}',
      );
    }
    return buffer.toString();
  }
}
