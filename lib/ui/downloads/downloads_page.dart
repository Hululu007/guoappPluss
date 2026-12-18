import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this)
    ..addListener(_tabChanged);
  final _sources = ['', '', ''];
  Set<String>? _selection;
  bool _busy = false;
  final _searchController = TextEditingController();
  String _downloadedQuery = '';
  final _enteredJobs = <Object>{};
  final _gridColumns = GridColumnsRef();

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _mergeTab => _tabs.index == 2;

  @override
  void initState() {
    super.initState();
    widget.downloads.watch();
  }

  @override
  void didUpdateWidget(DownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads.unwatch();
      widget.downloads.watch();
    }
  }

  @override
  void dispose() {
    widget.downloads.unwatch();
    _searchController.dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showMessage(context, error.toString());
    } finally {
      await widget.downloads.refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _control(DownloadJob job) => _run(
    () => AppScope.of(
      context,
    ).repository.controlDownloads(job.active ? 'pause' : 'resume', id: job.id),
  );

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        tr('{0} 集未能处理：{1}', [
          result.failures.length,
          result.failures.values.first,
        ]),
      );
    }
  });

  Future<void> _cancel(Set<String> ids) async {
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('取消下载 {0} 集？', [ids.length]),
          message: tr('已下载的部分会一起删除。'),
          action: tr('取消下载'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: tr('已取消下载')));
    if (mounted) setState(() => _selection = null);
  }

  /// 门控后可见的下载任务：未变身/未载入配置时隐藏模块的
  /// 下载不出现在列表与 chips 里（记录保留，变身载入后恢复）。
  List<DownloadJob> get _visibleJobs {
    final gated = {for (final site in widget.store.gatedSources()) site.id};
    return [
      for (final job in widget.downloads.jobs)
        if (gated.contains(job.drama.source)) job,
    ];
  }

  _View _viewFor(int index) {
    final jobs = _visibleJobs;
    final sources = index == 2
        ? const <SourceSite>[]
        : downloadSources(
            index == 0
                ? pendingDownloads(jobs)
                : [
                    for (final job in jobs)
                      if (job.completed) job,
                  ],
            allowed: widget.store.gatedSources(),
          );
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in pendingDownloads(jobs))
        if (shown(job.drama)) job,
    ];
    final downloaded = searchDownloadedDramas([
      for (final drama in downloadedDramas(jobs))
        if (shown(drama.drama)) drama,
    ], index == 1 ? _downloadedQuery : '');
    return (
      pending: pending,
      downloaded: downloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in pending) job.id}
                  : {for (final item in downloaded) item.drama.id},
            ),
    );
  }

  Widget _page(BuildContext context, int index, _View view) => switch (index) {
    0 => _pendingList(context, view),
    1 => _downloadedGrid(context, view),
    _ => _mergeList(context),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
    ]),
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      final body = !widget.downloads.available
          ? StatusView(
              title: tr('当前用户没有下载权限'),
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      final form = AppScope.formFactorOf(context);
      final touch = switch (form) {
        FormFactor.phone || FormFactor.pad => true,
        FormFactor.window || FormFactor.television => false,
      };
      final swiped = touch && widget.downloads.available
          ? TabBarView(
              controller: _tabs,
              physics: _selection == null
                  ? null
                  : const NeverScrollableScrollPhysics(),
              children: [
                for (var page = 0; page < _tabs.length; page++)
                  // pad 遥控：相邻 tab 页会被 TabBarView 预构建，
                  // 不排除的话方向键候选（放宽视口一截）会串到
                  // 屏外相邻页。结构恒定只翻 excluding，不重挂
                  // 子树丢滚动/搜索焦点；手机不加这一层。
                  if (form == FormFactor.pad)
                    ExcludeFocus(
                      excluding: page != index,
                      child: _page(
                        context,
                        page,
                        page == index ? view : _viewFor(page),
                      ),
                    )
                  else
                    _page(context, page, page == index ? view : _viewFor(page)),
              ],
            )
          : body;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: AppScope.formFactorOf(context) == FormFactor.phone
            ? _phone(context, view, swiped)
            : _wide(context, view, swiped),
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: 20,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(label))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(label),
              ),
      );

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      tr('全部暂停'),
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      tr('全部继续'),
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view, {bool icon = true}) => _textButton(
    tr('编辑'),
    _editable(view) ? () => setState(() => _selection = {}) : null,
    icon: icon ? Icons.check_box_outlined : null,
  );

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Widget _clearMerges({bool icon = true}) => _textButton(
    tr('清除已结束'),
    _visibleMerges.any((task) => task.finished)
        ? widget.merges.clearFinished
        : null,
    icon: icon ? Icons.clear_all_rounded : null,
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('删除 {0} 部剧？', [items.length]),
          message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: tr('已删除')));
    if (mounted) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [_mergeSelectedButton(view), _removeSelectedButton(view)]
      : [_cancelButton(view)];

  Widget _removeSelectedButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _removeSelected(view),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _mergeSelected(view),
        icon: const Icon(Icons.merge_rounded, size: 18),
        label: Text(
          selection.isEmpty ? tr('合并') : tr('各自合并 {0} 部', [selection.length]),
        ),
      ),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(selection),
        icon: const Icon(Icons.close_rounded, size: 18),
        label: Text(tr('取消下载')),
      ),
    );
  }

  Widget _tabBar(double inset) {
    final jobs = _visibleJobs;
    final pending = pendingDownloads(jobs).length;
    final downloaded = downloadedDramas(jobs).length;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          Tab(text: pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending])),
          Tab(text: downloaded == 0 ? tr('已下载') : tr('已下载 {0}', [downloaded])),
          Tab(
            text: _visibleMerges.where((task) => !task.finished).isEmpty
                ? tr('合并')
                : tr('合并 {0}', [
                    _visibleMerges.where((task) => !task.finished).length,
                  ]),
          ),
        ],
      ),
    );
  }

  Widget _phone(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              title: Text(tr('下载')),
              actions: [
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  IconButton(
                    tooltip: tr('全部暂停'),
                    onPressed: view.pending.any((job) => job.active) && !_busy
                        ? () => _controlAll('pause', [
                            for (final job in view.pending)
                              if (job.active) job,
                          ])
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                  IconButton(
                    tooltip: tr('全部继续'),
                    onPressed:
                        view.pending.any((job) => job.resumable) && !_busy
                        ? () => _controlAll('resume', [
                            for (final job in view.pending)
                              if (job.resumable) job,
                          ])
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                  _editButton(view, icon: false),
                ],
                if (_downloadedTab && view.downloaded.isNotEmpty)
                  _editButton(view, icon: false),
                if (_mergeTab) _clearMerges(icon: false),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(4),
              ),
            )
          : AppBar(
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _chipsSlot(context, _sourceChips(view, inset: 16, scroll: true)),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 12,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in _selectionActions(view))
                        Expanded(child: action),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  /// TV 全接、pad 遥控形态接（与追剧/历史 _wide 同口径），
  /// PC 窗口方向键不动：只在本页子树内逐格走，不串侧栏；
  /// 左边缘 ignored 交外层/全局，返回靠返回键。网格行内
  /// wrapGridRow 是内层 Focus，先接键：handled 的不到这里，
  /// ignored 的（非行首尾左右、上下）才落到 remotePageKey，
  /// 不双重处理。pageContext 用 build 的 builder context，
  /// 是本页全部焦点节点的祖先元素。
  Widget _wide(BuildContext context, _View view, Widget body) {
    final form = AppScope.formFactorOf(context);
    final remote = form == FormFactor.television || form == FormFactor.pad;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          remote ? remotePageKey(context, event) : KeyEventResult.ignored,
      child: _wideScaffold(context, view, body, remote: remote),
    );
  }

  Widget _wideScaffold(
    BuildContext context,
    _View view,
    Widget body, {
    required bool remote,
  }) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 8,
                children: [
                  ToggleIconSwitcher(
                    child: view.selection == null
                        // 遥控进页落点：返回钮恒在（空态/无权限也
                        // 在），是首个可达项；BackButton 不暴露
                        // autofocus，遥控形态换等价 IconButton
                        // （同图标/提示/maybePop），PC 保持原样。
                        ? remote
                              ? IconButton(
                                  key: const ValueKey('back'),
                                  autofocus: true,
                                  tooltip: MaterialLocalizations.of(
                                    context,
                                  ).backButtonTooltip,
                                  onPressed: () =>
                                      Navigator.maybePop(context),
                                  icon: Icon(Icons.adaptive.arrow_back),
                                )
                              : const BackButton(key: ValueKey('back'))
                        : IconButton(
                            key: const ValueKey('close'),
                            // 进编辑时头部控件换位，遥控落点给 ×，
                            // 不让焦点掉回 scope 首键被自救吞。
                            autofocus: remote,
                            tooltip: tr('退出编辑'),
                            onPressed: () => setState(() => _selection = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FadeSwitcher(
                        duration: Motion.short,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          view.selection == null
                              ? tr('下载')
                              : _selectedTitle(view.selection!),
                          key: ValueKey(view.selection == null),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (view.selection != null || _editable(view) || _mergeTab)
                    FadeSwitcher(
                      duration: Motion.short,
                      alignment: AlignmentDirectional.centerEnd,
                      child: view.selection != null
                          ? Row(
                              key: const ValueKey('editing'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _selectAll(view),
                                ..._selectionActions(view),
                                // 头部 × 已退出编辑，不再重复放「完成」。
                              ],
                            )
                          : _pendingTab && view.pending.isNotEmpty
                          ? Row(
                              key: const ValueKey('normal'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _pauseAll(view),
                                _resumeAll(view),
                                _editButton(view),
                              ],
                            )
                          : _downloadedTab && view.downloaded.isNotEmpty
                          ? KeyedSubtree(
                              key: const ValueKey('downloaded'),
                              child: _editButton(view),
                            )
                          : _mergeTab
                          ? KeyedSubtree(
                              key: const ValueKey('merges'),
                              child: _clearMerges(),
                            )
                          : const SizedBox.shrink(key: ValueKey('none')),
                    ),
                ],
              ),
            ),
          ),
          _tabBar(24),
          const SizedBox(height: 8),
          _chipsSlot(context, _sourceChips(view, inset: 24)),
          Expanded(child: body),
        ],
      ),
    ),
  );

  Widget _chipsSlot(BuildContext context, Widget? chips) => AnimatedSize(
    duration: Motion.of(context, Motion.short),
    curve: Motion.standard,
    alignment: Alignment.topCenter,
    child: chips ?? const SizedBox(width: double.infinity),
  );

  Widget? _sourceChips(
    _View view, {
    required double inset,
    bool scroll = false,
  }) {
    if (view.sources.length < 2) return null;
    Widget chip(String id, String label) => FocusRing(
      radius: 999,
      child: ChoiceChip(
        key: ValueKey('download-source-$id'),
        label: Text(label),
        showCheckmark: false,
        selected: view.source == id,
        onSelected: (_) => setState(() => _sources[_tabs.index] = id),
      ),
    );
    final chips = [
      chip('', tr('全部')),
      for (final site in view.sources) chip(site.id, site.name),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _pendingList(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.pending.isEmpty),
      child: _pendingBody(context, view),
    ),
  );

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StatusView(
        title: tr('没有正在下载的剧集'),
        message: _missingHint(context),
        icon: Icons.download_rounded,
      );
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in [
        ('downloading', tr('下载中')),
        ('converting', tr('处理中')),
        ('queued', tr('等待')),
        ('paused', tr('已暂停')),
        ('failed', tr('失败')),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: view.pending.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                summary,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : EnterOnce(
              key: ValueKey(view.pending[index - 1].id),
              id: view.pending[index - 1].id,
              played: _enteredJobs,
              index: index - 1,
              child: _JobRow(
                key: ValueKey(view.pending[index - 1].id),
                job: view.pending[index - 1],
                conversion: widget.converter.progressOf(
                  view.pending[index - 1].id,
                ),
                selected: view.selection?.contains(view.pending[index - 1].id),
                busy: _busy,
                onToggle: () => _toggle(view.pending[index - 1].id),
                onSelect: () =>
                    setState(() => _selection = {view.pending[index - 1].id}),
                onControl: () => _control(view.pending[index - 1]),
              ),
            ),
    );
  }

  String? _missingHint(BuildContext context) => missingSourceHint(
    AppScope.of(context).repository.missingSourceDownloads(),
    tr('集下载'),
  );

  /// 门控后可见的合并任务（隐藏模块的剧名同样不泄漏）。
  List<MergeTask> get _visibleMerges {
    final gated = {for (final site in widget.store.gatedSources()) site.id};
    return [
      for (final task in widget.merges.tasks)
        if (gated.contains(task.drama.source)) task,
    ];
  }

  Widget _mergeList(BuildContext context) {
    final tasks = _visibleMerges.reversed.toList();
    if (tasks.isEmpty) {
      return StatusView(
        title: tr('没有合并任务'),
        message: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
        icon: Icons.merge_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () => widget.merges.cancel(tasks[index]),
      ),
    );
  }

  Widget _downloadedGrid(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      // 只按「有没有已下载」切子树：搜索结果空/非空切换时
      // 搜索框不能被重建丢焦点。
      key: ValueKey(downloadedDramas(_visibleJobs).isEmpty),
      child: _downloadedBody(context, view),
    ),
  );

  Widget _downloadedBody(BuildContext context, _View view) {
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    // 总占用按门控后全部已下载统计（不随站源筛选/搜索变），
    // 当前列表占用随筛选变，两者口径分开标注不混。
    final allDownloaded = downloadedDramas(_visibleJobs);
    if (allDownloaded.isEmpty) {
      return StatusView(
        title: tr('没有下载完成的剧集'),
        message: _missingHint(context),
        icon: Icons.download_done_rounded,
      );
    }
    final searching = _downloadedQuery.trim().isNotEmpty;
    final filtered = searching || view.source.isNotEmpty;
    final summary = filtered
        ? tr('当前 {0} 部 · 占用 {1}；全部 {2} 部 · 共占用 {3}', [
            view.downloaded.length,
            formatBytes(downloadedTotalBytes(view.downloaded)),
            allDownloaded.length,
            formatBytes(downloadedTotalBytes(allDownloaded)),
          ])
        : tr('共 {0} 部 · {1} 集 · 占用 {2}', [
            allDownloaded.length,
            allDownloaded.fold<int>(
              0,
              (sum, item) => sum + item.episodes.length,
            ),
            formatBytes(downloadedTotalBytes(allDownloaded)),
          ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
          child: FocusRing(
            radius: 14,
            child: FormTextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _downloadedQuery = value),
              decoration: InputDecoration(
                hintText: tr('搜索已下载的剧名'),
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: searching
                    ? IconButton(
                        tooltip: tr('清除搜索'),
                        icon: const Icon(Icons.clear_rounded, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _downloadedQuery = '');
                        },
                      )
                    : null,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
          child: Text(
            summary,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: view.downloaded.isEmpty
              ? StatusView(
                  title: searching ? tr('没有搜到已下载的剧') : tr('这个站源没有已下载的剧'),
                  message: searching ? tr('换个剧名或拼音首字母试试') : null,
                  icon: Icons.search_off_rounded,
                )
              : _downloadedGridView(context, view, inset),
        ),
      ],
    );
  }

  Widget _downloadedGridView(BuildContext context, _View view, double inset) {
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      gridDelegate: AdaptivePosterGridDelegate.progress(
        context,
        columnsRef: _gridColumns,
      ),
      itemCount: view.downloaded.length,
      itemBuilder: (context, index) {
        final item = view.downloaded[index];
        return Focus(
          key: ValueKey(item.drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) => wrapGridRow(
            index,
            _gridColumns.value,
            view.downloaded.length,
            event,
          ),
          child: ProgressPoster(
            drama: item.drama,
            progress: null,
            caption: tr('{0} 集 · {1}', [
              item.episodes.length,
              formatBytes(item.bytes),
            ]),
            tag: SourceSite.byId(item.drama.source).name,
            badge: item.pending > 0 ? tr('{0} 集下载中', [item.pending]) : null,
            selected: view.selection?.contains(item.drama.id),
            onTap: view.selection != null
                ? () => _toggle(item.drama.id)
                : () => openPage<void>(
                    context,
                    (_) => DownloadedDramaPage(
                      store: widget.store,
                      downloads: widget.downloads,
                      merges: widget.merges,
                      drama: item.drama,
                    ),
                    target: ('downloaded', item.drama.id),
                  ),
            onMore: view.selection == null
                ? () => setState(() => _selection = {item.drama.id})
                : null,
          ),
        );
      },
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title = tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]);
    return Semantics(
      label: [title, state, if (detail.isNotEmpty) detail].join(tr('，')),
      checked: selected,
      child: FocusRing(
        radius: 16,
        child: Material(
          color: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: selected == true
                ? BorderSide(color: colors.onSurface, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: selected == null ? null : onToggle,
            onLongPress: selected == null ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    ExcludeFocus(child: Checkbox(value: selected, onChanged: (_) => onToggle())),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      drama: job.drama,
                      radius: 8,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  job.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                tr('第 {0} 集', [job.episode.number]),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: job.converting ? converted : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                state,
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    FocusRing(
                      radius: 20,
                      child: IconButton.filledTonal(
                        tooltip: failed
                            ? tr('重试')
                            : job.active
                            ? tr('暂停')
                            : tr('继续'),
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.refresh_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return tr('约剩 {0} 秒', [seconds]);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return tr('约剩 {0} 分 {1} 秒', [minutes, seconds % 60]);
  return tr('约剩 {0} 小时 {1} 分', [minutes ~/ 60, minutes % 60]);
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({super.key, required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
    final progress = task.progress;
    final state = switch (task.state) {
      MergeState.queued => tr('等待合并'),
      MergeState.running when progress != null =>
        '${task.status} ${(progress * 100).floor()}%',
      MergeState.running => task.status,
      MergeState.done => tr('已完成'),
      MergeState.failed => tr('失败'),
      MergeState.cancelled => tr('已取消'),
    };
    final detail = switch (task.state) {
      MergeState.running => switch (task.remaining) {
        final remaining? => _remainingLabel(remaining),
        null => '',
      },
      MergeState.queued => tr('{0} 集', [task.jobs.length]),
      _ => task.message,
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Semantics(
      label: [
        task.fileName,
        state,
        if (detail.isNotEmpty) detail,
      ].join(tr('，')),
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(drama: task.drama, radius: 8, details: false),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            state,
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  radius: 20,
                  child: IconButton.filledTonal(
                    tooltip: tr('取消合并'),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
