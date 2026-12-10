import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../android_spiders.dart';
import '../../app_language.dart';
import '../../catvod_configs.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../runtime_modules.dart';
import '../../source_modules.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import 'module_install.dart';

/// 导入 FongMi/TVBox 配置：粘贴配置地址或 JSON，勾选站点安装。
/// JS 爬虫与 type4 JSON 接口站全端可装；Java（csp_*）/ Python（.py）
/// 爬虫仅安卓可装，非安卓置灰说明跳过；其余类型置灰说明原因。
Future<String?> showCatvodImportDialog(
  BuildContext context,
  AppRepository repository,
  LocalStore store, {
  String initialAddress = '',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _CatvodImportDialog(
      repository: repository,
      store: store,
      initialAddress: initialAddress,
    ),
  );
}

class _CatvodImportDialog extends StatefulWidget {
  const _CatvodImportDialog({
    required this.repository,
    required this.store,
    this.initialAddress = '',
  });

  final AppRepository repository;
  final LocalStore store;
  final String initialAddress;

  @override
  State<_CatvodImportDialog> createState() => _CatvodImportDialogState();
}

class _CatvodImportDialogState extends State<_CatvodImportDialog> {
  final _controller = TextEditingController();
  List<CatvodSite>? _sites;
  final _selected = <String>{};
  var _busy = false;
  var _error = '';
  var _loadedInput = '';

  // 同地址旧配置里、新配置已没有的站点：安装完成后同步移除。
  var _stale = const <SourceModule>[];
  var _history = const <String>[];

  // 批量安装进度：done/total 含成功与失败，current 为正在处理的站名。
  var _installing = false;
  var _installDone = 0;
  var _installTotal = 0;
  var _installSucceeded = 0;
  var _installFailed = 0;
  var _installCurrent = '';
  var _cancelRequested = false;

  @override
  void initState() {
    super.initState();
    _history = widget.store.catvodImportHistory;
    _controller.text = widget.initialAddress.isNotEmpty
        ? widget.initialAddress
        : (_history.isEmpty ? '' : _history.first);
    _controller.addListener(_onInputChanged);
  }

  void _onInputChanged() {
    // 地址改动后旧站点列表失效，允许二次编辑后重新读取。
    if (_sites != null && _controller.text.trim() != _loadedInput) {
      setState(() {
        _sites = null;
        _selected.clear();
        _stale = const [];
        _error = '';
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onInputChanged);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final input = _controller.text.trim();
    if (input.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    await widget.store.addCatvodImportHistory(input);
    if (mounted) {
      setState(() => _history = widget.store.catvodImportHistory);
    }
    try {
      final isUrl = input.startsWith('http://') || input.startsWith('https://');
      final sites = await widget.repository.catvodSites(
        url: isUrl ? input : '',
        text: isUrl ? '' : input,
      );
      // 同配置增删同步：先算出该地址旧站里新配置已没有的，
      // 界面先标记提示，安装完成后再移除；不同配置并存不误删。
      var stale = const <SourceModule>[];
      if (isUrl) {
        try {
          stale = staleCatvodSites(
            installed: await widget.repository.modules(),
            configUrl: input,
            currentSiteIds: {
              for (final site in sites) androidSpiderSiteId(site.key),
            },
          );
        } catch (_) {
          stale = const [];
        }
      }
      if (!mounted) return;
      setState(() {
        _stale = stale;
        _loadedInput = input;
        _sites = sites;
        _selected
          ..clear()
          ..addAll([
            for (final site in sites)
              if (site.supported) site.key,
          ]);
      });
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 点选历史地址填入输入框（地址变化会清掉旧站点列表，可重读）。
  void _pickHistory(String address) {
    _controller.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
  }

  Future<void> _deleteHistory(String address) async {
    await widget.store.removeCatvodImportHistory(address);
    if (mounted) {
      setState(() => _history = widget.store.catvodImportHistory);
    }
  }

  Future<void> _clearHistory() async {
    for (final address in _history) {
      await widget.store.removeCatvodImportHistory(address);
    }
    if (mounted) setState(() => _history = const []);
  }

  Future<void> _loadAndInstallAll() async {
    await _load();
    if (!mounted || _sites == null) return;
    await _install();
  }

  Future<void> _install() async {
    final sites = [
      for (final site in _sites ?? const <CatvodSite>[])
        if (site.supported && _selected.contains(site.key)) site,
    ];
    if (sites.isEmpty || _busy) return;
    // 导入含 jar/Python 站点时自动补装对应引擎模块：没装独立模块
    // 先问一句，装走系统确认；不装也行，内置引擎兜底，站点照常安装。
    // JS 站由 Go 核心引擎运行，不需要补装。
    if (Platform.isAndroid) {
      final needed = <String, String>{
        if (sites.any((site) => site.isJava))
          jarRuntimeModuleId: tr('Java 爬虫引擎'),
        if (sites.any((site) => site.isPython))
          pythonRuntimeModuleId: tr('Python 爬虫引擎'),
      };
      final missing = <String, String>{};
      for (final entry in needed.entries) {
        final status = await RuntimeModules.status(entry.key);
        if (!mounted) return;
        if (status != null && !status.usable) missing[entry.key] = entry.value;
      }
      if (missing.isNotEmpty) {
        final names = missing.values.join(tr('、'));
        final installModule = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(tr('补装爬虫引擎模块？')),
            content: Text(
              tr(
                '这个配置含 {0} 站点。引擎是独立运行时模块，可单独安装更新，装上即可兼容任意 FongMi 接口；现在补装会走系统确认框。不装也可以，内置引擎兜底，站点照常安装。',
                [names],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('用内置引擎继续')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(tr('安装模块')),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (installModule == true) {
          for (final id in missing.keys) {
            try {
              await RuntimeModules.install(id);
            } catch (failure) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(tr('模块补装失败，用内置引擎继续：{0}', [failure]))),
                );
              }
            }
            if (!mounted) return;
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(tr('已提交系统安装，请在系统确认框完成；站点继续安装'))),
            );
          }
        }
      }
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    await widget.store.addCatvodImportHistory(input);
    if (mounted) {
      setState(() => _history = widget.store.catvodImportHistory);
    }
    try {
      final isUrl = input.startsWith('http://') || input.startsWith('https://');
      final sites = await widget.repository.catvodSites(
        url: isUrl ? input : '',
        text: isUrl ? '' : input,
      );
      // 同配置增删同步：先算出该地址旧站里新配置已没有的，
      // 界面先标记提示，安装完成后再移除；不同配置并存不误删。
      var stale = const <SourceModule>[];
      if (isUrl) {
        try {
          stale = staleCatvodSites(
            installed: await widget.repository.modules(),
            configUrl: input,
            currentSiteIds: {
              for (final site in sites) androidSpiderSiteId(site.key),
            },
          );
        } catch (_) {
          stale = const [];
        }
      }
      if (!mounted) return;
      setState(() {
        _stale = stale;
        _loadedInput = input;
        _sites = sites;
        _selected
          ..clear()
          ..addAll([
            for (final site in sites)
              if (site.supported) site.key,
          ]);
      });
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 点选历史地址填入输入框（地址变化会清掉旧站点列表，可重读）。
  void _pickHistory(String address) {
    _controller.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
  }

  Future<void> _deleteHistory(String address) async {
    await widget.store.removeCatvodImportHistory(address);
    if (mounted) {
      setState(() => _history = widget.store.catvodImportHistory);
    }
  }

  Future<void> _clearHistory() async {
    for (final address in _history) {
      await widget.store.removeCatvodImportHistory(address);
    }
    if (mounted) setState(() => _history = const []);
  }

  Future<void> _loadAndInstallAll() async {
    await _load();
    if (!mounted || _sites == null) return;
    await _install();
  }

  Future<void> _install() async {
    final sites = [
      for (final site in _sites ?? const <CatvodSite>[])
        if (site.supported && _selected.contains(site.key)) site,
    ];
    if (sites.isEmpty || _busy) return;
    // 导入含 jar 站点时自动补装 Java 引擎模块：没装独立模块先问一句，
    // 装走系统确认；不装也行，内置引擎兜底，站点照常安装。
    if (Platform.isAndroid && sites.any((site) => site.isJava)) {
      final status = await RuntimeModules.status();
      if (!mounted) return;
      if (status != null && !status.usable) {
        final installModule = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(tr('补装 Java 爬虫引擎模块？')),
            content: Text(
              tr(
                '这个配置含 Java（csp_）爬虫站点。Java 引擎是独立运行时模块，可单独安装更新；现在补装会走系统确认框。不装也可以，内置引擎兜底，站点照常安装。',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(tr('用内置引擎继续')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(tr('安装模块')),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (installModule == true) {
          try {
            await RuntimeModules.install();
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(tr('已提交系统安装，请在系统确认框完成；站点继续安装'))),
              );
            }
          } catch (failure) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(tr('模块补装失败，用内置引擎继续：{0}', [failure]))),
              );
            }
          }
          if (!mounted) return;
        }
      }
    }
    setState(() {
      _busy = true;
      _installing = true;
      _cancelRequested = false;
      _installDone = 0;
      _installTotal = sites.length;
      _installSucceeded = 0;
      _installFailed = 0;
      _installCurrent = '';
      _error = '';
    });
    final failures = <String>[];
    var next = 0;
    // 并发池：125 站串行逐站下载/校验要等很久且看不出进度。
    // 6 路并发（原生校验线程池 4 条，下载可多路），共用 jar 在
    // AndroidSpiderService 内去重只下一份；单站 prepare 90 秒
    // 超时按失败跳过，不拖住整批。失败不中断其余站点。
    Future<void> worker() async {
      while (!_cancelRequested) {
        final index = next++;
        if (index >= sites.length) return;
        final site = sites[index];
        if (mounted) setState(() => _installCurrent = site.name);
        try {
          final module = await widget.repository
              .prepareCatvod(site)
              .timeout(const Duration(seconds: 90));
          await applyModuleInstall(widget.repository, widget.store, module);
          _installSucceeded++;
        } on TimeoutException {
          _installFailed++;
          failures.add('${site.name}：${tr('安装超时，已跳过')}');
        } catch (failure) {
          _installFailed++;
          failures.add('${site.name}：$failure');
        }
        if (mounted) setState(() => _installDone++);
      }
    }

    await Future.wait([
      for (var i = 0; i < 6 && i < sites.length; i++) worker(),
    ]);
    // 增删同步收尾：取消安装不删旧站；正常装完（含个别失败）
    // 移除同配置已消失的旧站，不同配置的站点不受影响。
    var removedStale = 0;
    final staleFailures = <String>[];
    if (!_cancelRequested) {
      for (final stale in _stale) {
        try {
          await widget.repository.uninstallModule(stale.id);
          removedStale++;
        } catch (failure) {
          staleFailures.add('${stale.name}：$failure');
        }
      }
    }
    if (!mounted) return;
    final cancelled = _cancelRequested && _installDone < sites.length;
    final shownFailures = failures.take(5).join(tr('；'));
    final message = [
      tr('已安装 {0} 个站源', [_installSucceeded]),
      if (_installSucceeded > 0) tr('回首页点站源名即可切换'),
      if (removedStale > 0) tr('已移除该配置消失的 {0} 个旧站', [removedStale]),
      if (staleFailures.isNotEmpty)
        tr('{0} 个旧站移除失败：{1}', [
          staleFailures.length,
          staleFailures.take(3).join(tr('；')),
        ]),
      if (cancelled) tr('已取消，剩余 {0} 个未安装', [sites.length - _installDone]),
      if (failures.isNotEmpty)
        tr('{0} 个失败：{1}', [
          failures.length,
          failures.length > 5
              ? '$shownFailures${tr('；等 {0} 个', [failures.length])}'
              : shownFailures,
        ]),
    ].join(tr('，'));
    Navigator.pop(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sites = _sites;
    return AlertDialog(
      title: Text(tr('导入爬虫配置')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text(
                Platform.isAndroid
                    ? tr(
                        '粘贴 FongMi / TVBox 配置地址或配置 JSON，可安装其中的 JS、Java（csp_）、Python 爬虫与 type4 JSON 接口站点，XML 等其他类型会跳过。Java / Python 爬虫是第三方代码，可访问网络与本机文件，仅装信任来源；站点可访问任意公网网站，请只导入你信任的配置。内容源由你自行导入，应用不内置第三方站点。',
                      )
                    : tr(
                        '粘贴 FongMi / TVBox 配置地址或配置 JSON，只安装其中的 JS 爬虫与 type4 JSON 接口站点；Java / Python 爬虫仅安卓支持，本机跳过，XML 等其他类型也会跳过。站点可访问任意公网网站，请只导入你信任的配置；内容源由你自行导入，应用不内置第三方站点。',
                      ),
              ),
              FormTextField(
                controller: _controller,
                autofocus: true,
                multiline: true,
                decoration: InputDecoration(
                  hintText: tr('https://…/config.json 或粘贴 JSON'),
                ),
              ),
              if (_history.isNotEmpty && sites == null) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('历史配置'),
                        style: theme.textTheme.labelLarge,
                      ),
                    ),
                    if (_history.length > 1)
                      FocusRing(
                        radius: 16,
                        child: TextButton(
                          onPressed: _busy ? null : _clearHistory,
                          child: Text(tr('清空')),
                        ),
                      ),
                  ],
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _history.length,
                    itemBuilder: (context, index) {
                      final address = _history[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: FocusRing(
                                radius: 24,
                                child: OutlinedButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _pickHistory(address),
                                  style: OutlinedButton.styleFrom(
                                    alignment: Alignment.centerLeft,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(24),
                                    ),
                                  ),
                                  child: Text(
                                    address,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                            FocusRing(
                              radius: 20,
                              child: IconButton(
                                tooltip: tr('删除'),
                                onPressed: _busy
                                    ? null
                                    : () => _deleteHistory(address),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
              if (_error.isNotEmpty)
                Text(_error, style: TextStyle(color: theme.colorScheme.error)),
              if (_installing) ...[
                LinearProgressIndicator(
                  value: _installTotal == 0
                      ? null
                      : _installDone / _installTotal,
                ),
                Text(
                  tr('正在安装 {0}/{1}（成功 {2}，失败 {3}）{4}', [
                    _installDone,
                    _installTotal,
                    _installSucceeded,
                    _installFailed,
                    _installCurrent.isEmpty ? '' : ' · $_installCurrent',
                  ]),
                  style: theme.textTheme.labelLarge,
                ),
              ],
              if (sites != null) ...[
                if (_stale.isNotEmpty)
                  Text(
                    tr('该配置原有 {0} 个站点新配置已没有，安装后将移除：{1}', [
                      _stale.length,
                      _stale.take(5).map((site) => site.name).join(tr('、')),
                    ]),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                Text(
                  tr('共 {0} 个站点，可安装 {1} 个', [
                    sites.length,
                    sites.where((site) => site.supported).length,
                  ]),
                  style: theme.textTheme.labelLarge,
                ),
                for (final site in sites)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(site.name),
                    subtitle: Text(
                      site.supported
                          ? (site.isJava
                                ? '${tr('Java 爬虫（仅安卓）')} · ${site.api}'
                                : site.isPython
                                ? '${tr('Python 爬虫（仅安卓）')} · ${site.api}'
                                : site.type == 4
                                ? '${tr('type4 JSON 接口')} · ${site.api}'
                                : '${tr('JS 爬虫')} · ${site.api}')
                          : site.reason,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: site.supported && _selected.contains(site.key),
                    onChanged: site.supported && !_busy
                        ? (checked) => setState(() {
                            if (checked == true) {
                              _selected.add(site.key);
                            } else {
                              _selected.remove(site.key);
                            }
                          })
                        : null,
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _installing
                ? () => setState(() => _cancelRequested = true)
                : _busy
                ? null
                : () => Navigator.pop(context),
            child: Text(_installing ? tr('停止安装') : tr('取消')),
          ),
        ),
        if (sites == null) ...[
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: _busy ? null : _load,
              child: Text(_busy ? tr('读取中…') : tr('读取配置')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: _busy ? null : _loadAndInstallAll,
              child: Text(tr('一键安装全部')),
            ),
          ),
        ] else ...[
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: _busy ? null : _load,
              child: Text(_busy && !_installing ? tr('读取中…') : tr('重新读取')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: _busy || _selected.isEmpty ? null : _install,
              child: Text(
                _installing
                    ? tr('安装中 {0}/{1}', [_installDone, _installTotal])
                    : tr('安装所选 {0} 个', [_selected.length]),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
