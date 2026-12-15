import 'app_language.dart';

/// 崩溃证据摘要：把 Dart / Android 原生（CrashEvidence.kt）/ Go 核心
/// 三路落盘的 pending-*.json 统一成诊断页与诊断导出可读的
/// 「时间 + 原因人话 + 版本」一行。不带堆栈；message 只留截断摘录，
/// 展示/导出前仍须过 redactSensitiveText 脱敏（地址/token/路径）。
class CrashRecordSummary {
  const CrashRecordSummary({
    required this.time,
    required this.source,
    required this.type,
    required this.version,
    required this.platform,
    required this.context,
    required this.message,
    required this.fingerprint,
  });

  factory CrashRecordSummary.fromPayload(Map<String, Object?> payload) {
    String text(String key) => payload[key]?.toString() ?? '';
    return CrashRecordSummary(
      time: DateTime.tryParse(text('time'))?.toLocal(),
      source: text('source'),
      type: text('type'),
      version: text('version'),
      platform: text('platform'),
      context: text('context'),
      message: text('message'),
      fingerprint: text('fingerprint'),
    );
  }

  final DateTime? time;
  final String source;
  final String type;
  final String version;
  final String platform;

  /// Go safeGo 后台任务名（定位键），其余来源为空。
  final String context;
  final String message;
  final String fingerprint;

  /// 摘要落盘格式（history.json）：只留摘要字段，堆栈不进历史，
  /// 待报文件上报删除后诊断页仍能看到最近崩溃。
  Map<String, Object?> toJson() => {
    'time': time?.toUtc().toIso8601String() ?? '',
    'source': source,
    'type': type,
    'version': version,
    'platform': platform,
    'context': context,
    'message': message.length > 500 ? message.substring(0, 500) : message,
    'fingerprint': fingerprint,
  };

  String get _dedupeKey => fingerprint.isNotEmpty
      ? '$fingerprint|${time?.toIso8601String() ?? ''}'
      : '$source|$type|${time?.toIso8601String() ?? ''}|$message';

  String get _simpleType {
    final name = type.split('.').last.trim();
    return name.isEmpty ? tr('未知错误') : name;
  }

  /// 原因人话：按来源/类型映射，不回引原始堆栈。
  String get reason {
    if (source == 'android-exit') return _exitReason;
    return switch (source) {
      'android-uncaught' => tr('应用崩溃（未捕获异常 {0}）', [_simpleType]),
      'spider-bridge' => tr('爬虫桥层严重错误（{0}）', [_simpleType]),
      'exo-bridge' => tr('播放桥层严重错误（{0}）', [_simpleType]),
      'go-core' =>
        context.isEmpty ? tr('本地核心异常（panic）') : tr('后台任务异常已恢复（{0}）', [context]),
      'flutter' || 'platform' => tr('界面层未处理错误（{0}）', [_simpleType]),
      _ => type.isEmpty ? tr('未知崩溃') : tr('崩溃（{0}）', [_simpleType]),
    };
  }

  /// Android ApplicationExitInfo 退出原因人话。type 形如
  /// process-exit-low-memory，message 带 status/pssKb/process 等键值。
  String get _exitReason {
    final kind = type.replaceFirst('process-exit-', '');
    final base = switch (kind) {
      'low-memory' => tr('系统内存不足，进程被杀（低内存）'),
      'crash-native' => tr('原生层崩溃（native 信号）'),
      'crash' => tr('应用崩溃（Java/Kotlin 未捕获异常）'),
      'anr' => tr('应用无响应（ANR），被系统结束'),
      'signaled' => tr('进程被信号终止{0}', [_signalText]),
      'excessive-resource' => tr('资源占用过高，被系统结束'),
      'initialization-failure' => tr('进程初始化失败'),
      'dependency-died' => tr('依赖进程死亡，进程被系统结束'),
      'permission-change' => tr('权限变更，进程被系统结束（非崩溃）'),
      'other' => tr('进程被系统结束（原因未明）'),
      _ => tr('进程异常退出（{0}）', [kind]),
    };
    final extras = <String>[
      if (_processLabel.isNotEmpty) _processLabel,
      if (_pssText.isNotEmpty) _pssText,
    ];
    return extras.isEmpty ? base : '$base，${extras.join('，')}';
  }

  String get _signalText {
    final status = _messageValue('status');
    final signal = int.tryParse(status ?? '');
    if (signal == null || signal == 0) return '';
    final name = switch (signal) {
      4 => 'SIGILL',
      6 => 'SIGABRT',
      7 => 'SIGBUS',
      8 => 'SIGFPE',
      9 => 'SIGKILL',
      11 => 'SIGSEGV',
      _ => '',
    };
    return name.isEmpty
        ? tr('（信号 {0}）', [signal])
        : tr('（信号 {0} {1}）', [signal, name]);
  }

  String get _processLabel {
    final process = _messageValue('process');
    if (process == null || process.isEmpty || process == 'main') return '';
    return tr('子进程 {0}', [process]);
  }

  String get _pssText {
    final pssKb = int.tryParse(_messageValue('pssKb') ?? '');
    if (pssKb == null || pssKb <= 0) return '';
    return tr('退出时内存约 {0} MB', [(pssKb / 1024).toStringAsFixed(0)]);
  }

  String? _messageValue(String key) =>
      RegExp('$key=([^\\s]+)').firstMatch(message)?[1];

  /// 一行摘要：时间 · 原因 · 版本（· message 摘录）。
  /// 退出类记录的 message 是键值串，已并入原因人话，不再回引；
  /// 其余摘录截断 120 字，调用方展示/导出前必须脱敏。
  String formatLine() {
    final stamp = time == null ? tr('时间未知') : _formatTime(time!);
    final versionText = version.isEmpty ? tr('版本未知') : tr('版本 {0}', [version]);
    final parts = <String>[stamp, reason, versionText];
    if (source != 'android-exit') {
      final excerpt = message.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (excerpt.isNotEmpty) {
        parts.add(
          excerpt.length > 120 ? '${excerpt.substring(0, 120)}…' : excerpt,
        );
      }
    }
    return parts.join(' · ');
  }

  static String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

/// 合并待报与历史摘要：同指纹同时刻去重（归档后待报未删时不双记），
/// Java 崩溃的未捕获异常与退出记录是同一次崩溃的两份证据，只留带
/// 堆栈的未捕获异常一条。按时间倒序，封顶 [limit] 条。
List<CrashRecordSummary> mergeCrashSummaries(
  Iterable<CrashRecordSummary> records, {
  int limit = 10,
}) {
  final byKey = <String, CrashRecordSummary>{};
  for (final record in records) {
    byKey.putIfAbsent(record._dedupeKey, () => record);
  }
  final merged = byKey.values.toList();
  final uncaughtTimes = merged
      .where((record) => record.source == 'android-uncaught')
      .map((record) => record.time)
      .whereType<DateTime>()
      .toList();
  merged.removeWhere(
    (record) =>
        record.source == 'android-exit' &&
        record.type == 'process-exit-crash' &&
        record.time != null &&
        uncaughtTimes.any(
          (time) =>
              time.difference(record.time!).abs() <= const Duration(minutes: 2),
        ),
  );
  merged.sort((a, b) {
    final at = a.time;
    final bt = b.time;
    if (at == null && bt == null) return 0;
    if (at == null) return 1;
    if (bt == null) return -1;
    return bt.compareTo(at);
  });
  return merged.take(limit).toList();
}
