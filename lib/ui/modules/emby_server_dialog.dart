import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../emby.dart';
import '../../local_store.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

Future<String?> showEmbyServerDialog(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
) {
  return showDialog<String>(
    context: context,
    builder: (_) => _EmbyServerDialog(repository: repository, store: store),
  );
}

class _EmbyServerDialog extends StatefulWidget {
  const _EmbyServerDialog({required this.repository, required this.store});
  final AppRepository repository;
  final LocalStore store;

  @override
  State<_EmbyServerDialog> createState() => _EmbyServerDialogState();
}

class _EmbyServerDialogState extends State<_EmbyServerDialog> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  List<EmbyServer> _servers = const [];
  var _allowInsecure = false;
  var _busy = false;
  var _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final servers = await widget.repository.embyServers();
      if (mounted) setState(() => _servers = servers);
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  void _edit(EmbyServer server) {
    setState(() {
      _name.text = server.name;
      _address.text = server.baseUrl;
      _username.text = server.username;
      _password.clear();
      _allowInsecure = server.allowInsecure;
      _error = '';
    });
  }

  Future<void> _save({required bool switchNow}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final server = await widget.repository.addEmbyServer(
        name: _name.text,
        address: _address.text,
        username: _username.text,
        password: _password.text,
        allowInsecure: _allowInsecure,
      );
      if (switchNow) await widget.store.setSource(server.id);
      if (!mounted) return;
      Navigator.pop(
        context,
        switchNow
            ? tr('已切换到 {0}', [server.name])
            : tr('{0} 已添加，回首页点站源名即可切换', [server.name]),
      );
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(EmbyServer server) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.repository.removeEmbyServer(server.id);
      await _load();
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _switch(EmbyServer server) async {
    try {
      await widget.store.setSource(server.id);
      if (mounted) Navigator.pop(context, tr('已切换到 {0}', [server.name]));
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(tr('Emby 服务器')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text(tr('添加后会作为站源出现，可浏览媒体库、搜索和播放；播放进度会回写 Emby，外挂字幕自动加载。')),
              if (_servers.isNotEmpty) ...[
                Text(tr('已添加'), style: theme.textTheme.labelLarge),
                for (final server in _servers)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.dns_rounded),
                    title: Text(server.name),
                    subtitle: Text(
                      '${server.baseUrl} · ${server.username}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: tr('切换'),
                          onPressed: _busy ? null : () => _switch(server),
                          icon: const Icon(Icons.swap_horiz_rounded),
                        ),
                        IconButton(
                          tooltip: tr('编辑'),
                          onPressed: _busy ? null : () => _edit(server),
                          icon: const Icon(Icons.edit_rounded),
                        ),
                        IconButton(
                          tooltip: tr('删除'),
                          onPressed: _busy ? null : () => _remove(server),
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                      ],
                    ),
                  ),
                const Divider(),
              ],
              FormTextField(
                controller: _name,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: tr('名称（可选）'),
                  hintText: 'Emby',
                ),
              ),
              FormTextField(
                controller: _address,
                enabled: !_busy,
                autofocus: _servers.isEmpty,
                url: true,
                decoration: InputDecoration(
                  labelText: tr('服务器地址'),
                  hintText: 'http://192.168.1.10:8096',
                ),
              ),
              FormTextField(
                controller: _username,
                enabled: !_busy,
                decoration: InputDecoration(labelText: tr('账号')),
              ),
              FormTextField(
                controller: _password,
                enabled: !_busy,
                obscure: true,
                decoration: InputDecoration(labelText: tr('密码')),
                onSubmitted: (_) => _save(switchNow: true),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('允许不安全的 HTTPS 证书')),
                subtitle: Text(tr('仅在自签名证书的 Emby 服务器上开启')),
                value: _allowInsecure,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _allowInsecure = value == true),
              ),
              if (_error.isNotEmpty)
                Text(_error, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _busy ? null : () => _save(switchNow: false),
            child: Text(tr('添加')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: _busy ? null : () => _save(switchNow: true),
            child: Text(_busy ? tr('连接中…') : tr('添加并切换')),
          ),
        ),
      ],
    );
  }
}
