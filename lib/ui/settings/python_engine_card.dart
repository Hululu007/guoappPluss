import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../python_spider_host.dart'
    show
        PythonEnginePairedDevice,
        newPythonEngineToken,
        pythonEnginePairingWindow;
import '../app_scope.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';

/// 借力引擎：安卓/PC 本机作 Python 引擎，iOS/iPad 同网借力跑
/// Python 爬虫站。服务端只执行本机已装模块（按 siteKey 映射）；
/// 6 位短码只在首次配对时换长 token（存系统凭据库），手动解冻
/// 开启 5 分钟配对窗口，窗口内可配多台、到期自动冻结；已配对
/// 设备可逐台撤销，换码撤销全部。开关、短码与窗口截止存本机，
/// 不进备份。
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
  Timer? _refreshTimer;
  var _refreshSignature = '';

  @override
  void initState() {
    super.initState();
    _borrowInput.text = widget.store.pythonBorrowToken;
    // 引擎未运行时也读出已配对清单供展示/撤销；配对在外部发生
    // （同网设备填码）时靠定时刷新反映冻结与新设备。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final repository = AppScope.of(context).repository;
      if (!repository.pythonEngineCanServe) return;
      // 引擎未运行时服务层没有本机保存的冻结/窗口状态，先恢复
      // 进来再展示与倒计时，免得把已冻结显示成开放。
      final savedFrozen = widget.store.pythonEnginePairingFrozenState;
      if (!repository.pythonEngineRunning && savedFrozen != null) {
        repository.setPythonEnginePairingFrozen(
          savedFrozen,
          openUntil: widget.store.pythonEnginePairingOpenUntil,
        );
      }
      await repository.loadPythonEnginePairedDevices(
        widget.store.pythonEngineToken,
      );
      if (mounted) setState(() {});
      _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final frozen = repository.pythonEnginePairingFrozen;
        final openUntil = repository.pythonEnginePairingOpenUntil;
        if (frozen != widget.store.pythonEnginePairingFrozenState ||
            openUntil?.millisecondsSinceEpoch !=
                widget
                    .store
                    .pythonEnginePairingOpenUntil
                    ?.millisecondsSinceEpoch) {
          unawaited(
            widget.store.setPythonEnginePairingFrozen(
              frozen,
              openUntil: openUntil,
            ),
          );
        }
        final remaining = openUntil?.difference(DateTime.now()).inSeconds;
        final signature =
            '$frozen|$remaining|${repository.pythonEngineRunning}|'
            '${repository.pythonEnginePairedDevices.map((d) => '${d.id}:${d.lastSeenAt.millisecondsSinceEpoch}').join(',')}';
        if (signature == _refreshSignature) return;
        _refreshSignature = signature;
        setState(() {});
      });
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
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
          pairingFrozen: widget.store.pythonEnginePairingFrozenState,
          pairingOpenUntil: widget.store.pythonEnginePairingOpenUntil,
        );
        await widget.store.setPythonEngine(
          enabled: enabled,
          token: code,
          pairingFrozen: repository.pythonEnginePairingFrozen,
          pairingOpenUntil: repository.pythonEnginePairingOpenUntil,
        );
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
          pairingFrozen: false,
        );
        await widget.store.setPythonEngine(
          enabled: true,
          token: code,
          pairingFrozen: false,
          pairingOpenUntil: repository.pythonEnginePairingOpenUntil,
        );
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPairingOpen(bool open) async {
    final repository = AppScope.of(context).repository;
    setState(() => _busy = true);
    try {
      await saveSetting(context, () async {
        repository.setPythonEnginePairingFrozen(!open);
        await widget.store.setPythonEnginePairingFrozen(
          !open,
          openUntil: repository.pythonEnginePairingOpenUntil,
        );
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revokeDevice(PythonEnginePairedDevice device) async {
    final repository = AppScope.of(context).repository;
    final label = device.name.isEmpty ? tr('已配对设备') : device.name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('撤销这台设备？')),
        content: Text(tr('撤销后「{0}」的长 token 立即失效，要重新解冻配对才能再借力。', [label])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('撤销')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await saveSetting(context, () async {
        // 撤销成功连带冻结短码并落盘，防被撤销设备用短码自动重配。
        if (await repository.revokePythonEngineDevice(device.id)) {
          await widget.store.setPythonEnginePairingFrozen(true);
        }
      });
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('已撤销该设备'))));
      }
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
    final frozen = repository.pythonEnginePairingFrozen;
    final devices = repository.pythonEnginePairedDevices;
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
        if (admin && code.isNotEmpty)
          SwitchTile(
            title: tr('允许新设备配对'),
            subtitle: frozen
                ? tr('配对码已冻结：已配对设备照常借力，新设备填码会被拒绝；要再配一台先打开这里')
                : tr('配对开放中：剩余 {0}，窗口内同网设备填 6 位码可配多台，到期自动冻结', [
                    _pairingRemainingLabel(
                      repository.pythonEnginePairingOpenUntil,
                    ),
                  ]),
            value: !frozen,
            onChanged: _busy ? null : _setPairingOpen,
          ),
        if (admin && code.isNotEmpty)
          SettingsTile(
            title: tr('已配对设备'),
            subtitle: devices.isEmpty
                ? tr('暂无已配对设备，同网 iOS/iPad 填配对码后出现在这里')
                : tr('配对短码只在首次配对时使用，之后凭长 token 调用；可逐台撤销'),
            value: tr('{0} 台', [devices.length]),
          ),
        if (admin)
          for (final device in devices)
            SettingsTile(
              title: device.name.isEmpty
                  ? tr('已配对设备')
                  : device.platform.isEmpty
                  ? device.name
                  : '${device.name} · ${device.platform}',
              subtitle: _deviceSubtitle(device),
              trailing: TextButton(
                onPressed: _busy ? null : () => _revokeDevice(device),
                child: Text(tr('撤销')),
              ),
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

  /// 配对窗口剩余时间 m:ss；无截止（不应发生）按满窗口显示。
  String _pairingRemainingLabel(DateTime? openUntil) {
    var seconds =
        openUntil?.difference(DateTime.now()).inSeconds ??
        pythonEnginePairingWindow.inSeconds;
    if (seconds < 0) seconds = 0;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  String _deviceSubtitle(PythonEnginePairedDevice device) {
    String two(int value) => value.toString().padLeft(2, '0');
    String stamp(DateTime at) =>
        '${at.month}-${at.day} ${two(at.hour)}:${two(at.minute)}';
    final paired = device.pairedAt.millisecondsSinceEpoch == 0
        ? tr('配对时间未知')
        : tr('配对于 {0}', [stamp(device.pairedAt)]);
    final seen = device.lastSeenAt.millisecondsSinceEpoch == 0
        ? ''
        : tr(' · 最近 {0}', [stamp(device.lastSeenAt)]);
    final remote = device.remote.isEmpty
        ? tr('来源未知')
        : tr('来源 {0}', [device.remote]);
    return '$paired$seen · $remote';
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
