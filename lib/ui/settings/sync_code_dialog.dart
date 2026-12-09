import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../sync_code.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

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
  late final _service = SyncCodeService(widget.store);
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
    unawaited(_service.stopListening());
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
      ),
    );
    await _service.stopListening();
    await _service.startListening();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final config = widget.store.syncCodeConfig;
    return AlertDialog(
      title: Text(tr('全端同步码')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('无需注册：各设备输入同一同步码，观看记录、追剧与收藏自动双向同步，删除也会同步。')),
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
                const SizedBox(height: 8),
                Text(
                  tr('在其他设备打开「设置 → 备份 → 全端同步码」输入此码。同步码等于钥匙，请勿外传。'),
                  style: theme.textTheme.bodySmall,
                  textAlign: TextAlign.center,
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
                inputFormatters: [LengthLimitingTextInputFormatter(12)],
                decoration: InputDecoration(
                  labelText: tr('输入同步码（如 ABCDE-FGHJK）'),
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
    final code = normalizeSyncCode(_input.text);
    if (code == null) {
      setState(() => _message = tr('同步码格式不对，应为 10 位字母数字'));
      return;
    }
    unawaited(
      _run(() async {
        await _pair(code);
        final result = await _service.syncNow();
        return tr('配对并同步完成：局域网 {0} 台{1}。', [
          result.peers,
          result.relayUsed ? tr('，中继已同步') : '',
        ]);
      }),
    );
  }
}
