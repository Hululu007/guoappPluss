import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path_lib;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../app_permissions.dart';
import '../../app_updater.dart';
import '../../core_bridge.dart';
import '../../lan_module_server.dart';
import '../../link_diagnostics.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../runtime_modules.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import 'lan_transfer_dialog.dart';
import 'link_diagnostics_view.dart';
import '../shell/app_shell.dart';
import 'module_export.dart';
import 'module_bundle.dart';
import 'module_hotload.dart';
import 'module_install.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

class ModulesPage extends StatefulWidget {
  const ModulesPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ModulesPage> createState() => _ModulesPageState();
}

Map<String, String> _missingSources(
  LocalStore store,
  AppRepository repository,
) {
  final records = store.missingSourceRecords();
  final downloads = repository.missingSourceDownloads();
  final sources = {
    ...records.follows.keys,
    ...records.history.keys,
    ...downloads.keys,
  }.toList()..sort();
  String describe(String source) => [
    if (records.follows[source] case final count?) tr('追剧 {0} 部', [count]),
    if (records.history[source] case final count?) tr('观看记录 {0} 条', [count]),
    if (downloads[source] case final count?) tr('下载 {0} 集', [count]),
  ].join(tr('，'));
  return {for (final source in sources) source: describe(source)};
}

/// 运行时页签 = 爬虫引擎（Python/JS 两个）；已安装页签集中管已装的
/// 站源模块（禁用/卸载）。播放引擎（MPV/ExoPlayer）随应用内置、
/// 不单独列；Node/QuickJS 与 JS 引擎重复，BD-J/Thunder 未集成，
/// 都不列占位行。FongMi 接口站点不在这里管：「我的 › 影视配置」
/// 输入接口、启禁站点，与这里的站源模块互不冲突。
List<String> get _tabLabels => [
  tr('运行时'),
  tr('已安装'),
  tr('在线仓库'),
  tr('内置'),
  tr('热加载'),
];

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: _tabLabels.length, vsync: this)
    ..addListener(_tabChanged);
  List<SourceModule>? _modules;
  final _runtimes = <String, RuntimeModuleStatus?>{};
  final _runtimeBusy = <String>{};

  /// 刷新查到的可更新版本（id -> versionName），行内徽标/摘要显示。
  final _runtimeUpdates = <String, String>{};
  bool _runtimeChecking = false;
  bool _runtimeInstallingAll = false;

  /// 一键安装全部时等系统确认结果，逐个装不叠确认框。
  Completer<bool>? _runtimeInstallWaiter;

  /// 本页注册的安装结果回调，销毁时注销，别留死引用抢后续结果。
  void Function(bool success, String message)? _onRuntimeInstallResult;
  String? _error;
  ModuleStore? _index;
  String? _indexError;
  bool _busy = false;
  List<ModuleArchiveFile>? _archives;
  String? _archiveError;
  String _archiveAccess = 'media';
  ModuleDirectories? _directories;
  bool _scanningArchives = false;
  final _archiveSelected = <String>{};
  var _revision = 0;

  /// 第三方在线仓库（spiders_v2.json 索引）：默认公开仓库可删，
  /// 自定义地址持久化。模块逐个装，不换接口、不删已有站点。
  static const _defaultRepos = [
    'https://raw.githubusercontent.com/har01d5/tvbox/master/spiders_v2.json',
    'https://raw.githubusercontent.com/wab201/alist-tvbox-plugins/master/spiders_v2.json',
  ];

  /// 小果格式在线仓库（index.json）：官方 + 个人二开，可切换，
  /// 当前地址持久化并在页签顶部明示。
  static const _indexRepos = <String, String>{
    '官方仓库': 'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json',
    'xg-modules 个人仓库': 'https://raw.githubusercontent.com/1021419217/xg-modules/main/index.json',
  };
  String get _indexUrl =>
      _store.preferences.getString('moduleIndexUrl') ??
      _indexRepos.values.first;

  /// 需登录模块默认过滤隐藏（Jordan：需登录的不要了），
  /// 开关打开才显示，显示时标注「需登录 · 已下线」且不可安装。
  bool get _showLoginModules =>
      _store.preferences.getBool('showLoginModules') ?? false;

  Future<void> _setShowLoginModules(bool value) async {
    await _store.preferences.setBool('showLoginModules', value);
    if (mounted) setState(() {});
  }

  List<CatvodSite>? _repoSites;
  String _repoUrl = '';
  String? _repoError;

  List<String> get _repos {
    final saved = _store.preferences.getStringList('moduleRepos');
    return saved ?? _defaultRepos;
  }

  Future<void> _saveRepos(List<String> repos) =>
      _store.preferences.setStringList('moduleRepos', repos);

  Future<void> _loadRepo(String url) => _run(() async {
    try {
      final sites = await _repository.catvodSites(url: url);
      if (mounted) {
        setState(() {
          _repoSites = sites;
          _repoUrl = url;
          _repoError = null;
        });
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          _repoSites = null;
          _repoUrl = url;
          _repoError = '$failure';
        });
      }
    }
  });

  Future<void> _installRepoSite(CatvodSite site) => _run(() async {
    final module = await _repository
        .prepareCatvod(site)
        .timeout(const Duration(seconds: 90));
    await _install(module);
  });

  Future<void> _addRepo() async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (address == null || address.isEmpty) return;
    final repos = [..._repos];
    if (!repos.contains(address)) {
      repos.add(address);
      await _saveRepos(repos);
    }
    if (mounted) setState(() {});
    await _loadRepo(address);
  }

  final _groupsScope = FocusScopeNode(
    debugLabel: 'modules-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'modules-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in _tabLabels) FocusNode()];
  var _detailFocused = false;

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _canInstall => _store.profile.admin && !_store.locked && !_busy;

  @override
  void initState() {
    super.initState();
    RuntimeModules.onInstallResult = _onRuntimeInstallResult =
        (success, message) {
          final waiter = _runtimeInstallWaiter;
          if (waiter != null && !waiter.isCompleted) waiter.complete(success);
          if (!mounted) return;
          _show(success ? tr('爬虫引擎模块已安装') : tr('模块安装未完成：{0}', [message]));
          _loadRuntimes();
        };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refresh();
      _loadRuntimes();
      _loadIndex();
    });
  }

  @override
  void dispose() {
    if (identical(RuntimeModules.onInstallResult, _onRuntimeInstallResult)) {
      RuntimeModules.onInstallResult = null;
    }
    _tabs.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) setState(() {});
    if (_tabs.index == _tabLabels.length - 1) _scanArchives();
  }

  Future<void> _scanArchives() async {
    if (_scanningArchives) return;
    setState(() => _scanningArchives = true);
    try {
      final access = await moduleArchiveAccess();
      final files = await listModuleArchives();
      ModuleDirectories? directories;
      try {
        directories = await moduleDirectories();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _archiveAccess = access;
        _archives = files;
        _archiveSelected.removeWhere(
          (location) => !files.any((file) => file.location == location),
        );
        _directories = directories ?? _directories;
        _archiveError = null;
      });
    } catch (failure) {
      if (mounted) setState(() => _archiveError = '$failure');
    } finally {
      if (mounted) setState(() => _scanningArchives = false);
    }
  }

  Future<void> _grantArchiveAccess() async {
    await openModuleArchiveAccess();
    // 去系统设置开了全部文件访问，回到软件自动重扫，不用再点一次。
    await AppPermissions.waitForResume();
    if (mounted) await _scanArchives();
  }

  Future<void> _refresh() async {
    try {
      final modules = await _repository.modules();
      if (mounted) {
        setState(() {
          _modules = modules;
          _error = null;
          _revision++;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  Future<void> _loadIndex() async {
    setState(() {
      _index = null;
      _indexError = null;
    });
    try {
      final index = await _repository.moduleIndex(url: _indexUrl);
      if (mounted) setState(() => _index = index);
    } catch (failure) {
      if (mounted) setState(() => _indexError = '$failure');
    }
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<void> _installIndexed(ModuleIndexEntry entry) => _run(
    () async => _install(
      await _repository.prepareModule(
        url: _indexUrl,
        indexed: entry.id,
        bundled: entry.bundled,
      ),
    ),
  );

  Future<void> _install(SourceModule module) async {
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => _ModuleDialog(module: module, install: true),
    );
    if (accepted != true) return;
    final warning = await _applyInstall(module);
    if (!mounted) return;
    // 装完不再弹「立即切换」框打断操作：SnackBar 提示，
    // 想切点动作按钮即可（已是当前站源则不给动作）。
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            [
              warning ?? tr('{0} 已安装', [module.name]),
              if (module.bundled) tr('已替换内置站源，卸载后会恢复随包内置的版本。'),
            ].join('\n'),
          ),
          action: _store.source == module.id
              ? null
              : SnackBarAction(
                  label: tr('立即切换'),
                  onPressed: () async {
                    try {
                      await _store.setSource(module.id);
                      _show(tr('已切换到 {0}', [module.name]));
                    } catch (_) {
                      _show(tr('未能切换站源，请重试'));
                    }
                  },
                ),
        ),
      );
  }

  Future<String?> _applyInstall(SourceModule module) =>
      applyModuleInstall(_repository, _store, module);

  Future<void> _installAll(List<ModuleIndexEntry> entries) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: entries,
        title: tr('安装 {0} 个站源？', [entries.length]),
        message: tr('这些站源会逐个安装并启用。'),
      ),
    );
    if (accepted != true) return;
    final epoch = _store.profileEpoch;
    await _run(
      () async => _show(
        (await installIndexedModules(
          _repository,
          _store,
          entries,
          indexUrl: _indexUrl,
          canContinue: () =>
              _store.profile.admin &&
              !_store.locked &&
              _store.profileEpoch == epoch,
        )).message,
      ),
    );
  }

  Future<void> _installFile() => _run(() async {
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
    } on PlatformException catch (error) {
      if (error.code == 'explorer_not_found') {
        throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
      }
      rethrow;
    }
    if (file == null) return;
    var location = file.path;
    if (location == null) {
      final size = await file.length();
      if (size == null || size > 128 * 1024 * 1024) {
        throw AppFailure(tr('安装包过大或无法读取'));
      }
      location = path_lib.join(
        (await getApplicationCacheDirectory()).path,
        'module-picked.zip',
      );
      await File(location).writeAsBytes(await file.readAsBytes());
    }
    final bytes = await File(location).readAsBytes();
    if (parseModuleBundle(bytes) != null) {
      final count = await installModuleArchiveBytes(
        _repository,
        _store,
        bytes,
        name: path_lib.basename(location),
      );
      _show(tr('已安装 {0} 个模块', [count]));
      return;
    }
    await _install(await _repository.prepareModule(file: location));
  });

  Future<void> _installAddress() async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (address == null || address.isEmpty) return;
    await _run(
      () async => _install(await _repository.prepareModule(url: address)),
    );
  }

  Future<void> _installLan() async {
    final payload = await showLanTransferDialog(context);
    if (payload == null || !mounted) return;
    await _run(() async {
      switch (payload) {
        case LanModuleUrl(:final url):
          await _install(await _repository.prepareModule(url: url));
        case LanModuleFile(:final path):
          try {
            await _install(await _repository.prepareModule(file: path));
          } finally {
            try {
              await File(path).delete();
            } catch (_) {}
          }
      }
    });
  }

  Future<void> _download(ModuleIndexEntry entry) => _run(() async {
    final path = await downloadModuleArchive(
      _repository,
      entry,
      indexUrl: _indexUrl,
    );
    if (!mounted) return;
    await _scanArchives();
    if (!mounted) return;
    await _showArchivePath(tr('已下载 {0}', [entry.name]), path);
  });

  Future<void> _openArchiveDirectory(String directory) async {
    try {
      if (AppUpdater.supported && directory == androidModuleArchivePath) {
        await AppUpdater.openArchiveDirectory();
      } else if (Platform.isWindows) {
        await Process.run('explorer', [directory]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [directory]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [directory]);
      } else {
        throw StateError('unsupported');
      }
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: directory));
      _show(tr('无法打开目录，请按上面路径在文件管理器里找'));
    }
  }

  Future<void> _showArchivePath(String title, String path, {String? note}) {
    final first = path.split('\n').first.trim();
    final directory = path_lib.dirname(first);
    return showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('保存目录'), style: Theme.of(dialog).textTheme.titleSmall),
              const SizedBox(height: 4),
              SelectableText(directory),
              const SizedBox(height: 12),
              Text(tr('文件完整路径'), style: Theme.of(dialog).textTheme.titleSmall),
              const SizedBox(height: 4),
              SelectableText(path),
              const SizedBox(height: 12),
              if (note != null && note.isNotEmpty) ...[
                SelectableText(note),
                const SizedBox(height: 12),
              ],
              Text(
                tr('这个目录就是「热加载」页签扫描的目录：回到热加载页签就能扫到并安装，也可以用「选择本地文件」安装。'),
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: path));
                Navigator.pop(dialog);
                _show(tr('路径已复制'));
              },
              child: Text(tr('复制路径')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () {
                Navigator.pop(dialog);
                _openArchiveDirectory(directory);
              },
              child: Text(tr('打开目录')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('好')),
            ),
          ),
        ],
      ),
    );
  }

  EdgeInsets _listPadding(double width) {
    if (AppScope.of(context).television) {
      final extra = width - 24 - televisionInset - 680;
      return EdgeInsets.fromLTRB(
        24,
        8,
        televisionInset + (extra > 0 ? extra : 0),
        27,
      );
    }
    final side = ((width - 640) / 2).clamp(16.0, double.infinity);
    return EdgeInsets.fromLTRB(side, 8, side, 24);
  }

  Widget _list(List<Widget> children) => LayoutBuilder(
    builder: (_, constraints) => ListView.separated(
      padding: _listPadding(constraints.maxWidth),
      itemCount: children.length,
      itemBuilder: (_, index) => children[index],
      separatorBuilder: (_, _) => const SizedBox(height: 8),
    ),
  );

  Future<void> _compare() async {
    setState(() => _busy = true);
    try {
      final index = await _repository.moduleIndex(url: _indexUrl);
      final modules = await _repository.modules();
      if (!mounted) return;
      setState(() {
        _index = index;
        _modules = modules;
        _indexError = null;
      });
      final latest = <String, ModuleIndexEntry>{};
      for (final entry in index.entries) {
        final current = latest[entry.id];
        if (current == null ||
            isNewerModuleVersion(entry.version, current.version)) {
          latest[entry.id] = entry;
        }
      }
      final local = {for (final module in modules) module.id: module};
      final added = [
        for (final entry in latest.values)
          if (!local.containsKey(entry.id)) entry,
      ];
      final removed = [
        for (final module in modules)
          if (!latest.containsKey(module.id)) module,
      ];
      // 本地内容哈希：和在线索引里的 sha256 对齐，才能看出“同版本但内容不同”。
      final digests = <String, ({String manifest, String code})>{};
      for (final module in modules) {
        final entry = latest[module.id];
        if (entry == null || entry.manifestHash.isEmpty) continue;
        try {
          final code = await _repository.moduleCode(module.id);
          digests[module.id] = (
            manifest: sha256.convert(utf8.encode(code.manifest)).toString(),
            code: sha256.convert(utf8.encode(code.code)).toString(),
          );
        } catch (_) {}
      }
      bool contentDiffers(ModuleIndexEntry entry, SourceModule module) {
        final digest = digests[module.id];
        if (digest == null) return false;
        return (entry.manifestHash.isNotEmpty &&
                digest.manifest != entry.manifestHash) ||
            (entry.codeHash.isNotEmpty && digest.code != entry.codeHash);
      }

      final conflicts = <({SourceModule local, ModuleIndexEntry online})>[
        for (final module in modules)
          if (latest[module.id] case final entry?)
            if (entry.version == module.version &&
                contentDiffers(entry, module))
              (local: module, online: entry),
      ];
      final onlineAhead = <({SourceModule local, ModuleIndexEntry online})>[
        for (final module in modules)
          if (latest[module.id] case final entry?)
            if (isNewerModuleVersion(entry.version, module.version))
              (local: module, online: entry),
      ];
      final localAhead = <({SourceModule local, ModuleIndexEntry online})>[
        for (final module in modules)
          if (latest[module.id] case final entry?)
            if (isNewerModuleVersion(module.version, entry.version))
              (local: module, online: entry),
      ];
      final same =
          modules.length -
          removed.length -
          conflicts.length -
          onlineAhead.length -
          localAhead.length;
      ModuleDirectories? directories;
      try {
        directories = await moduleDirectories();
      } catch (_) {}
      if (directories != null && mounted) {
        setState(() => _directories = directories);
      }
      if (!mounted) return;
      final selection = await showDialog<_CompareSelection>(
        context: context,
        builder: (dialog) => _CompareDialog(
          onlineCount: latest.length,
          localCount: modules.length,
          sameCount: same < 0 ? 0 : same,
          warning: index.warning,
          added: added,
          onlineAhead: onlineAhead,
          conflicts: conflicts,
          localAhead: localAhead,
          removed: removed,
          installedPath: directories?.installedPath ?? '',
          localDigests: {
            for (final entry in digests.entries) entry.key: entry.value.code,
          },
        ),
      );
      if (selection == null) return;
      if (selection.download.isNotEmpty) {
        await _downloadSelection(selection.download);
      }
      if (selection.install.isNotEmpty) {
        await _installMissing(selection.install);
      }
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installMissing(List<ModuleIndexEntry> entries) async {
    if (entries.isEmpty) {
      _show(tr('没有需要安装的模块'));
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: entries,
        title: tr('安装选中的 {0} 个站源？', [entries.length]),
        message: tr('会逐个下载并安装，已安装过的同名站源会被在线版本覆盖。'),
      ),
    );
    if (accepted != true) return;
    final epoch = _store.profileEpoch;
    await _run(
      () async => _show(
        (await installIndexedModules(
          _repository,
          _store,
          entries,
          indexUrl: _indexUrl,
          canContinue: () =>
              _store.profile.admin &&
              !_store.locked &&
              _store.profileEpoch == epoch,
        )).message,
      ),
    );
  }

  /// 勾选执行：在线模块下载成 zip，落到热加载扫描目录。
  Future<void> _downloadSelection(List<ModuleIndexEntry> online) async {
    if (online.isEmpty) {
      _show(tr('没有选中任何模块'));
      return;
    }
    setState(() => _busy = true);
    final saved = <String>[];
    try {
      for (final entry in online) {
        saved.add(
          await downloadModuleArchive(_repository, entry, indexUrl: _indexUrl),
        );
      }
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (saved.isEmpty || !mounted) return;
    await _scanArchives();
    if (!mounted) return;
    await _showArchivePath(
      tr('已下载 {0} 个模块包', [saved.length]),
      saved.join('\n'),
    );
  }

  /// 在线仓库一键下载打包：整仓模块打成一个整包 zip 落热加载目录，
  /// 热加载页签/启动恢复自动拆包安装，换机拷一个文件即可。
  Future<void> _packRepo(List<ModuleIndexEntry> entries) async {
    if (entries.isEmpty) {
      _show(tr('仓库里还没有站点。'));
      return;
    }
    await _run(() async {
      final packages = <String, Uint8List>{};
      final failures = <String>[];
      for (final entry in entries) {
        try {
          final prepared = await _repository.prepareModule(
            url: _indexUrl,
            indexed: entry.id,
            bundled: entry.bundled,
          );
          final bytes = await _repository.modulePackageBytes(prepared.token);
          if (bytes.isEmpty) throw AppFailure(tr('下载到的模块包为空'));
          packages['${prepared.id}-${prepared.version.isEmpty ? 'unknown' : prepared.version}.zip'] =
              Uint8List.fromList(bytes);
        } catch (failure) {
          failures.add('${entry.name}：$failure');
        }
      }
      if (packages.isEmpty) throw AppFailure(failures.join('；'));
      final stamp = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'candy-modules-${stamp.year}${two(stamp.month)}${two(stamp.day)}-${packages.length}.zip';
      final path = await saveModuleArchive(
        buildModuleBundle(packages, source: _indexUrl),
        name,
      );
      await _scanArchives();
      if (!mounted) return;
      await _showArchivePath(
        tr('已打包 {0} 个模块', [packages.length]),
        path,
        note: failures.isEmpty
            ? tr('整包已落热加载目录，热加载页签可一键安装，换机拷此文件即可恢复。')
            : tr('{0} 个失败：{1}', [failures.length, failures.join('；')]),
      );
    });
  }

  /// 已安装一键导出整包：与仓库打包同格式，落热加载目录，
  /// 重装/换机后启动自动恢复或热加载页签手动安装。
  Future<void> _exportInstalled(List<SourceModule> modules) async {
    if (modules.isEmpty) {
      _show(tr('还没有已安装的站源模块，去在线仓库、内置或热加载里装。'));
      return;
    }
    await _run(() async {
      final packages = <String, Uint8List>{};
      final failures = <String>[];
      for (final module in modules) {
        try {
          final code = await _repository.moduleCode(module.id);
          packages['${module.id}-${module.version.isEmpty ? 'unknown' : module.version}.zip'] =
              buildStoreZip({
                'manifest.json': Uint8List.fromList(utf8.encode(code.manifest)),
                'main.js': Uint8List.fromList(utf8.encode(code.code)),
              });
        } catch (failure) {
          failures.add('${module.name}：$failure');
        }
      }
      if (packages.isEmpty) throw AppFailure(failures.join('；'));
      final stamp = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'candy-installed-${stamp.year}${two(stamp.month)}${two(stamp.day)}-${packages.length}.zip';
      final path = await saveModuleArchive(
        buildModuleBundle(packages, source: 'installed'),
        name,
      );
      await _scanArchives();
      if (!mounted) return;
      await _showArchivePath(
        tr('已导出 {0} 个模块', [packages.length]),
        path,
        note: failures.isEmpty
            ? tr('整包已落热加载目录，重装或换机后自动恢复。')
            : tr('{0} 个失败：{1}', [failures.length, failures.join('；')]),
      );
    });
  }

  /// 引擎模块状态全部加载（并行查、一次刷新），
  /// 单个查不到不挡其余显示。
  Future<void> _loadRuntimes() async {
    final statuses = await Future.wait([
      for (final id in runtimeModuleIds) RuntimeModules.status(id),
    ]);
    if (!mounted) return;
    setState(() {
      for (final (index, id) in runtimeModuleIds.indexed) {
        _runtimes[id] = statuses[index];
      }
    });
  }

  Future<void> _runtimeAction(String id, String name, String action) async {
    if (_runtimeBusy.contains(id)) return;
    setState(() => _runtimeBusy.add(id));
    try {
      switch (action) {
        case 'check':
          final result = await RuntimeModules.checkUpdate(id);
          if (!mounted) return;
          _show(
            result['available'] == true
                ? tr('有新版 {0} 模块 {1}，点安装更新', [
                    name,
                    result['versionName'] ?? '',
                  ])
                : tr('{0} 模块已是最新', [name]),
          );
        case 'install':
          _show(tr('正在下载 {0} 模块…', [name]));
          await RuntimeModules.install(id);
          if (mounted) _show(tr('已提交系统安装，请在系统确认框完成'));
        case 'uninstall':
          await RuntimeModules.uninstall(id);
      }
    } catch (failure) {
      if (mounted) _show('$failure');
    } finally {
      if (mounted) setState(() => _runtimeBusy.remove(id));
      await _loadRuntimes();
    }
  }

  String _runtimeName(String id) => switch (id) {
    pythonRuntimeModuleId => tr('Python 爬虫引擎'),
    jarRuntimeModuleId => tr('Java jar 爬虫引擎'),
    _ => tr('JS 爬虫引擎'),
  };

  bool get _runtimeBatchBusy =>
      _runtimeChecking || _runtimeInstallingAll || _runtimeBusy.isNotEmpty;

  /// 刷新模块更新：逐个拉 catalog 比对（加速源自动换源在原生侧），
  /// 结果记到行内徽标；单个失败不中断，汇总报。
  Future<void> _refreshRuntimeUpdates() async {
    if (!Platform.isAndroid || _runtimeBatchBusy) return;
    setState(() => _runtimeChecking = true);
    final updates = <String, String>{};
    var failures = 0;
    try {
      for (final id in runtimeModuleIds) {
        try {
          final result = await RuntimeModules.checkUpdate(id);
          if (result['available'] == true) {
            updates[id] = '${result['versionName'] ?? ''}';
          }
        } catch (_) {
          failures++;
        }
      }
      if (!mounted) return;
      if (failures < runtimeModuleIds.length) {
        setState(() {
          _runtimeUpdates
            ..clear()
            ..addAll(updates);
        });
      }
      await _loadRuntimes();
      if (!mounted) return;
      _show(
        updates.isEmpty
            ? (failures > 0 ? tr('模块更新检查失败，请检查网络后重试') : tr('引擎模块都已是最新'))
            : tr('有 {0} 个引擎模块可更新：{1}', [
                updates.length,
                updates.entries
                    .map((e) => '${_runtimeName(e.key)} ${e.value}')
                    .join(tr('，')),
              ]),
      );
    } finally {
      if (mounted) setState(() => _runtimeChecking = false);
    }
  }

  /// 一键安装全部：未装的装上、已装有新版的更新，逐个下载提交
  /// 系统安装并等确认结果再装下一个（电视盒子不叠确认框）；
  /// 单个失败/取消不中断整批，最后汇总。已是最新则不重复装。
  Future<void> _installAllRuntimes() async {
    if (!Platform.isAndroid || _runtimeBatchBusy) return;
    if (!_store.profile.admin || _store.locked) {
      _show(tr('当前用户无安装权限'));
      return;
    }
    setState(() => _runtimeInstallingAll = true);
    var installed = 0;
    var skipped = 0;
    final failures = <String>[];
    try {
      await _loadRuntimes();
      for (final id in runtimeModuleIds) {
        if (!mounted) return;
        final status = _runtimes[id];
        var needsInstall = status?.usable != true;
        if (!needsInstall) {
          try {
            final result = await RuntimeModules.checkUpdate(id);
            needsInstall = result['available'] == true;
            if (needsInstall && mounted) {
              setState(
                () => _runtimeUpdates[id] = '${result['versionName'] ?? ''}',
              );
            }
          } catch (_) {
            // 查不到更新时已装的保持现状，不误报失败。
          }
        }
        if (!needsInstall) {
          skipped++;
          continue;
        }
        _show(tr('正在下载 {0} 模块…', [_runtimeName(id)]));
        final waiter = Completer<bool>();
        _runtimeInstallWaiter = waiter;
        try {
          await RuntimeModules.install(id);
          if (mounted) _show(tr('已提交系统安装，请在系统确认框完成'));
          final success = await waiter.future.timeout(
            const Duration(minutes: 10),
            onTimeout: () => false,
          );
          if (success) {
            installed++;
            _runtimeUpdates.remove(id);
          } else {
            failures.add(_runtimeName(id));
          }
        } catch (failure) {
          failures.add('${_runtimeName(id)}：$failure');
        } finally {
          if (identical(_runtimeInstallWaiter, waiter)) {
            _runtimeInstallWaiter = null;
          }
        }
        await _loadRuntimes();
      }
      if (!mounted) return;
      _show(
        failures.isEmpty
            ? (installed == 0
                  ? tr('引擎模块都已是最新')
                  : tr('已安装 {0} 个引擎模块，{1} 个已是最新', [installed, skipped]))
            : tr('已安装 {0} 个，失败 {1} 个：{2}', [
                installed,
                failures.length,
                failures.join(tr('；')),
              ]),
      );
    } finally {
      if (mounted) setState(() => _runtimeInstallingAll = false);
      await _loadRuntimes();
    }
  }

  /// 运行时模块：Python/JS/Java jar 三个爬虫引擎，全部列出；
  /// 本平台没有的如实标明，不做假按钮、不列重复/占位引擎。
  /// 每行附带当前有多少已装站点在用这个引擎。
  Widget _runtimeTab() {
    final modules = _modules;
    int count(bool Function(SourceModule) test) =>
        modules?.where(test).length ?? 0;
    final android = Platform.isAndroid;
    // 只列三个真模块：播放引擎随应用内置不单独列，Node/QuickJS
    // 与 JS 引擎重复、BD-J/Thunder 未集成，都不占行。
    final runtimes = <_RuntimeInfo>[
      _RuntimeInfo(
        name: tr('Python 爬虫引擎'),
        icon: Icons.terminal_rounded,
        color: const Color(0xFF0A84FF),
        purpose: tr('运行配置里的 .py 爬虫，新旧版脚本同一引擎'),
        status: android ? _RuntimeStatus.bundled : _RuntimeStatus.notOnPlatform,
        sites: count((m) => m.runtime == 'catvod-python'),
        moduleId: android ? pythonRuntimeModuleId : null,
      ),
      _RuntimeInfo(
        name: tr('JS 爬虫引擎'),
        icon: Icons.javascript_rounded,
        color: const Color(0xFFFFD60A),
        purpose: tr('运行 JS 爬虫与 type4 接口站，全平台内置引擎可用，安卓可另装独立模块'),
        status: _RuntimeStatus.bundled,
        sites: count((m) => m.runtime == 'catvod-js'),
        moduleId: android ? jsRuntimeModuleId : null,
      ),
      _RuntimeInfo(
        name: tr('Java jar 爬虫引擎'),
        icon: Icons.coffee_rounded,
        color: const Color(0xFFFF9F0A),
        purpose: tr('运行配置里的 csp_ Java jar 爬虫，仅安卓可装独立模块'),
        status: android ? _RuntimeStatus.bundled : _RuntimeStatus.notOnPlatform,
        sites: count((m) => m.runtime == 'catvod-java'),
        moduleId: android ? jarRuntimeModuleId : null,
      ),
    ];
    return _list([
      _Note(
        tr(
          '模块是爬虫运行时引擎，Python、JS、Java jar 三个，全部装上即可兼容任意 FongMi 接口。接口与站点在「我的 › 影视配置」里管。',
        ),
      ),
      if (android)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FocusRing(
              radius: 20,
              child: FilledButton.icon(
                onPressed: _runtimeBatchBusy ? null : _installAllRuntimes,
                icon: _runtimeInstallingAll
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_rounded, size: 18),
                label: Text(tr('一键安装全部')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: OutlinedButton.icon(
                onPressed: _runtimeBatchBusy ? null : _refreshRuntimeUpdates,
                icon: _runtimeChecking
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: Text(tr('刷新模块更新')),
              ),
            ),
            if (_runtimeUpdates.isNotEmpty)
              Text(tr('有 {0} 个引擎模块可更新', [_runtimeUpdates.length])),
          ],
        ),
      if (_error case final error?) _Note(error),
      GroupCard(
        children: [
          for (final runtime in runtimes)
            SettingsTile(
              title: runtime.name,
              // 窄行：名称 + 一行小字，状态看右侧徽标，详情点开看。
              subtitle: modules != null && runtime.sites != null
                  ? tr('已装 {0} 个站点在用', [runtime.sites])
                  : runtime.purpose,
              icon: runtime.icon,
              iconColor: runtime.color,
              trailing: runtime.moduleId != null
                  ? _runtimeBadge(runtime.moduleId!)
                  : _runtimeStatusBadge(runtime.status),
              onTap: () => _runtimeDetails(runtime),
            ),
        ],
      ),
    ]);
  }

  String _runtimeSummary(String id) {
    final status = _runtimes[id];
    if (status == null) return tr('模块状态读取中');
    final update = _runtimeUpdates[id];
    if (update != null) {
      return tr('有新版模块 {0}，点一键安装全部更新', [update]);
    }
    if (status.usable) {
      return status.restartRequired
          ? tr('模块 {0} 已更新，重启应用后生效', [status.versionName])
          : tr('独立模块 {0} 运行中', [status.versionName]);
    }
    if (status.installed) return tr('模块已装但不兼容，内置引擎兜底中');
    return tr('未装独立模块，内置引擎兜底中，可单独安装更新');
  }

  Widget _runtimeBadge(String id) {
    if (_runtimeUpdates.containsKey(id)) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.system_update_rounded, size: 20),
          const SizedBox(width: 4),
          Text(tr('有更新')),
        ],
      );
    }
    final status = _runtimes[id];
    if (status != null && status.usable) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_rounded, size: 20),
          const SizedBox(width: 4),
          Text(tr('模块 {0}', [status.versionName])),
        ],
      );
    }
    return Text(tr('内置兜底'));
  }

  Widget _runtimeStatusBadge(_RuntimeStatus status) => switch (status) {
    _RuntimeStatus.bundled => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.check_rounded, size: 20),
        const SizedBox(width: 4),
        Text(tr('已内置')),
      ],
    ),
    _RuntimeStatus.notOnPlatform => Text(tr('本平台未包含')),
  };

  Future<void> _runtimeDetails(_RuntimeInfo runtime) => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(runtime.name),
      content: Text(
        [
          runtime.purpose,
          if (runtime.moduleId != null)
            [
              _runtimeSummary(runtime.moduleId!),
              tr(
                '这是独立运行时模块（单独的安装包），可单独安装、更新、卸载，不用等应用发版；装上即可兼容任意 FongMi 接口，换接口只换站点内容。没装模块时用内置引擎兜底，站点照常可用。安装走系统确认框，模块签名受信任才会被加载。',
              ),
            ].join('\n\n')
          else
            switch (runtime.status) {
              _RuntimeStatus.bundled => tr(
                '已随应用内置，随应用版本一起更新，不能单独下载或卸载。不用的站点请在「我的 › 影视配置」里禁止。',
              ),
              _RuntimeStatus.notOnPlatform => tr(
                '这个引擎只在安卓版包含，本平台的站点请用 JS 爬虫与 type4 接口站。',
              ),
            },
        ].join('\n\n'),
      ),
      actions: [
        if (runtime.moduleId case final moduleId?) ...[
          TextButton(
            onPressed: _runtimeBusy.contains(moduleId)
                ? null
                : () {
                    Navigator.of(dialogContext).pop();
                    _runtimeAction(moduleId, runtime.name, 'check');
                  },
            child: Text(tr('检查更新')),
          ),
          if (_runtimes[moduleId]?.installed == true)
            TextButton(
              onPressed: _runtimeBusy.contains(moduleId)
                  ? null
                  : () {
                      Navigator.of(dialogContext).pop();
                      _runtimeAction(moduleId, runtime.name, 'uninstall');
                    },
              child: Text(tr('卸载模块')),
            ),
          FilledButton(
            onPressed: _runtimeBusy.contains(moduleId)
                ? null
                : () {
                    Navigator.of(dialogContext).pop();
                    _runtimeAction(moduleId, runtime.name, 'install');
                  },
            child: Text(
              _runtimes[moduleId]?.installed == true ? tr('更新模块') : tr('安装模块'),
            ),
          ),
        ] else
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(tr('知道了')),
          ),
      ],
    ),
  );

  /// 已安装：集中列已装站源模块，可禁用/卸载。
  /// FongMi 接口站点（catvod 爬虫）不在这里列，仍在影视配置里管，
  /// 避免单接口模型下两处改同一批站点。
  Widget _installedTab() {
    final modules = _modules;
    final installed = [
      for (final module in modules ?? const <SourceModule>[])
        if (!module.isCatvod) module,
    ];
    final canManage = _store.profile.admin && !_store.locked && !_busy;
    return _list([
      _Note(
        tr(
          '这里集中管理已安装的站源模块：开关禁用后站源从列表隐藏（记录保留），卸载后需重新安装才能用。FongMi 接口的站点在「我的 › 影视配置」里管，不在这里。',
        ),
      ),
      if (installed.isNotEmpty)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.archive_rounded,
              title: tr('一键导出全部'),
              subtitle: tr('已安装 {0} 个模块打成一个整包，落热加载目录，重装换机自动恢复', [
                installed.length,
              ]),
              enabled: canManage,
              onTap: canManage ? () => _exportInstalled(installed) : null,
            ),
          ],
        ),
      if (_error case final error?)
        _Note(error)
      else if (modules == null)
        const _Loading()
      else if (installed.isEmpty)
        _Note(tr('还没有已安装的站源模块，去在线仓库、内置或热加载里装。'))
      else
        for (final module in installed)
          _installedCard(module, canManage: canManage),
    ]);
  }

  Widget _installedCard(SourceModule module, {required bool canManage}) {
    final (icon, iconColor) = _moduleIcon(module.runtime, module.name);
    final enabled = _store.sourceEnabled(module.id);
    return _ModuleCard(
      name: module.name,
      adult: module.adult,
      icon: icon,
      iconColor: iconColor,
      subtitle: module.error.isNotEmpty
          ? tr('校验失败：{0}', [module.error])
          : [
              if (module.version.isNotEmpty) module.version,
              if (module.loginRequired) tr('需登录 · 已下线'),
              if (module.bundled) tr('内置站源'),
              if (_store.source == module.id) tr('当前站源'),
              if (!enabled) tr('已禁用'),
              if (module.description.isNotEmpty) module.description,
            ].join(' · '),
      actions: [
        FocusRing(
          radius: 20,
          child: IconButton.outlined(
            visualDensity: VisualDensity.compact,
            tooltip: tr('卸载'),
            onPressed: canManage ? () => _uninstallInstalled(module) : null,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
          ),
        ),
      ],
      trailing: Switch(
        value: enabled,
        onChanged: canManage && SourceSite.isAvailable(module.id)
            ? (value) => _toggleInstalled(module, value)
            : null,
      ),
    );
  }

  Future<void> _toggleInstalled(SourceModule module, bool value) {
    final repository = _repository;
    return saveSetting(context, () async {
      await _store.setSourceEnabled(module.id, value);
      if (!value && repository.supportsDownloads) {
        await repository.controlDownloads('pauseSource', id: module.id);
      }
      if (mounted) setState(() {});
    });
  }

  Future<void> _uninstallInstalled(SourceModule module) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('卸载 {0}？', [module.name])),
        content: Text(
          [
            tr('卸载后这个站源就不能用了，追剧、观看记录和已下载视频保留，重新安装后恢复显示。'),
            if (module.bundled) tr('这是内置站源，卸载后会恢复随包内置的版本。'),
          ].join('\n'),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('卸载')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    await _run(() async {
      await _repository.uninstallModule(module.id);
      _show(tr('{0} 已卸载', [module.name]));
    });
  }

  Future<void> _switchIndexRepo() async {
    final custom = _store.preferences.getStringList('moduleIndexRepos') ?? [];
    final options = {..._indexRepos, for (final url in custom) url: url};
    final picked = await showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(tr('选择在线仓库')),
        children: [
          for (final entry in options.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, entry.value),
              child: Text(
                entry.value == _indexUrl
                    ? '${entry.key} · ${tr('当前')}'
                    : entry.key,
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, ''),
            child: Text(tr('添加仓库索引地址')),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    var url = picked;
    if (url.isEmpty) {
      final address = await showDialog<String>(
        context: context,
        builder: (_) => const _AddressDialog(),
      );
      if (address == null || address.isEmpty || !mounted) return;
      url = address;
      if (!options.containsValue(url)) {
        await _store.preferences.setStringList('moduleIndexRepos', [
          ...custom,
          url,
        ]);
      }
    }
    await _store.preferences.setString('moduleIndexUrl', url);
    if (mounted) setState(() {});
    await _loadIndex();
  }

  List<Widget> _repoSection(bool enabled) {
    final installed = {for (final module in _modules ?? const []) module.id};
    return [
      ValueListenableBuilder<int>(
        valueListenable: LinkDiagnostics.brokenCount,
        builder: (context, broken, _) => SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.link_rounded,
              title: tr('链接诊断'),
              subtitle: broken > 0
                  ? tr('{0} 条链接已失效，点开看原因与可用镜像', [broken])
                  : tr('检测仓库、模块与影视接口链接，坏链自动试镜像与备用地址'),
              trailing: broken > 0
                  ? Badge(label: Text('$broken'))
                  : const Icon(Icons.chevron_right_rounded),
              onTap: () => openPage<void>(
                context,
                (_) => LinkDiagnosticsPage(
                  store: _store,
                  installed: _modules ?? const [],
                  index: _index?.entries ?? const [],
                ),
              ),
            ),
          ],
        ),
      ),
      _Note(
        tr('第三方在线仓库（公开索引，来源自负）：点仓库列模块，逐个安装/更新，不影响已有站点。加密模块需服务端解密，客户端会明确报错。'),
      ),
      GroupCard(
        children: [
          for (final repo in _repos)
            SettingsTile(
              icon: Icons.cloud_download_rounded,
              title: repo.split('/').reversed.skip(1).firstOrNull ?? repo,
              subtitle: repo,
              enabled: enabled,
              onTap: enabled ? () => _loadRepo(repo) : null,
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                onPressed: enabled
                    ? () async {
                        await _saveRepos([
                          for (final r in _repos)
                            if (r != repo) r,
                        ]);
                        if (mounted) setState(() {});
                      }
                    : null,
              ),
            ),
          SettingsTile(
            icon: Icons.add_link_rounded,
            title: tr('添加仓库索引地址'),
            subtitle: tr('spiders_v2.json 或 FongMi 接口地址'),
            enabled: enabled,
            onTap: enabled ? _addRepo : null,
          ),
        ],
      ),
      if (_repoError case final error?) _Note(error),
      if (_repoSites case final sites?) ...[
        _Note(
          [
            tr('仓库 {0}：{1} 个模块', [
              _repoUrl,
              sites
                  .where((s) => _showLoginModules || !isLoginModuleId(s.key))
                  .length,
            ]),
            // 需登录的被过滤时明说个数，开关在下方「显示需登录模块」，
            // 免得仓库看起来是空的、找不到入口。
            if (!_showLoginModules &&
                sites.any((s) => isLoginModuleId(s.key)))
              tr('{0} 个需登录模块已隐藏', [
                sites.where((s) => isLoginModuleId(s.key)).length,
              ]),
          ].join(tr('，')),
        ),
        for (final site in sites)
          if (_showLoginModules || !isLoginModuleId(site.key))
            GroupCard(
              children: [
                SettingsTile(
                  icon: Icons.extension_rounded,
                  title: site.name,
                  subtitle: isLoginModuleId(site.key)
                      ? '${site.api} · ${tr('需登录 · 已下线')}'
                      : site.supported
                      ? site.api
                      : '${site.api} · ${site.reason}',
                  // 需登录模块与在线仓库一致：只显示、不可安装。
                  enabled:
                      enabled && site.supported && !isLoginModuleId(site.key),
                  trailing: Text(
                    isLoginModuleId(site.key)
                        ? tr('不可安装')
                        : installed.contains(site.key) ||
                              installed.any((id) => id.contains(site.key))
                        ? tr('更新')
                        : tr('安装'),
                  ),
                  onTap:
                      enabled && site.supported && !isLoginModuleId(site.key)
                      ? () => _installRepoSite(site)
                      : null,
                ),
              ],
            ),
      ],
    ];
  }

  Widget _catalogTab({required bool bundled}) {
    final enabled = _canInstall;
    final installed = {for (final module in _modules ?? const []) module.id};
    final missing = _missingSources(_store, _repository);
    final warning = bundled ? '' : _index?.warning ?? '';
    final listed = [
      for (final entry in _index?.entries ?? const <ModuleIndexEntry>[])
        if (entry.bundled == bundled) entry,
    ];
    final installedVersions = {
      for (final module in _modules ?? const <SourceModule>[])
        module.id: module.version,
    };
    // 第三方仓库的需登录模块也计入：否则索引里没有需登录模块时
    // 开关不出现，仓库里被过滤的模块无处打开。
    final loginHidden =
        listed.where((e) => e.loginRequired).length +
        (bundled
            ? 0
            : (_repoSites ?? const [])
                  .where((s) => isLoginModuleId(s.key))
                  .length);
    final visible = _showLoginModules
        ? listed
        : listed.where((e) => !e.loginRequired).toList();
    final entries = [...visible]
      ..sort(
        (a, b) => (missing.containsKey(a.id) ? 0 : 1).compareTo(
          missing.containsKey(b.id) ? 0 : 1,
        ),
      );
    return _list([
      if (!bundled) ...[
        GroupCard(
          children: [
            SettingsTile(
              icon: Icons.storefront_rounded,
              title: tr('当前在线仓库'),
              subtitle: _indexUrl,
              enabled: enabled,
              onTap: enabled ? _switchIndexRepo : null,
              trailing: Text(tr('切换')),
            ),
          ],
        ),
        ..._repoSection(enabled),
      ],
      if (loginHidden > 0)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.lock_outline_rounded,
              title: tr('显示需登录模块'),
              subtitle: _showLoginModules
                  ? tr('{0} 个需登录模块已显示，标注已下线、不可安装', [loginHidden])
                  : tr('{0} 个需登录模块已隐藏', [loginHidden]),
              onTap: () => _setShowLoginModules(!_showLoginModules),
              trailing: Switch(
                value: _showLoginModules,
                onChanged: _setShowLoginModules,
              ),
            ),
          ],
        ),
      if (warning.isNotEmpty) _Note(warning),
      // 批量安装/打包不带需登录模块：单卡标了不可安装，
      // 打开显示开关后也不能从批量入口绕过去装上。
      if (!bundled && entries.any((e) => !e.loginRequired))
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.download_rounded,
              title: tr('安装全部站源'),
              subtitle: tr('在线仓库共 {0} 个，已装 {1} 个', [
                entries.where((e) => !e.loginRequired).length,
                entries
                    .where((e) => !e.loginRequired && installed.contains(e.id))
                    .length,
              ]),
              enabled: enabled,
              onTap: enabled
                  ? () => _installAll([
                      for (final e in entries)
                        if (!e.loginRequired) e,
                    ])
                  : null,
            ),
            SettingsTile(
              icon: Icons.archive_rounded,
              title: tr('一键下载打包'),
              subtitle: tr('整仓 {0} 个模块打成一个整包落热加载目录，换机拷一个文件恢复', [
                entries.where((e) => !e.loginRequired).length,
              ]),
              enabled: enabled,
              onTap: enabled
                  ? () => _packRepo([
                      for (final e in entries)
                        if (!e.loginRequired) e,
                    ])
                  : null,
            ),
          ],
        ),
      if (_indexError ?? _error case final error?)
        _Note(error)
      else if (_index == null || _modules == null)
        const _Loading()
      else if (listed.isEmpty && warning.isEmpty)
        _Note(bundled ? tr('这个安装包没有内置站点。') : tr('仓库里还没有站点。'))
      else if (entries.isEmpty && listed.isNotEmpty)
        _Note(tr('这里的模块都需登录，已隐藏；打开上面的开关可查看。'))
      else
        for (final entry in entries)
          _IndexCard(
            entry: entry,
            records: missing[entry.id],
            installedVersion: installedVersions[entry.id],
            onInstall: enabled ? () => _installIndexed(entry) : null,
            onDownload: enabled ? () => _download(entry) : null,
          ),
    ]);
  }

  /// 热加载：.zip 站源包扫描安装，本地文件/下载地址/局域网也在此。
  Widget _hotLoadTab() {
    final enabled = _canInstall;
    final files = _archives;
    final installed = {for (final module in _modules ?? const []) module.id};
    final directories = _directories;
    final installedCount = _modules?.length;
    return _list([
      _Note(
        tr(
          '这里只扫描下面这一个 .zip 模块包目录：把包放进去，进这个页签会自动扫描，可单个安装，也可全选装。已安装的站点在应用内部目录里（不是 zip），不会出现在这里。',
        ),
      ),
      GroupCard(
        children: [
          SettingsTile(
            icon: Icons.folder_open_rounded,
            title: tr('选择本地文件'),
            subtitle: tr('安装 .zip 站源包'),
            enabled: enabled,
            onTap: enabled ? _installFile : null,
          ),
          SettingsTile(
            icon: Icons.link_rounded,
            title: tr('输入下载地址'),
            subtitle: tr('从地址下载 .zip 站源包安装'),
            enabled: enabled,
            onTap: enabled ? _installAddress : null,
          ),
          SettingsTile(
            icon: Icons.wifi_rounded,
            title: tr('局域网传输安装'),
            subtitle: tr('同一局域网下扫码发送地址或上传 .zip 安装包'),
            enabled: enabled,
            onTap: enabled ? _installLan : null,
          ),
        ],
      ),
      if (Platform.isAndroid && _archiveAccess != 'path')
        GroupCard(
          children: [
            SettingsTile(
              icon: Icons.folder_open_rounded,
              title: tr('开启文件访问'),
              subtitle: _archiveAccess == 'unsupported'
                  ? tr('当前系统读不到外部放入的文件，请用「手动 - 选择本地文件」安装')
                  : tr('要读取自己放进下载目录的模块包，需要授予「所有文件访问」，仅用于这个目录'),
              enabled: _archiveAccess != 'unsupported',
              onTap: _archiveAccess == 'unsupported'
                  ? null
                  : _grantArchiveAccess,
            ),
          ],
        ),
      SettingsCard(
        children: [
          SettingsTile(
            icon: Icons.refresh_rounded,
            title: tr('扫描目录'),
            subtitle: _scanningArchives
                ? tr('正在读取…')
                : files == null
                ? tr('还没扫描')
                : tr('发现 {0} 个模块包', [files.length]),
            onTap: _scanningArchives ? null : _scanArchives,
          ),
          SettingsTile(
            icon: Icons.folder_open_rounded,
            title: Platform.isAndroid
                ? tr('默认扫描目录（点按复制完整路径）')
                : tr('热加载扫描目录（点按复制完整路径）'),
            // 只保留这一个地址，完整显示、整行点按即复制。
            subtitle:
                directories?.archivePath ??
                (Platform.isAndroid ? androidModuleArchivePath : tr('正在读取…')),
            onTap: directories == null && !Platform.isAndroid
                ? null
                : () => _copyPath(
                    directories?.archivePath ?? androidModuleArchivePath,
                  ),
          ),
        ],
      ),
      if (_archiveError case final error?) _Note(error),
      if (files != null && files.isEmpty)
        _Note(
          installedCount == null || installedCount == 0
              ? tr('扫描目录里还没有 .zip 模块包。')
              : tr('扫描目录里还没有 .zip 模块包。已安装的 {0} 个站点在应用内部目录，不在这里，所以扫不到。', [
                  installedCount,
                ]),
        )
      else if (files != null) ...[
        _archiveToolbar(files, enabled),
        SettingsCard(
          children: [
            for (final file in files)
              SettingsTile(
                title: file.name,
                subtitle: [
                  file.sizeLabel,
                  if (file.modifiedLabel.isNotEmpty) file.modifiedLabel,
                  if (installed.contains(_archiveId(file))) tr('已安装，会覆盖更新'),
                ].join(' · '),
                enabled: enabled,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.system_update_alt_rounded),
                      tooltip: tr('安装'),
                      onPressed: enabled ? () => _installArchive(file) : null,
                    ),
                    Checkbox(
                      value: _archiveSelected.contains(file.location),
                      onChanged: enabled
                          ? (value) => setState(() {
                              if (value == true) {
                                _archiveSelected.add(file.location);
                              } else {
                                _archiveSelected.remove(file.location);
                              }
                            })
                          : null,
                    ),
                  ],
                ),
                onTap: enabled
                    ? () => setState(() {
                        if (!_archiveSelected.remove(file.location)) {
                          _archiveSelected.add(file.location);
                        }
                      })
                    : null,
              ),
          ],
        ),
      ],
    ]);
  }

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    _show(tr('路径已复制：{0}', [path]));
  }

  List<ModuleArchiveFile> _selectedArchives(List<ModuleArchiveFile> files) => [
    for (final file in files)
      if (_archiveSelected.contains(file.location)) file,
  ];

  Widget _archiveToolbar(List<ModuleArchiveFile> files, bool enabled) {
    final selected = _selectedArchives(files);
    final allSelected = files.isNotEmpty && selected.length == files.length;
    Widget button(IconData icon, String label, VoidCallback? onPressed) =>
        FocusRing(
          radius: 20,
          child: OutlinedButton.icon(
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          button(
            allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
            allSelected ? tr('取消全选') : tr('全选'),
            enabled
                ? () => setState(() {
                    if (allSelected) {
                      _archiveSelected.clear();
                    } else {
                      _archiveSelected.addAll(files.map((f) => f.location));
                    }
                  })
                : null,
          ),
          Text(tr('已选 {0} 个', [selected.length])),
          button(
            Icons.system_update_alt_rounded,
            tr('安装所选'),
            enabled && selected.isNotEmpty
                ? () => _installArchives(selected)
                : null,
          ),
          button(
            Icons.delete_outline_rounded,
            tr('删除所选'),
            enabled && selected.isNotEmpty
                ? () => _deleteArchives(selected)
                : null,
          ),
        ],
      ),
    );
  }

  Future<void> _deleteArchives(List<ModuleArchiveFile> files) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('删除这 {0} 个模块包？', [files.length])),
        content: Text(
          tr('只删除目录里的 .zip 文件，已安装的模块不受影响。\n{0}', [
            files.map((file) => file.name).join('\n'),
          ]),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('删除')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    await _run(() async {
      var deleted = 0;
      final failures = <String>[];
      for (final file in files) {
        try {
          await deleteModuleArchive(file);
          deleted++;
          _archiveSelected.remove(file.location);
        } catch (failure) {
          failures.add(tr('{0}：{1}', [file.name, failure]));
        }
      }
      _show(
        [
          tr('已删除 {0} 个模块包', [deleted]),
          if (failures.isNotEmpty)
            tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
        ].join(tr('，')),
      );
      await _scanArchives();
    });
  }

  String _archiveId(ModuleArchiveFile file) {
    final base = file.name.toLowerCase().endsWith('.zip')
        ? file.name.substring(0, file.name.length - 4)
        : file.name;
    final dash = base.lastIndexOf('-');
    return dash > 0 ? base.substring(0, dash) : base;
  }

  Future<void> _installArchive(ModuleArchiveFile file) => _run(() async {
    final bytes = await readModuleArchiveBytes(file);
    if (parseModuleBundle(bytes) != null) {
      final count = await installModuleArchiveBytes(
        _repository,
        _store,
        bytes,
        name: file.name,
      );
      _show(tr('已安装 {0} 个模块', [count]));
      await _scanArchives();
      return;
    }
    final module = await _prepareArchive(file);
    await _install(module);
  });

  Future<SourceModule> _prepareArchive(ModuleArchiveFile file) async {
    final bytes = await readModuleArchiveBytes(file);
    if (bytes.length > 8 * 1024 * 1024) {
      throw AppFailure(tr('模块包超过 8MB，已跳过'));
    }
    final temp = File(
      path_lib.join(
        (await getApplicationCacheDirectory()).path,
        'hotload-${file.name}',
      ),
    );
    await temp.writeAsBytes(bytes, flush: true);
    try {
      return await _repository.prepareModule(file: temp.path);
    } finally {
      try {
        await temp.delete();
      } catch (_) {}
    }
  }

  Future<void> _installArchives(List<ModuleArchiveFile> files) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('安装这 {0} 个模块包？', [files.length])),
        content: Text(tr('会逐个校验并安装，同名模块被覆盖；装完自动启用。')),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('安装')),
            ),
          ),
        ],
      ),
    );
    if (accepted != true) return;
    final epoch = _store.profileEpoch;
    await _run(() async {
      var succeeded = 0;
      final failures = <String>[];
      final notices = <String>[];
      for (final file in files) {
        if (_store.locked || _store.profileEpoch != epoch) break;
        try {
          final bytes = await readModuleArchiveBytes(file);
          if (parseModuleBundle(bytes) != null) {
            succeeded += await installModuleArchiveBytes(
              _repository,
              _store,
              bytes,
              name: file.name,
              canContinue: () => !_store.locked && _store.profileEpoch == epoch,
            );
            continue;
          }
          final warning = await applyModuleInstall(
            _repository,
            _store,
            await _prepareArchive(file),
          );
          succeeded++;
          if (warning != null) notices.add(warning);
        } catch (failure) {
          failures.add(tr('{0}：{1}', [file.name, failure]));
        }
      }
      _show(
        [
          tr('已安装 {0} 个模块', [succeeded]),
          if (failures.isNotEmpty)
            tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
          ...notices,
        ].join(tr('，')),
      );
      await _scanArchives();
    });
  }

  Widget _compareButton() => BarButton(
    icon: Icons.compare_arrows_rounded,
    tooltip: tr('对比在线与本地'),
    onPressed: _busy ? null : _compare,
  );

  // 热加载页签内已有「扫描目录」行（同为重新扫描），顶部只给在线仓库刷新。
  Widget? _refreshButton() => switch (_tabs.index) {
    2 => BarButton(
      icon: Icons.refresh_rounded,
      tooltip: tr('刷新'),
      onPressed: _index == null && _indexError == null ? null : _loadIndex,
    ),
    _ => null,
  };

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      unselectedLabelStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      tabs: [for (final label in _tabLabels) Tab(text: label)],
    ),
  );

  Widget _body() => Column(
    children: [
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [
            _runtimeTab(),
            _installedTab(),
            _catalogTab(bundled: false),
            _catalogTab(bundled: true),
            _hotLoadTab(),
          ],
        ),
      ),
    ],
  );

  Widget _content() => switch (_tabs.index) {
    0 => _runtimeTab(),
    1 => _installedTab(),
    2 => _catalogTab(bundled: false),
    3 => _catalogTab(bundled: true),
    _ => _hotLoadTab(),
  };

  void _select(int index) => _tabs.index = index;

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(context)
        .findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_tabs.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                tr('模块'),
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in _tabLabels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == _tabs.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == _tabs.index,
                    onTap: () => _select(index),
                    onFocus: () => _select(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _tabLabels[_tabs.index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              _compareButton(),
              ?_refreshButton(),
            ],
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: KeyedSubtree(key: ValueKey(_tabs.index), child: _content()),
      ),
    ],
  );

  Widget _television() => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) revealFocus(_groupFocus[_tabs.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) => AppScope.of(context).television
        ? _television()
        : Scaffold(
            appBar: AppBar(
              title: Text(tr('模块')),
              actions: [
                _compareButton(),
                ?_refreshButton(),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(),
              ),
            ),
            body: _body(),
          ),
  );
}

enum _RuntimeStatus { bundled, notOnPlatform }

class _RuntimeInfo {
  const _RuntimeInfo({
    required this.name,
    required this.icon,
    required this.color,
    required this.purpose,
    required this.status,
    this.sites,
    this.moduleId,
  });
  final String name;
  final IconData icon;
  final Color color;
  final String purpose;
  final _RuntimeStatus status;

  /// 当前有多少已装站点在用这个引擎；与站点无关的引擎为 null。
  final int? sites;

  /// 独立运行时模块 id（python/js）：可单独安装/更新/卸载，
  /// 未装时宿主内置引擎兜底；null 为纯内置引擎。
  final String? moduleId;
}

/// 模块窄行：一行一条——左侧图标、名称（+一行小字状态），
/// 右侧状态/操作。版本、标识、完整描述在点开的详情里，不占行高。
class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.name,
    required this.adult,
    required this.icon,
    required this.iconColor,
    this.subtitle,
    this.subtitleColor,
    this.trailing,
    this.actions = const [],
    this.onTap,
  });
  final String name;
  final bool adult;
  final IconData icon;
  final Color iconColor;
  final String? subtitle;
  final Color? subtitleColor;
  final Widget? trailing;

  /// 右侧紧凑操作（图标按钮等），排在状态控件之前。
  final List<Widget> actions;
  final VoidCallback? onTap;

  void _reveal(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: Row(
        children: [
          SettingsIconBadge(icon: icon, color: iconColor),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                DefaultTextStyle.merge(
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                  child: _ModuleTitle(name, adult: adult),
                ),
                if (subtitle case final subtitle? when subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color:
                          subtitleColor ?? theme.colorScheme.onSurfaceVariant,
                      height: 1.3,
                    ),
                  ),
              ],
            ),
          ),
          ...actions,
          ?trailing,
        ],
      ),
    );
    final tap = onTap;
    final content = television
        ? (tap == null
              ? row
              : TileFocus(
                  builder: (focusNode) =>
                      InkWell(focusNode: focusNode, onTap: tap, child: row),
                ))
        : InkWell(onTap: tap, child: row);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused && television) _reveal(context);
      },
      child: GroupCard(children: [content]),
    );
  }
}

/// 按运行时给模块行配图标/色，与运行时页签同一口径。
(IconData, Color) _moduleIcon(String runtime, String name) => switch (runtime) {
  'catvod-python' => (Icons.terminal_rounded, const Color(0xFF0A84FF)),
  'catvod-js' => (Icons.javascript_rounded, const Color(0xFFFFD60A)),
  _ => (settingsIconFor(name), settingsIconColor(name)),
};

ButtonStyle _cardButton(ColorScheme colors, {bool primary = false}) =>
    FilledButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: primary ? colors.primaryContainer : null,
      foregroundColor: primary ? colors.onPrimaryContainer : null,
    );

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
    this.onDownload,
    this.installedVersion,
  });
  final ModuleIndexEntry entry;
  final String? records;
  final String? installedVersion;
  final VoidCallback? onInstall;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, iconColor) = _moduleIcon('', entry.name);
    return _ModuleCard(
      name: entry.name,
      adult: entry.adult,
      icon: icon,
      iconColor: iconColor,
      subtitle: entry.loginRequired
          ? tr('需登录 · 已下线')
          : records != null
          ? tr('待恢复：{0}', [records])
          : [
              if (entry.version.isNotEmpty) entry.version,
              if (entry.description.isNotEmpty) entry.description,
            ].join(' · '),
      subtitleColor: entry.loginRequired
          ? colors.error
          : records != null
          ? colors.primary
          : null,
      trailing: FocusRing(
        radius: 20,
        child: FilledButton.tonalIcon(
          style: _cardButton(colors, primary: true),
          onPressed: entry.loginRequired ? null : onInstall,
          icon: const Icon(Icons.download_rounded),
          label: Text(
            entry.loginRequired
                ? tr('需登录')
                : installedVersion == null
                ? tr('安装')
                : isNewerModuleVersion(entry.version, installedVersion!)
                ? tr('更新')
                : tr('重装'),
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: IconButton.outlined(
            visualDensity: VisualDensity.compact,
            tooltip: tr('下载到本地'),
            onPressed: entry.loginRequired ? null : onDownload,
            icon: const Icon(Icons.save_alt_rounded, size: 18),
          ),
        ),
      ],
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(this.text, {required this.adult});
  final String text;
  final bool adult;

  @override
  Widget build(BuildContext context) {
    if (!adult) {
      return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      spacing: 8,
      children: [
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: colors.errorContainer,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            tr('限制级'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onErrorContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

List<(String, String, int, bool, bool)> _moduleFacts(
  SourceModule module, {
  required bool install,
}) {
  final version = module.version.isEmpty ? tr('未标注') : module.version;
  final dynamicHosts = module.dynamicHosts;
  return [
    (
      tr('版本'),
      install && module.installed
          ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
          : version,
      1,
      false,
      false,
    ),
    (tr('标识'), module.id, 1, false, false),
    (tr('内容分级'), module.adult ? tr('限制级') : tr('非限制级'), 1, false, false),
    (
      tr('可访问的域名'),
      module.hosts.isEmpty ? tr('无') : module.hosts.join('\n'),
      1,
      false,
      true,
    ),
    if (dynamicHosts != null)
      (
        tr('动态域名'),
        describeDynamicHostPolicy(module),
        3,
        isDynamicHostWarning(module),
        false,
      ),
    if (!install && dynamicHosts != null)
      (
        tr('当前动态域名'),
        dynamicHosts.active.isEmpty
            ? tr('尚未获取')
            : dynamicHosts.active.join('\n'),
        1,
        false,
        true,
      ),
    (
      tr('提供的功能'),
      [
        tr('目录、详情和播放'),
        for (final name in module.capabilities)
          moduleCapabilityNames[name] ?? name,
      ].join(tr('、')),
      2,
      false,
      false,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body, {this.warning = false});
  final String title;
  final String body;
  final bool warning;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(
          body,
          style: warning
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
      ],
    ),
  );
}

class _ModuleDetails extends StatelessWidget {
  const _ModuleDetails({
    required this.module,
    required this.install,
    this.notes = const [],
  });
  final SourceModule module;
  final bool install;
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final label = theme.textTheme.labelLarge;
    final facts = _moduleFacts(module, install: install);
    final content = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: television ? 4 : 0,
        children: [
          if (install && module.bundled)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                tr('这是内置站源的新版本：安装会替换内置版本，卸载后会恢复随包内置的那一份。'),
                style: TextStyle(color: theme.colorScheme.primary),
              ),
            ),
          if (module.isCatvod)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                module.isAndroidSpider
                    ? tr('这是 FongMi Python 爬虫（仅安卓）：第三方代码可访问网络与本机文件，仅装信任来源。')
                    : tr('这是 FongMi JS 爬虫：它可访问任意公网网站（内网与本地地址已禁止），请只安装你信任的来源。'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ...notes,
          if (module.description.isNotEmpty)
            television
                ? _FoldedText(module.description, maxLines: 3)
                : Text(module.description),
          if (television)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Table(
                columnWidths: const {0: IntrinsicColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  for (final (title, body, lines, warning, list) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: DefaultTextStyle.merge(
                            style: warning
                                ? TextStyle(color: theme.colorScheme.error)
                                : null,
                            child: _FoldedText(
                              body,
                              maxLines: lines,
                              list: list && body.contains('\n'),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _, warning, _) in facts)
              _ModuleFact(title, body, warning: warning),
        ],
      ),
    );
    return television ? SizedBox(width: 600, child: content) : content;
  }
}

class _FoldedText extends StatelessWidget {
  const _FoldedText(this.text, {required this.maxLines, this.list = false});
  final String text;
  final int maxLines;
  final bool list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final items = list ? text.split('\n') : [text];
      final shown = items.first;
      final suffix = items.length > 1 ? ' +${items.length - 1}' : null;
      final painter = TextPainter(
        text: TextSpan(text: shown, style: DefaultTextStyle.of(context).style),
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: constraints.maxWidth);
      final folded = suffix != null || painter.didExceedMaxLines;
      painter.dispose();
      final label = Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
      final content = suffix == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                Text(suffix),
              ],
            );
      if (!folded) return content;
      return FocusRing(
        radius: 8,
        scale: 1,
        child: InkWell(
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _FullTextDialog(text),
          ),
          child: content,
        ),
      );
    },
  );
}

class _FullTextDialog extends StatefulWidget {
  const _FullTextDialog(this.text);
  final String text;

  @override
  State<_FullTextDialog> createState() => _FullTextDialogState();
}

class _FullTextDialogState extends State<_FullTextDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: SizedBox(
      width: 600,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(event),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(widget.text),
        ),
      ),
    ),
  );
}

class _ModuleDialog extends StatelessWidget {
  const _ModuleDialog({required this.module, required this.install});
  final SourceModule module;
  final bool install;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      !install
          ? module.name
          : module.installed
          ? tr('更新 {0}？', [module.name])
          : tr('安装 {0}？', [module.name]),
    ),
    content: _ModuleDetails(module: module, install: install),
    actions: [
      if (install) ...[
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(module.installed ? tr('更新') : tr('安装')),
          ),
        ),
      ] else ...[
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
      ],
    ],
  );
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('从地址安装')),
    content: FormTextField(
      controller: _controller,
      autofocus: true,
      url: true,
      decoration: const InputDecoration(hintText: 'https://…/module.zip'),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: Text(tr('下一步'))),
      ),
    ],
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator()),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}

class _CompareSelection {
  const _CompareSelection({this.install = const [], this.download = const []});
  final List<ModuleIndexEntry> install;
  final List<ModuleIndexEntry> download;
}

/// 对比结果对话框：逐项勾选，默认只勾「本地没有」的模块，
/// 已安装的默认不勾，做到差异化安装。
class _CompareDialog extends StatefulWidget {
  const _CompareDialog({
    required this.onlineCount,
    required this.localCount,
    required this.sameCount,
    required this.warning,
    required this.added,
    required this.onlineAhead,
    required this.conflicts,
    required this.localAhead,
    required this.removed,
    required this.localDigests,
    this.installedPath = '',
  });
  final int onlineCount;
  final int localCount;
  final int sameCount;
  final String warning;
  final List<ModuleIndexEntry> added;
  final List<({SourceModule local, ModuleIndexEntry online})> onlineAhead;
  final List<({SourceModule local, ModuleIndexEntry online})> conflicts;
  final List<({SourceModule local, ModuleIndexEntry online})> localAhead;
  final List<SourceModule> removed;
  final Map<String, String> localDigests;

  /// 已安装模块的应用内部目录，只用于界面说明（不是热加载扫描目录）。
  final String installedPath;

  @override
  State<_CompareDialog> createState() => _CompareDialogState();
}

class _CompareDialogState extends State<_CompareDialog> {
  final _selectedOnline = <String>{};

  @override
  void initState() {
    super.initState();
    // 差异化安装：默认只勾本地没有的，已安装的一律不勾。
    for (final entry in widget.added) {
      _selectedOnline.add(entry.id);
    }
  }

  List<ModuleIndexEntry> _online(
    List<({SourceModule local, ModuleIndexEntry online})> pairs,
  ) => [
    for (final pair in pairs)
      if (_selectedOnline.contains(pair.online.id)) pair.online,
  ];

  List<ModuleIndexEntry> get _installEntries => [
    for (final entry in widget.added)
      if (_selectedOnline.contains(entry.id)) entry,
    ..._online(widget.onlineAhead),
    ..._online(widget.conflicts),
  ];

  List<ModuleIndexEntry> get _downloadEntries => _installEntries;

  void _toggle(String key, bool value) => setState(() {
    final id = key.substring(7);
    value ? _selectedOnline.add(id) : _selectedOnline.remove(id);
  });

  bool _on(String key) => _selectedOnline.contains(key.substring(7));

  void _selectAllMissing() => setState(() {
    _selectedOnline
      ..clear()
      ..addAll([for (final entry in widget.added) entry.id]);
  });

  void _clear() => setState(_selectedOnline.clear);

  Widget _row({
    required String key,
    required String title,
    String? subtitle,
    bool danger = false,
  }) => CheckboxListTile(
    value: _on(key),
    onChanged: (value) => _toggle(key, value ?? false),
    dense: true,
    controlAffinity: ListTileControlAffinity.leading,
    contentPadding: EdgeInsets.zero,
    title: Text(title, style: const TextStyle(fontSize: 14)),
    subtitle: subtitle == null
        ? null
        : Text(
            subtitle,
            style: TextStyle(
              fontSize: 12,
              color: danger ? Theme.of(context).colorScheme.error : null,
            ),
          ),
  );

  Widget _group(String title, Widget child) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        child,
      ],
    ),
  );

  Widget _info(String text) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );

  @override
  Widget build(BuildContext context) {
    final installCount = _installEntries.length;
    final downloadCount = _downloadEntries.length;
    return AlertDialog(
      title: Text(tr('在线与本地模块对比')),
      content: SizedBox(
        width: 520,
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('在线 {0} 个，已安装 {1} 个，版本一致 {2} 个', [
                widget.onlineCount,
                widget.localCount,
                widget.sameCount,
              ]),
            ),
            if (widget.warning.isNotEmpty)
              Text(
                widget.warning,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Text(
              tr('默认只勾还没安装的模块；冲突和「在线已移除」不会自动处理，勾选后才写盘。'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              widget.installedPath.isEmpty
                  ? tr('已安装站点在应用内部目录里，不是 .zip 包，热加载页签扫不到它们。')
                  : tr('已安装站点在应用内部目录 {0} 里，不是 .zip 包，热加载页签扫不到它们。', [
                      widget.installedPath,
                    ]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              children: [
                TextButton(
                  onPressed: _selectAllMissing,
                  child: Text(tr('只勾未安装')),
                ),
                TextButton(onPressed: _clear, child: Text(tr('全部取消'))),
                const Spacer(),
                Text(tr('已选 {0} 项', [installCount])),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _group(
                      tr('在线新增（还没安装）'),
                      widget.added.isEmpty
                          ? _info(tr('没有新增模块'))
                          : Column(
                              children: [
                                for (final entry in widget.added)
                                  _row(
                                    key: 'online:${entry.id}',
                                    title:
                                        '${entry.name} · ${entry.version} · ${entry.id}',
                                  ),
                              ],
                            ),
                    ),
                    _group(
                      tr('在线更新（在线版本更高）'),
                      widget.onlineAhead.isEmpty
                          ? _info(tr('没有可更新的模块'))
                          : Column(
                              children: [
                                for (final pair in widget.onlineAhead)
                                  _row(
                                    key: 'online:${pair.online.id}',
                                    title:
                                        '${pair.local.name} · 已安装 ${pair.local.version} → 在线 ${pair.online.version}',
                                    subtitle: tr('勾选后会用在线版本覆盖已安装的'),
                                  ),
                              ],
                            ),
                    ),
                    _group(
                      tr('冲突（同版本但内容不同）'),
                      widget.conflicts.isEmpty
                          ? _info(tr('没有冲突'))
                          : Column(
                              children: [
                                for (final pair in widget.conflicts)
                                  _row(
                                    key: 'online:${pair.online.id}',
                                    title:
                                        '${pair.local.name} · ${pair.local.version}',
                                    subtitle: tr(
                                      '已安装 {0} / 在线 {1}，勾选会覆盖已安装的改动',
                                      [
                                        widget.localDigests[pair.local.id]
                                                ?.substring(0, 8) ??
                                            tr('未知'),
                                        pair.online.codeHash.substring(0, 8),
                                      ],
                                    ),
                                    danger: true,
                                  ),
                              ],
                            ),
                    ),
                    _group(
                      tr('已安装更新（已安装版本更高）'),
                      widget.localAhead.isEmpty
                          ? _info(tr('没有本地更新的模块'))
                          : Column(
                              children: [
                                for (final pair in widget.localAhead)
                                  _info(
                                    '${pair.local.name} · 已安装 ${pair.local.version} 高于在线 ${pair.online.version}',
                                  ),
                              ],
                            ),
                    ),
                    _group(
                      tr('在线已移除（已安装保留）'),
                      widget.removed.isEmpty
                          ? _info(tr('在线仓库里的模块都在'))
                          : Column(
                              children: [
                                for (final module in widget.removed)
                                  _info(
                                    '${module.name} · ${module.version} · ${module.id}',
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: downloadCount == 0
                ? null
                : () => Navigator.pop(
                    context,
                    _CompareSelection(download: _downloadEntries),
                  ),
            child: Text(tr('下载选中（{0}）', [downloadCount])),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: installCount == 0
                ? null
                : () => Navigator.pop(
                    context,
                    _CompareSelection(install: _installEntries),
                  ),
            child: Text(tr('安装选中（{0}）', [installCount])),
          ),
        ),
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
}
