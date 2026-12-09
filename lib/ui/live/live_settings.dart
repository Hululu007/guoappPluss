import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../live/live_store.dart';
import '../../local_store.dart';
import '../settings/settings_rows.dart';
import '../widgets/group_card.dart';
import '../shell/app_shell.dart';
import 'live_page.dart';

/// 设置「播放」组里的直播卡片：入口 + 开机进直播开关。
class LiveSettingsCard extends StatefulWidget {
  const LiveSettingsCard({super.key, required this.store});

  final LocalStore store;

  @override
  State<LiveSettingsCard> createState() => _LiveSettingsCardState();
}

class _LiveSettingsCardState extends State<LiveSettingsCard> {
  late final LiveStore _live = LiveStore(widget.store);

  @override
  void initState() {
    super.initState();
    unawaited(_live.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _live,
    builder: (context, _) => SettingsCard(
      children: [
        SettingsTile(
          title: tr('直播'),
          subtitle: _live.subscriptions.isEmpty
              ? tr('添加 M3U / TXT / JSON 直播源')
              : tr('{0} 个订阅 · {1} 个频道', [
                  _live.subscriptions.length,
                  _live.channelCount,
                ]),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => openPage<void>(
            context,
            (_) => LivePage(store: widget.store, live: _live),
          ),
        ),
        SwitchTile(
          title: tr('开机进直播'),
          subtitle: tr('启动时直接打开直播页（需已有订阅）'),
          value: _live.bootToLive,
          onChanged: _live.setBootToLive,
        ),
      ],
    ),
  );
}
