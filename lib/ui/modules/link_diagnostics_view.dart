import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../link_diagnostics.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../settings/settings_rows.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

/// 链接诊断页：在线仓库/影视接口逐个检测，坏链自动切换
/// 备用/镜像并落盘，换不了的标红报原因，结果可导出复制。
/// 模块中心与设置「诊断」共用同一页，双主题同规格，TV 焦点可达。
class LinkDiagnosticsPage extends StatelessWidget {
  const LinkDiagnosticsPage({
    super.key,
    required this.store,
    this.installed = const [],
    this.index = const [],
  });

  final LocalStore store;
  final List<SourceModule> installed;
  final List<ModuleIndexEntry> index;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('链接诊断'))),
    body: LinkDiagnosticsView(store: store, installed: installed, index: index),
  );
}

class LinkDiagnosticsView extends StatefulWidget {
  const LinkDiagnosticsView({
    super.key,
    required this.store,
    this.installed = const [],
    this.index = const [],
  });

  final LocalStore store;
  final List<SourceModule> installed;
  final List<ModuleIndexEntry> index;

  @override
  State<LinkDiagnosticsView> createState() => _LinkDiagnosticsViewState();
}

class _LinkDiagnosticsViewState extends State<LinkDiagnosticsView> {
  bool _running = false;
  List<LinkCheckResult> _results = LinkDiagnostics.lastResults;

  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    try {
      final results = await LinkDiagnostics.runAll(
        widget.store,
        installed: widget.installed,
        index: widget.index,
      );
      if (mounted) setState(() => _results = results);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final broken = _results.where((result) => !result.ok).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.link_rounded,
              title: tr('链接诊断'),
              subtitle: _results.isEmpty
                  ? tr('检测在线仓库、已安装模块与影视接口是否还活着，坏链自动试镜像与备用地址')
                  : tr('共 {0} 条，{1} 条坏链', [_results.length, broken]),
              trailing: _running
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _running ? null : _run,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          spacing: 8,
          children: [
            FocusRing(
              radius: 999,
              child: TextButton.icon(
                onPressed: _running ? null : _run,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(tr('重新检测')),
              ),
            ),
            FocusRing(
              radius: 999,
              child: TextButton.icon(
                onPressed: _results.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(
                          ClipboardData(
                            text: LinkDiagnostics.exportText(_results),
                          ),
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(tr('诊断结果已复制'))),
                          );
                        }
                      },
                icon: const Icon(Icons.copy_rounded),
                label: Text(tr('导出诊断（复制）')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final result in _results)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SettingsCard(
              children: [
                SettingsTile(
                  icon: result.ok
                      ? Icons.check_circle_rounded
                      : Icons.error_rounded,
                  title: '${result.target.kindLabel} · ${result.target.name}',
                  subtitle: [
                    // 内置在线仓库地址不显示，只报状态。
                    if (result.target.kind != LinkKind.repo)
                      result.target.url,
                    tr('状态 {0} · {1}ms · {2}', [
                      result.statusCode,
                      result.elapsedMs,
                      result.contentKind,
                    ]),
                    if (result.reason.isNotEmpty) result.reason,
                    if (result.suggestion.isNotEmpty) result.suggestion,
                    if (result.switched) tr('已自动切换到可用镜像/备用地址'),
                  ].join('\n'),
                  trailing: result.switched
                      ? const Icon(Icons.swap_horiz_rounded)
                      : null,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
