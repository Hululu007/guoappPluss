import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../sync_code.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../app_scope.dart';
import '../widgets/group_card.dart';
import '../widgets/qr_code_view.dart';

/// 全端免注册同步码：生成码/输入码配对，历史/追剧/收藏双向同步。
Future<void> showSyncCodeDialog(
  BuildContext context, {
  required LocalStore store,
}) => showDialog<void>(
  context: context,
  builder: (_) => _SyncCodeDialog(store: store),
);

class _SyncCodeDialog extends StatefulWidget {
  const _SyncCodeDialog({required this.store});
  final LocalStore store;

  @override
  State<_SyncCodeDialog> createState() => _SyncCodeDialogState();
}

class _SyncCodeDialogState extends State<_SyncCodeDialog> {
  late final _service = SyncCodeService.shared(widget.store);
  final _input = TextEditingController();
  final _relay = TextEditingController();
  var _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _relay.text = widget.store.syncCodeConfig.relayUrl;
    unawaited(_service.startListening());
  }

  @override
  void dispose() {
    _input.dispose();
    _relay.dispose();
    // 自动同步开着时监听由控制器常驻持有，关页面不停——电视零操作靠它；
    // 关着时监听只是本页手动配对的会合点，关页必须停，否则关了自动
    // 同步、同码设备仍能连进来交换记录。
    if (!widget.store.syncCodeConfig.autoSync) {
      unawaited(_service.stopListening());
    }
    super.dispose();
  }

  Future<void> _run(Future<String> Function() task) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final message = await task();
      if (mounted) setState(() => _message = message);
    } catch (failure) {
      if (mounted) setState(() => _message = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pair(String code) async {
    await widget.store.setSyncCodeConfig(
      widget.store.syncCodeConfig.copyWith(
        code: code,
        relayUrl: _relay.text.trim(),
        // 换码/新配对后，旧配对的上次同步与失败不再算数。
        lastSyncAt: 0,
        lastErrorAt: 0,
        lastError: '',
      ),
    );
    await _service.startListening();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final config = widget.store.syncCodeConfig;
    final television = AppScope.of(context).television;
    return AlertDialog(
      title: Text(tr('全端同步码')),
      content: SizedBox(
        width: television ? 640 : 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(
                  '无需注册：各设备输入同一同步码，观看记录、追剧与收藏自动双向同步，删除也会同步。同 Wi-Fi 走局域网直连，不在同一网络走中继。',
                ),
              ),
              const SizedBox(height: 16),
              if (config.paired) ...[
                Text(tr('本机同步码'), style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: glassDarkOf(context)
                        ? V3.glassCard
                        : theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(V3.radiusCard),
                    border: Border.all(
                      color: glassDarkOf(context)
                          ? V3.glassCardBorder
                          : theme.colorScheme.outlineVariant,
                    ),
                  ),
                  child: SelectableText(
                    formatSyncCode(config.code),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 6,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: QrCodeView(
                    data: syncPairingPayload(
                      code: config.code,
                      relayUrl: config.relayUrl,
                    ),
                    size: television ? 240 : 168,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('手机扫码或在其他设备打开「设置 → 备份 → 全端同步码」输入此码。同步码等于钥匙，请勿外传。'),
                  style: theme.textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('自动同步')),
                  subtitle: Text(tr('启动、回前台、记录变更和定时自动同步，电视无需手动操作')),
                  value: config.autoSync,
                  onChanged: _busy
                      ? null
                      : (value) => _run(() async {
                          await widget.store.setSyncCodeConfig(
                            widget.store.syncCodeConfig.copyWith(
                              autoSync: value,
                            ),
                          );
                          // 关自动同步时控制器会停监听；本页还开着，
                          // 重新拉起作手动配对会合点，关页时再停（见 dispose）。
                          if (!value) await _service.startListening();
                          if (mounted) setState(() {});
                          return value ? tr('自动同步已开启') : tr('自动同步已关闭');
                        }),
                ),
                if (config.lastSyncAt > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    tr('上次同步：{0}', [
                      DateTime.fromMillisecondsSinceEpoch(config.lastSyncAt)
                          .toLocal()
                          .toString()
                          .substring(0, 16),
                    ]),
                    style: theme.textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                ],
                if (config.lastError.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    tr('上次同步失败（{0}）：{1}', [
                      DateTime.fromMillisecondsSinceEpoch(config.lastErrorAt)
                          .toLocal()
                          .toString()
                          .substring(0, 16),
                      config.lastError,
                    ]),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
                if (isLegacySyncCode(config.code)) ...[
                  const SizedBox(height: 8),
                  Text(
                    tr('这是旧版 10 位同步码，仍可继续同步；建议点「换一个码」生成 13 位新码，再在其他设备输入新码重新配对，强度更高。'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ] else
                Text(
                  tr('尚未配对：生成一个同步码，或输入其他设备显示的同步码。'),
                  textAlign: TextAlign.center,
                ),
              const SizedBox(height: 16),
              TextField(
                controller: _input,
                autofocus: !config.paired,
                textCapitalization: TextCapitalization.characters,
                textInputAction: TextInputAction.done,
                inputFormatters: [LengthLimitingTextInputFormatter(512)],
                decoration: InputDecoration(
                  labelText: tr('输入同步码（如 ABCDE-FGHJ-KMNP）'),
                ),
                onSubmitted: (_) => _busy ? null : _join(),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _relay,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: tr('中继地址（选填，不在同一 Wi-Fi 时用）'),
                  hintText: 'https://relay.example.com',
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FocusRing(
                    radius: 20,
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              await _pair(generateSyncCode());
                              return tr('已生成同步码，在其他设备输入同一码即可配对。');
                            }),
                      child: Text(tr(config.paired ? '换一个码' : '生成同步码')),
                    ),
                  ),
                  FocusRing(
                    radius: 20,
                    child: OutlinedButton(
                      onPressed: _busy ? null : _join,
                      child: Text(tr('用输入的码配对')),
                    ),
                  ),
                  if (config.paired)
                    FocusRing(
                      radius: 20,
                      child: FilledButton(
                        autofocus: true,
                        onPressed: _busy
                            ? null
                            : () => _run(() async {
                                // 中继地址先落盘再同步。
                                await widget.store.setSyncCodeConfig(
                                  widget.store.syncCodeConfig.copyWith(
                                    relayUrl: _relay.text.trim(),
                                  ),
                                );
                                final result = await _service.syncNow();
                                return tr('同步完成：局域网 {0} 台{1}。', [
                                  result.peers,
                                  result.relayUsed ? tr('，中继已同步') : '',
                                ]);
                              }),
                        child: Text(tr(_busy ? '同步中…' : '立即同步')),
                      ),
                    ),
                  if (config.paired)
                    FocusRing(
                      radius: 20,
                      child: TextButton(
                        onPressed: _busy
                            ? null
                            : () => _run(() async {
                                await _service.stopListening();
                                await widget.store.setSyncCodeConfig(
                                  const SyncCodeConfig(),
                                );
                                _relay.clear();
                                if (mounted) setState(() {});
                                return tr('已解除配对，本机记录保留。');
                              }),
                        child: Text(tr('解除配对')),
                      ),
                    ),
                ],
              ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!, textAlign: TextAlign.center),
              ],
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
      ],
    );
  }

  void _join() {
    final pairing = parseSyncPairing(_input.text);
    if (pairing == null) {
      setState(() => _message = tr('同步码格式不对，应为 13 位字母数字（旧版 10 位也可）'));
      return;
    }
    if (pairing.relayUrl.isNotEmpty) _relay.text = pairing.relayUrl;
    unawaited(
      _run(() async {
        await _pair(pairing.code);
        final result = await _service.syncNow();
        return tr('配对并同步完成：局域网 {0} 台{1}。', [
          result.peers,
          result.relayUsed ? tr('，中继已同步') : '',
        ]);
      }),
    );
  }
}
