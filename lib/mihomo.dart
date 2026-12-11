import 'models.dart';

/// mihomo 代理内核状态（Go 核心管理，全端共用）。
/// 订阅地址只存本机核心目录，状态里只回主机名不回完整地址。
class MihomoStatus {
  const MihomoStatus({
    this.supported = false,
    this.platform = '',
    this.arch = '',
    this.kernelInstalled = false,
    this.kernelVersion = '',
    this.kernelSize = 0,
    this.downloading = false,
    this.running = false,
    this.mixedPort = 31600,
    this.controllerPort = 19090,
    this.autoStart = false,
    this.hasSubscription = false,
    this.subscriptionHost = '',
    this.configReady = false,
    this.configSource = '',
    this.node = '',
    this.lastError = '',
    this.logs = const [],
  });

  final bool supported, kernelInstalled, downloading, running;
  final bool autoStart, hasSubscription, configReady;
  final String platform, arch, kernelVersion, subscriptionHost;
  final String configSource, node, lastError;
  final int kernelSize, mixedPort, controllerPort;
  final List<String> logs;

  factory MihomoStatus.fromJson(Map<String, dynamic> data) => MihomoStatus(
    supported: data['supported'] == true,
    platform: data['platform'] as String? ?? '',
    arch: data['arch'] as String? ?? '',
    kernelInstalled: data['kernelInstalled'] == true,
    kernelVersion: data['kernelVersion'] as String? ?? '',
    kernelSize: intValue(data['kernelSize']),
    downloading: data['downloading'] == true,
    running: data['running'] == true,
    mixedPort: intValue(data['mixedPort']),
    controllerPort: intValue(data['controllerPort']),
    autoStart: data['autoStart'] == true,
    hasSubscription: data['hasSubscription'] == true,
    subscriptionHost: data['subscriptionHost'] as String? ?? '',
    configReady: data['configReady'] == true,
    configSource: data['configSource'] as String? ?? '',
    node: data['node'] as String? ?? '',
    lastError: data['lastError'] as String? ?? '',
    logs: [
      for (final line in data['logs'] as List? ?? const [])
        if (line is String) line,
    ],
  );
}

class MihomoNode {
  const MihomoNode(this.name, this.type, this.delay);
  final String name, type;
  final int delay;
}

class MihomoGroup {
  const MihomoGroup(this.name, this.type, this.now, this.options);
  final String name, type, now;
  final List<MihomoNode> options;

  factory MihomoGroup.fromJson(Map<String, dynamic> data) => MihomoGroup(
    data['name'] as String? ?? '',
    data['type'] as String? ?? '',
    data['now'] as String? ?? '',
    [
      for (final item in data['options'] as List? ?? const [])
        if (item is Map)
          MihomoNode(
            item['name'] as String? ?? '',
            item['type'] as String? ?? '',
            intValue(item['delay']),
          ),
    ],
  );
}
