import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../python_spider_host.dart' show newPythonEngineToken;
import '../app_scope.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';

/// 借力引擎：安卓/PC 本机作 Python 引擎，iOS/iPad 同网借力跑
/// Python 爬虫站。服务端只执行本机已装模块（按 siteKey 映射）；
/// 6 位短码只在首次配对时换长 token（存系统凭据库），换码撤销
/// 全部已配对设备。开关与短码存本机，不进备份。
/// iOS/iPad 本机无 Python 运行时，这里只填同网引擎的配对码。
class PythonEngineCard extends StatefulWidget {
  const PythonEngineCard({super.key, required this.store});
  final LocalStore store;

  @override
  State<PythonEngineCard> createState() => _PythonEngineCardState();
}

class _PythonEngineCardState extends State<PythonEngineCard> {
  final _borrowInput = TextEditingController();
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _borrowInput.text = widget.store.pythonBorrowToken;
  }

  @override
  void dispose() {
    _borrowInput.dispose();
    super.dispose();
  }

  Future<void> _toggle(bool enabled) async {
    final repository = AppScope.of(context).repository;
    setState(() => _busy = true);
    try {
      await saveSetting(context, () async {
        final code = await repository.setPythonEngineEnabled(
          enabled,
          token: widget.store.pythonEngineToken,
        );
        await widget.store.setPythonEngine(enabled: enabled, token: code);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _regenerate() async {
    final repository = AppScope.of(context).repository;
    setState(() => _busy = true);
    try {
      await saveSetting(context, () async {
        final code = await repository.setPythonEngineEnabled(
          true,
          token: newPythonEngineToken(),
        );
        await widget.store.setPythonEngine(enabled: true, token: code);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveBorrowToken() async {
    final repository = AppScope.of(context).repository;
    final code = _borrowInput.text.trim();
    await saveSetting(context, () async {
      await widget.store.setPythonBorrowToken(code);
      repository.setPythonBorrowToken(code);
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(code.isEmpty ? tr('已清除借力配对码') : tr('借力配对码已保存'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final repository = AppScope.of(context).repository;
    final admin = store.profile.admin;
    if (!repository.pythonEngineCanServe) {
      // iOS/iPad：借力客户端，只填配对码。
      return SettingsCard(
        children: [
          SettingsTile(
            title: tr('借力引擎配对码'),
            subtitle: admin
                ? tr(
                    '本机没有 Python 运行时：填同网安卓/PC 糖果「借力引擎」显示的 6 位配对码，首次借力时自动换长 token 保存，Python 爬虫站借那台设备运行',
                  )
                : tr('需要管理员'),
            enabled: admin,
          ),
          if (admin)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _borrowInput,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: InputDecoration(
                        labelText: tr('6 位配对码'),
                        hintText: tr('留空清除'),
                      ),
                      onSubmitted: (_) => _saveBorrowToken(),
                    ),
                  ),
                  FilledButton(
                    onPressed: _saveBorrowToken,
                    child: Text(tr('保存')),
                  ),
                ],
              ),
            ),
        ],
      );
    }
    final enabled = store.pythonEngineEnabled;
    final running = repository.pythonEngineRunning;
    final code = store.pythonEngineToken;
    final addresses = repository.pythonEngineAddresses;
    final port = repository.pythonEnginePort;
    return SettingsCard(
      children: [
        SwitchTile(
          title: tr('借力引擎'),
          subtitle: !admin
              ? tr('需要管理员')
              : enabled && running
              ? tr('运行中：同网 iOS/iPad 输入配对码配对后，可借本机已装的 Python 模块播放')
              : enabled
              ? tr('已开启但未运行，请关掉再打开重试')
              : tr('开启后同网 iOS/iPad 可借本机 Python 运行时跑爬虫站，只执行本机已装模块'),
          value: enabled,
          onChanged: admin && !_busy ? _toggle : null,
        ),
        if (admin && code.isNotEmpty)
          SettingsTile(
            title: tr('借力配对码'),
            subtitle: running && addresses.isNotEmpty && port != null
                ? tr('在 iOS/iPad 糖果设置里填这个码；本机地址 {0}', [
                    addresses.map((host) => '$host:$port').join('、'),
                  ])
                : tr('在 iOS/iPad 糖果设置里填这个码（开启借力引擎后生效）'),
            value: code,
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: code));
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(tr('配对码已复制'))));
              }
            },
          ),
        if (admin && enabled)
          SettingsTile(
            title: tr('换一个配对码'),
            subtitle: tr('换码后旧码与已配对设备立即失效，同网设备要重新填新码配对'),
            enabled: !_busy,
            onTap: _regenerate,
          ),
        if (admin && enabled)
          SettingsTile(
            title: tr('已配对设备'),
            subtitle: tr('配对短码只在首次配对时使用，之后凭长 token 调用'),
            value: tr('{0} 台', [repository.pythonEnginePairedCount]),
          ),
        if (admin) ..._recentCallTiles(context),
        if (Platform.isAndroid)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              tr('借力时本机需保持糖果在前台或后台运行，锁屏久了系统可能停掉引擎。'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  /// 最近借力调用（模块 / 时间 / 来源 IP）：持久化记录与本次运行
  /// 内存记录合并去重，最新在前，最多展示 5 条。
  List<Widget> _recentCallTiles(BuildContext context) {
    final repository = AppScope.of(context).repository;
    final seen = <String>{};
    final records = [
      ...repository.pythonEngineRecentCalls,
      ...widget.store.pythonEngineRecentCalls,
    ]..sort((a, b) => b.at.compareTo(a.at));
    final shown = [
      for (final record in records)
        if (seen.add(
          '${record.at.millisecondsSinceEpoch}|${record.siteKey}|${record.remote}',
        ))
          record,
    ].take(5).toList();
    if (shown.isEmpty) {
      return [
        SettingsTile(
          title: tr('最近借力调用'),
          subtitle: tr('暂无记录，同网设备借力后这里显示模块、时间与来源 IP'),
        ),
      ];
    }
    String two(int value) => value.toString().padLeft(2, '0');
    return [
      SettingsTile(title: tr('最近借力调用')),
      for (final record in shown)
        SettingsTile(
          title: record.module.isEmpty ? record.siteKey : record.module,
          subtitle: tr('{0} · 来源 {1}', [
            '${record.at.month}-${record.at.day} '
                '${two(record.at.hour)}:${two(record.at.minute)}:${two(record.at.second)}',
            record.remote,
          ]),
          value: record.ok ? tr('成功') : tr('失败'),
        ),
    ];
  }
}
