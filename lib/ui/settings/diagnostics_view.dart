import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'diary_view.dart';
import 'settings_rows.dart';

/// 诊断（原版设置最后一项）：版本/平台、日志、播放诊断、引擎状态、崩溃记录。
class DiagnosticsView extends StatelessWidget {
  const DiagnosticsView({super.key, required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final version = AppScope.of(context).version;
    return ValueListenableBuilder(
      valueListenable: DiaryService.revision,
      builder: (context, _, _) {
        final entries = DiaryService.entries;
        final video = entries.where((e) => e.contains('[Video]')).toList();
        final crashes = entries
            .where(
              (e) =>
                  e.toLowerCase().contains('crash') ||
                  e.contains('崩溃') ||
                  e.contains('闪退'),
            )
            .toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            SettingsCard(
              children: [
                SettingsTile(
                  title: tr('版本'),
                  value: version.isEmpty ? tr('版本未知') : version,
                ),
                SettingsTile(
                  title: tr('平台'),
                  value:
                      '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
                ),
                SettingsTile(
                  title: tr('引擎'),
                  subtitle: tr('Python / JS / type4 引擎已内置，状态见模块中心'),
                ),
                SettingsTile(
                  title: tr('播放诊断'),
                  subtitle: video.isEmpty ? tr('暂无播放记录') : video.last,
                ),
                SettingsTile(
                  title: tr('崩溃记录'),
                  subtitle: crashes.isEmpty ? tr('暂无崩溃记录') : crashes.last,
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
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: DiaryService.fullText),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(SnackBar(content: Text(tr('日志已复制'))));
                      }
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: Text(tr('导出日志（复制）')),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(height: 420, child: const DiaryView()),
          ],
        );
      },
    );
  }
}
