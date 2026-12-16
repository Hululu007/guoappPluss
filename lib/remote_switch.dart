import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';

/// 远程服务开关：启动时拉公开仓开关文件（docs/remote-switch.json，
/// 经 GitHub Pages 与 raw 双源发布），只有文件明确写
/// `"enabled": false`（或当前版本低于 `minVersion`）才停用。
///
/// 防误关口径（宁可放行、不可误杀）：
/// - 字段缺失、类型不对、JSON 格式错、HTTP 非 200、超时、
///   断网——一律视为「没有明确结论」，放行进主界面；
/// - 双源不一致时以最新为准：两源都带 revision 时取
///   revision 大者；任一源缺 revision 无法判新旧时恢复
///   优先（明确放行盖过明确停用），防恢复后一源 CDN
///   还停在旧的 enabled=false 把用户继续误杀。代价是
///   停用生效可能要等双源都更新（CDN 缓存数分钟）；
/// - 只缓存「网络明确停用」这一种状态（12 小时），防停用后
///   断网重启绕过；一旦在线拉到明确放行立即清缓存，
///   恢复开关后重启（或点停用页「重新检查」）即恢复，
///   不会因旧缓存继续停用；缓存过期后离线也放行，
///   误关最长影响 12 小时且仅限全程离线的设备。
class RemoteSwitchVerdict {
  const RemoteSwitchVerdict({
    required this.blocked,
    this.message = '',
    this.minVersion = '',
    this.fromCache = false,
    this.revision = 0,
  });

  static const allowed = RemoteSwitchVerdict(blocked: false);

  final bool blocked;

  /// 停用页展示文案（开关文件 message，已限长；空则用默认文案）。
  final String message;

  /// 因 minVersion 停用时的最低版本；enabled=false 停用时为空。
  /// 缓存回读时据此判断升级后是否还该停用。
  final String minVersion;

  final bool fromCache;

  /// 开关文件 revision（写入方每次改开关递增，如毫秒时间戳）；
  /// 0 = 文件没带 revision，双源判新旧时不拿它当最新。
  final int revision;
}

/// 解析单个开关文件内容。返回 null = 没有明确结论（放行口径
/// 由调用方合并），只有明确停用/明确放行才返回结论。
RemoteSwitchVerdict? parseRemoteSwitch(
  Object? decoded, {
  required String currentVersion,
}) {
  if (decoded is! Map) return null;
  final enabled = decoded['enabled'];
  final revision = _revision(decoded['revision']);
  final message = _message(decoded['message']);
  final minVersion = decoded['minVersion'];
  final minText = minVersion is String ? minVersion.trim() : '';
  // minVersion 明确且当前版本可解析、确实更低才停用；
  // 任一版本串解析不了就不拿它停用，防格式错误杀。
  final belowMin =
      minText.isNotEmpty &&
      (compareAppVersions(currentVersion, minText) ?? 0) < 0;
  if (enabled == false) {
    // 全量停用与版本无关：不记 minVersion，免得升级后
    // 离线读缓存时误判「已达标」把停用放掉。
    return RemoteSwitchVerdict(
      blocked: true,
      message: message,
      revision: revision,
    );
  }
  if (belowMin) {
    return RemoteSwitchVerdict(
      blocked: true,
      message: message,
      minVersion: minText,
      revision: revision,
    );
  }
  if (enabled == true) {
    return RemoteSwitchVerdict(blocked: false, revision: revision);
  }
  // enabled 缺失/类型不对且 minVersion 没明确拦下：无结论。
  return null;
}

String _message(Object? value) {
  if (value is! String) return '';
  final text = value.trim();
  return text.length > 300 ? text.substring(0, 300) : text;
}

int _revision(Object? value) {
  if (value is int && value > 0) return value;
  if (value is num && value > 0 && value == value.roundToDouble()) {
    return value.toInt();
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null && parsed > 0) return parsed;
  }
  return 0;
}

/// 合并双源结论：以最新为准、恢复优先防误杀。
///
/// - 全部结论都带 revision：只认 revision 最大的一组，
///   同 revision 不一致时恢复优先；
/// - 任一结论缺 revision：无法可靠判新旧（写入方可能没写
///   revision，缺字段的那份反而可能是最新），此时明确
///   放行盖过明确停用——恢复后旧 CDN 的 false 不再误杀；
/// - 只有停用结论（另一源超时/失败）才停用并缓存。
RemoteSwitchVerdict? mergeRemoteSwitchVerdicts(
  List<RemoteSwitchVerdict> verdicts,
) {
  if (verdicts.isEmpty) return null;
  var candidates = verdicts;
  if (verdicts.every((verdict) => verdict.revision > 0)) {
    final latest = verdicts
        .map((verdict) => verdict.revision)
        .reduce((a, b) => a > b ? a : b);
    candidates = [
      for (final verdict in verdicts)
        if (verdict.revision == latest) verdict,
    ];
  }
  for (final verdict in candidates) {
    if (!verdict.blocked) return verdict;
  }
  return candidates.first;
}

/// 版本比较：`2.5.62` / `2.5.62+256` 形式，逐段数值比较，
/// 缺段按 0。任一串不是纯数字分段返回 null（不可比较）。
int? compareAppVersions(String a, String b) {
  final left = _versionParts(a);
  final right = _versionParts(b);
  if (left == null || right == null) return null;
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) return l < r ? -1 : 1;
  }
  return 0;
}

List<int>? _versionParts(String version) {
  final core = version.trim().split('+').first;
  if (core.isEmpty) return null;
  final parts = <int>[];
  for (final segment in core.split('.')) {
    final value = int.tryParse(segment);
    if (value == null || value < 0 || segment.trim() != segment) return null;
    parts.add(value);
  }
  return parts.isEmpty || parts.length > 4 ? null : parts;
}

typedef RemoteSwitchFetcher = Future<String?> Function(Uri url);

abstract final class RemoteSwitch {
  /// 双源：Pages 与 raw 内容同一份 docs/remote-switch.json，
  /// 任一源被缓存/故障时另一源兜底。
  static const urls = [
    'https://jiaguoliang2022.github.io/guoapp/remote-switch.json',
    'https://raw.githubusercontent.com/jiaguoliang2022/guoapp/main/'
        'docs/remote-switch.json',
  ];

  /// 总等待上限：与启动初始化并行，超时按无结论放行，
  /// 不为停用把启动拖长。
  static const totalTimeout = Duration(seconds: 4);

  /// 明确停用的缓存有效期（见类注释防误关口径）。
  static const cacheTtl = Duration(hours: 12);

  static const _cacheMessageKey = 'remote_switch_blocked_message';
  static const _cacheMinVersionKey = 'remote_switch_blocked_min_version';
  static const _cacheAtKey = 'remote_switch_blocked_at_ms';
  static const _cacheRevisionKey = 'remote_switch_blocked_revision';

  static Future<RemoteSwitchVerdict> check({
    required String currentVersion,
    RemoteSwitchFetcher? fetcher,
    SharedPreferences? preferences,
    DateTime? now,
  }) async {
    final fetch = fetcher ?? _fetch;
    // prefs 也在超时内：卡住不能拖启动，拿不到就无缓存放行判定。
    SharedPreferences? prefs = preferences;
    if (prefs == null) {
      try {
        prefs = await SharedPreferences.getInstance().timeout(
          const Duration(seconds: 2),
        );
      } catch (_) {
        prefs = null;
      }
    }
    final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final verdicts = <RemoteSwitchVerdict>[];
    final pending = <Future<void>>[
      for (final url in urls)
        () async {
          try {
            // 时间戳查询串绕 CDN 旧缓存，停用/恢复尽快生效。
            final uri = Uri.parse(url).replace(
              queryParameters: {'t': '$stamp'},
            );
            final body = await fetch(uri);
            if (body == null) return;
            final verdict = parseRemoteSwitch(
              jsonDecode(body),
              currentVersion: currentVersion,
            );
            if (verdict != null) verdicts.add(verdict);
          } catch (_) {
            // 单源失败/格式错：无结论，不影响另一源与放行口径。
          }
        }(),
    ];
    try {
      await Future.wait(pending).timeout(totalTimeout);
    } on TimeoutException {
      // 用已到达的结论判定；一个都没到就是无结论放行。
    }
    final merged = mergeRemoteSwitchVerdicts(verdicts);
    if (merged != null) {
      if (merged.blocked) {
        if (prefs != null) await _cacheBlocked(prefs, merged, stamp);
        return merged;
      }
      // 明确放行（含双源不一致时恢复优先）：立即清掉旧停用
      // 缓存，恢复不被本地缓存继续拦截。
      if (prefs != null) await _clearCache(prefs);
      return merged;
    }
    // 无明确结论（离线/超时/格式错）：只认未过期的明确停用缓存，
    // 其余一律放行，绝不误杀。
    final cached = prefs == null
        ? null
        : _readCache(prefs, stamp, currentVersion);
    if (cached != null) return cached;
    if (prefs != null) await _clearCache(prefs);
    return RemoteSwitchVerdict.allowed;
  }

  static Future<String?> _fetch(Uri url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 2500);
    try {
      final request = await client
          .getUrl(url)
          .timeout(const Duration(milliseconds: 3500));
      request.headers.set('User-Agent', 'CandyRemoteSwitch');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      request.headers.set(HttpHeaders.pragmaHeader, 'no-cache');
      final response = await request.close().timeout(
        const Duration(milliseconds: 3500),
      );
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((_) {});
        return null;
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(
        const Duration(milliseconds: 3500),
      )) {
        bytes.addAll(chunk);
        // 开关文件只有几百字节，超限必是异常响应，弃用放行。
        if (bytes.length > 64 * 1024) return null;
      }
      return utf8.decode(bytes);
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _cacheBlocked(
    SharedPreferences prefs,
    RemoteSwitchVerdict verdict,
    int stampMs,
  ) async {
    try {
      await prefs.setString(_cacheMessageKey, verdict.message);
      await prefs.setString(_cacheMinVersionKey, verdict.minVersion);
      await prefs.setInt(_cacheAtKey, stampMs);
      await prefs.setInt(_cacheRevisionKey, verdict.revision);
    } catch (_) {}
  }

  static RemoteSwitchVerdict? _readCache(
    SharedPreferences prefs,
    int stampMs,
    String currentVersion,
  ) {
    final at = prefs.getInt(_cacheAtKey);
    if (at == null) return null;
    final age = stampMs - at;
    // 时钟被回拨（age 为负）不放行绕过停用：偏差在有效期内仍认缓存；
    // 偏差大到离谱才当缓存不可信放行，防误关锁死。
    if (age > cacheTtl.inMilliseconds || age < -cacheTtl.inMilliseconds) {
      return null;
    }
    final minVersion = prefs.getString(_cacheMinVersionKey) ?? '';
    // 因旧版本被 minVersion 拦下的缓存，升级达标后不再停用。
    if (minVersion.isNotEmpty &&
        (compareAppVersions(currentVersion, minVersion) ?? -1) >= 0) {
      return null;
    }
    return RemoteSwitchVerdict(
      blocked: true,
      message: prefs.getString(_cacheMessageKey) ?? '',
      minVersion: minVersion,
      fromCache: true,
      revision: prefs.getInt(_cacheRevisionKey) ?? 0,
    );
  }

  static Future<void> _clearCache(SharedPreferences prefs) async {
    try {
      await prefs.remove(_cacheMessageKey);
      await prefs.remove(_cacheMinVersionKey);
      await prefs.remove(_cacheAtKey);
      await prefs.remove(_cacheRevisionKey);
    } catch (_) {}
  }
}

/// 服务停用全屏页：结论到达后切入、返回键不退出到主界面；
/// 「重新检查」按钮自动聚焦，TV 遥控方向/确认键可操作，
/// PC 鼠标、手机触摸同样可点。恢复开关后点它或重启即恢复。
class RemoteSwitchBlockedApp extends StatelessWidget {
  const RemoteSwitchBlockedApp({
    super.key,
    required this.message,
    required this.version,
    required this.checking,
    required this.onRetry,
  });

  final String message;
  final String version;
  final bool checking;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final text = message.trim().isEmpty ? tr('服务暂时暂停，请稍后再试。') : message.trim();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: PopScope(
        canPop: false,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.pause_circle_outline, size: 72),
                      const SizedBox(height: 24),
                      Text(
                        tr('服务暂停'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        text,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 20, height: 1.5),
                      ),
                      const SizedBox(height: 32),
                      FilledButton(
                        autofocus: true,
                        onPressed: checking ? null : onRetry,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 36,
                            vertical: 18,
                          ),
                          textStyle: const TextStyle(fontSize: 20),
                        ),
                        child: Text(checking ? tr('检查中…') : tr('重新检查')),
                      ),
                      if (version.trim().isNotEmpty) ...[
                        const SizedBox(height: 20),
                        Text(
                          tr('当前版本 {0}', [version.trim()]),
                          style: const TextStyle(
                            fontSize: 14,
                            color: Colors.white54,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
