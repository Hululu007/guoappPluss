import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../hongguo_sync.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';

/// 设置 › 备份 里的红果账号同步卡：登录入口、同步开关、手动同步、回收站。
class HongguoSyncCard extends StatefulWidget {
  const HongguoSyncCard({super.key, required this.store});

  final LocalStore store;

  @override
  State<HongguoSyncCard> createState() => _HongguoSyncCardState();
}

class _HongguoSyncCardState extends State<HongguoSyncCard> {
  HongguoSyncService? _service;
  var _busy = false;
  var _loaded = false;

  HongguoSyncService get service => _service ??= HongguoSyncService.of(
    widget.store,
    AppScope.of(context).repository,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await service.state.load();
      if (mounted) setState(() => _loaded = true);
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() task) async {
    setState(() => _busy = true);
    try {
      await task();
    } catch (failure) {
      _toast('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _login() async {
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _HongguoLoginDialog(service: service),
    );
    if (done == true && mounted) {
      setState(() {});
      _toast(tr('红果账号已登录，正在首次同步'));
      await _sync();
    }
  }

  Future<void> _sync() => _run(() async {
    final report = await service.syncNow();
    _toast(report.summary);
  });

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('退出红果账号')),
        content: Text(tr('退出后停止与官方同步，本机记录保留。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('退出登录')),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await service.logout();
      if (mounted) setState(() {});
    });
  }

  Future<void> _trash() async {
    await service.state.load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _HongguoTrashDialog(service: service),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final state = _loaded ? service.state : null;
    final loggedIn = state?.loggedIn ?? false;
    final lastSync = state?.lastSyncMs ?? 0;
    final trashCount = state?.trash.length ?? 0;
    return SettingsCard(
      children: [
        SettingsTile(
          title: tr('红果账号同步'),
          subtitle: !store.profile.admin
              ? tr('仅管理员用户可登录红果账号同步')
              : loggedIn
              ? tr('已登录 {0}，观看记录与追剧与官方双向同步（含删除）', [
                  state!.accountName.isEmpty ? tr('红果用户') : state.accountName,
                ])
              : tr('登录官方红果账号后，观看记录与追剧双向同步（含删除）'),
          value: _busy
              ? tr('处理中')
              : loggedIn
              ? (lastSync > 0
                    ? tr('上次同步 {0}', [_timeText(lastSync)])
                    : tr('尚未同步'))
              : null,
          enabled: !_busy && store.profile.admin,
          onTap: loggedIn ? null : _login,
        ),
        if (loggedIn) ...[
          SwitchTile(
            title: tr('自动同步'),
            subtitle: tr('启动、本地记录变化和每 30 分钟自动同步一次'),
            value: store.hongguoSync,
            onChanged: (value) =>
                saveSetting(context, () => store.setHongguoSync(value)),
          ),
          SettingsTile(title: tr('立即同步'), enabled: !_busy, onTap: _sync),
          SettingsTile(
            title: tr('同步回收站'),
            subtitle: tr('同步删除的记录保留 30 天，可恢复'),
            value: trashCount > 0 ? tr('{0} 条', [trashCount]) : null,
            enabled: !_busy,
            onTap: _trash,
          ),
          SettingsTile(title: tr('退出红果账号'), enabled: !_busy, onTap: _logout),
        ],
      ],
    );
  }

  String _timeText(int ms) {
    final time = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
  }
}

/// 直接打开红果登录（扫码/短信），登录成功后做首次同步。
/// 设置页「我的」星座卡的「立即登录」用这个，不再先跳备份页二次点击。
Future<bool> showHongguoLogin(
  BuildContext context,
  HongguoSyncService service,
) async {
  final done = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _HongguoLoginDialog(service: service),
  );
  if (done != true || !context.mounted) return false;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(tr('红果账号已登录，正在首次同步'))));
  try {
    final report = await service.syncNow();
    if (context.mounted) {
      // 顶掉「正在首次同步」再报结果，否则排队等它播完才看到。
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(report.summary)));
    }
  } catch (failure) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$failure')));
    }
  }
  return true;
}

class _HongguoLoginDialog extends StatefulWidget {
  const _HongguoLoginDialog({required this.service});

  final HongguoSyncService service;

  @override
  State<_HongguoLoginDialog> createState() => _HongguoLoginDialogState();
}

class _HongguoLoginDialogState extends State<_HongguoLoginDialog> {
  var _mode = 'qr';
  var _busy = false;
  String _error = '';
  String _qrImage = '';
  String _qrToken = '';
  String _cookies = '';
  Timer? _poll;
  final _mobile = TextEditingController();
  final _code = TextEditingController();
  var _codeSent = false;

  @override
  void initState() {
    super.initState();
    _loadQr();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _mobile.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _loadQr() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final qr = await widget.service.loginQr();
      if (!mounted) return;
      setState(() {
        _qrToken = qr.token;
        _qrImage = qr.image;
        _cookies = qr.cookies;
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          final done = await widget.service.pollQr(_qrToken, _cookies);
          if (done && mounted) {
            _poll?.cancel();
            Navigator.pop(context, true);
          }
        } catch (failure) {
          _poll?.cancel();
          if (mounted) setState(() => _error = '$failure');
        }
      });
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final sent = await widget.service.sendCode(_mobile.text.trim(), _cookies);
      if (!mounted) return;
      setState(() {
        _cookies = sent.cookies;
        _codeSent = true;
      });
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.service.verifyCode(
        _mobile.text.trim(),
        _code.text.trim(),
        _cookies,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qrBytes = _qrBytes(_qrImage);
    return AlertDialog(
      // 横屏/小高度下二维码+表单超高，可滚动而不是溢出遮挡按钮。
      scrollable: true,
      title: Text(tr('登录红果账号')),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'qr', label: Text(tr('扫码登录'))),
                ButtonSegment(value: 'sms', label: Text(tr('短信登录'))),
              ],
              selected: {_mode},
              // 发送/验证进行中不许切模式，避免结果回来时界面已换边。
              onSelectionChanged: _busy
                  ? null
                  : (selected) => setState(() => _mode = selected.first),
            ),
            const SizedBox(height: 16),
            if (_mode == 'qr') ...[
              if (qrBytes != null)
                Image.memory(qrBytes, width: 200, height: 200)
              else
                const SizedBox(
                  width: 200,
                  height: 200,
                  child: Center(child: CircularProgressIndicator()),
                ),
              const SizedBox(height: 8),
              Text(tr('用官方红果 App 扫码确认登录')),
              TextButton(
                onPressed: _busy ? null : _loadQr,
                child: Text(tr('刷新二维码')),
              ),
            ] else ...[
              TextField(
                controller: _mobile,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: tr('手机号')),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _code,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: tr('验证码')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.tonal(
                    onPressed: _busy ? null : _sendCode,
                    child: Text(_codeSent ? tr('重新发送') : tr('发送验证码')),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy || !_codeSent ? null : _verify,
                child: Text(tr('登录')),
              ),
            ],
            if (_error.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                _error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            // 短信发送/验证中取消会让已登录结果被当成未登录丢弃。
            onPressed: _busy && _mode == 'sms'
                ? null
                : () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
      ],
    );
  }

  Uint8List? _qrBytes(String image) {
    if (image.isEmpty) return null;
    try {
      final encoded = image.contains(',')
          ? image.substring(image.indexOf(',') + 1)
          : image;
      return base64Decode(encoded);
    } catch (_) {
      return null;
    }
  }
}

class _HongguoTrashDialog extends StatefulWidget {
  const _HongguoTrashDialog({required this.service});

  final HongguoSyncService service;

  @override
  State<_HongguoTrashDialog> createState() => _HongguoTrashDialogState();
}

class _HongguoTrashDialogState extends State<_HongguoTrashDialog> {
  var _busy = false;

  @override
  Widget build(BuildContext context) {
    final trash = widget.service.state.trash;
    return AlertDialog(
      scrollable: true,
      title: Text(tr('同步回收站')),
      content: SizedBox(
        width: 420,
        child: trash.isEmpty
            ? Text(tr('回收站是空的。同步删除的记录会在这里保留 30 天。'))
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final item in trash)
                      ListTile(
                        title: Text(item.drama.title),
                        subtitle: Text(
                          item.kind == 'history'
                              ? tr('观看记录 · {0}', [
                                  item.origin == 'cloud'
                                      ? tr('官方侧删除')
                                      : tr('本地删除（官方无删除入口，云端仍在）'),
                                ])
                              : tr('追剧 · {0}', [
                                  item.origin == 'cloud'
                                      ? tr('官方侧取消')
                                      : tr('本地取消'),
                                ]),
                        ),
                        trailing: TextButton(
                          onPressed: _busy
                              ? null
                              : () async {
                                  setState(() => _busy = true);
                                  try {
                                    await widget.service.restoreTrash(item);
                                  } finally {
                                    if (mounted) {
                                      setState(() => _busy = false);
                                    }
                                  }
                                },
                          child: Text(tr('恢复')),
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
      ],
    );
  }
}
