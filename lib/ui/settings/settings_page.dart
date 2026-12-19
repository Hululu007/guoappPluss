import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../app_update.dart';
import '../../local_store.dart';
import '../../resource_settings_editor.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/app_skin.dart';
import '../theme/motion.dart';
import '../users/users_view.dart';
import '../v3/v3_tokens.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/page_header.dart';
import 'appearance_settings.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

typedef _Subpage = ({String title, WidgetBuilder body});

void openUsers(BuildContext context, LocalStore store) => openPage<void>(
  context,
  (context) => settingsSplit(context)
      ? SettingsPage(store: store, initialGroup: SettingsGroup.users)
      : Scaffold(
          appBar: GlassAppBar(title: SettingsGroup.users.label),
          body: ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              6,
              16,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              UsersView(
                store: store,
                open: (title, body) => _openFullPage(context, title, body),
              ),
            ],
          ),
        ),
  target: ('settings', SettingsGroup.users),
);

Future<void> openProxySettings(BuildContext context, LocalStore store) =>
    openPage<void>(context, (_) => _ProxySettingsPage(store: store));

class _ProxySettingsPage extends StatefulWidget {
  const _ProxySettingsPage({required this.store});
  final LocalStore store;

  @override
  State<_ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<_ProxySettingsPage> {
  ResourceSettingsEditor? _editor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: glassOverlayTheme(context),
    child: Scaffold(
      appBar: GlassAppBar(title: SettingsGroup.proxy.label),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          6,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          SettingsSection(
            group: SettingsGroup.proxy,
            store: widget.store,
            editor: _editor!,
            open: (title, body) => _openFullPage(context, title, body),
          ),
        ],
      ),
    ),
  );
}

void _openFullPage(BuildContext context, String title, WidgetBuilder body) =>
    openPage<void>(
      context,
      (context) => Theme(
        data: glassOverlayTheme(context),
        child: Scaffold(
          appBar: GlassAppBar(title: title),
          body: body(context),
        ),
      ),
      // 同为 Theme 包裹页，按标题区分目标，快速点不同子页不吞。
      target: ('settings-full', title),
    );

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.store, this.initialGroup});
  final LocalStore store;

  /// 深链直达的分组；为空时手机先显示分组列表、宽屏默认外观分组。
  final SettingsGroup? initialGroup;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ResourceSettingsEditor? _editor;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'settings-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'settings-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in SettingsGroup.values) FocusNode()];
  final _searchFocus = FocusNode(debugLabel: 'settings-search');
  final _clearFocus = FocusNode(debugLabel: 'settings-search-clear');

  /// 搜索结果行焦点节点（按结果序号复用，页销毁时统一释放；
  /// 结果变少时多余节点只是不在树上，不逐个 dispose 免得
  /// 拆掉正挂着的节点）。SettingsTile 不收 focusNode，遥控
  /// 形态结果行自建 ListTile 挂这些节点，链路才确定。
  final _resultFocus = <FocusNode>[];
  final _groupScroll = ScrollController();
  final _resultScroll = ScrollController();
  late var _group = widget.initialGroup ?? SettingsGroup.playback;

  /// 手机深链直达的分组；返回先回分组列表，再返回才离开设置。
  late SettingsGroup? _phoneGroup = widget.initialGroup;
  _Subpage? _subpage;
  FocusNode? _opener;
  var _detailFocused = false;

  /// 详情焦点曾丢失到 scope（控件被拆/禁用等）：返回键先回
  /// 分组不直接退出设置，与详情持焦时同口径。
  var _detailLost = false;
  Timer? _detailRetry;
  var _resultsFocused = false;
  var _clearFocused = false;
  final _search = TextEditingController();
  String _query = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _detailRetry?.cancel();
    _editor?.dispose();
    _search.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    _searchFocus.dispose();
    _clearFocus.dispose();
    for (final node in _resultFocus) {
      node.dispose();
    }
    _groupScroll.dispose();
    _resultScroll.dispose();
    super.dispose();
  }

  /// TV 与平板遥控形态同一套焦点规则；PC 窗口/手机不动。
  bool get _remote =>
      AppScope.of(context).television ||
      AppScope.formFactorOf(context) == FormFactor.pad;

  /// postFrame 落焦必须强制调度一帧：同分组选搜索结果等
  /// 无 setState 的路径画面静止，回调会一直等不到帧，
  /// 焦点停在结果行右键像没反应（287 设置审计实证）。
  void _postFrame(VoidCallback callback) {
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String _summary(SettingsGroup group) {
    final store = widget.store;
    final scope = AppScope.of(context);
    return switch (group) {
      SettingsGroup.appearance =>
        displayModes[platformDisplayMode(store.displayMode)] ?? '',
      SettingsGroup.playback => tr('倍速、清晰度、解码与手势'),
      SettingsGroup.danmaku => tr('字号、颜色、显示区域与屏蔽词'),
      SettingsGroup.bindings =>
        Platform.isWindows
            ? tr('老板键、小窗贴边与播放器键位')
            : Platform.isMacOS
            ? tr('老板键与播放器键位')
            : tr('播放器键位与鼠标控制'),
      SettingsGroup.download =>
        Platform.isAndroid ? tr('默认画质、同时下载数量、自动导出') : tr('默认画质、VIP 集、同时下载数量'),
      SettingsGroup.storage => tr('下载目录、清理缓存、删除全部数据'),
      SettingsGroup.backup => tr('备份、WebDAV 同步与换机迁移'),
      SettingsGroup.proxy => tr('连接方式、代理地址'),
      SettingsGroup.users => tr('当前：{0}', [store.profile.name]),
      SettingsGroup.advanced => tr('重置播放设置、重置全部设置'),
      SettingsGroup.about =>
        scope.version.isEmpty
            ? tr('版本未知')
            : tr('版本 {0}', [formatDisplayVersion(scope.version)]),
    };
  }

  List<SettingsSearchEntry> get _searchResults {
    // 多词查询按词 AND 匹配（「倍速 重置」不应无结果）；
    // 当前形态不可见的分组（如手机上的控制）不出现在结果里，
    // 否则点进去是与分组列表不一致的隐藏页。
    final terms = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList();
    if (terms.isEmpty) return const [];
    final television = AppScope.of(context).television;
    return [
      for (final entry in settingsSearchIndex)
        if (entry.group.visibleFor(television: television) &&
            settingsSearchEntryVisible(entry, television: television) &&
            terms.every(
              (term) =>
                  entry.title.toLowerCase().contains(term) ||
                  entry.keywords.toLowerCase().contains(term) ||
                  entry.group.label.toLowerCase().contains(term),
            ))
          entry,
    ];
  }

  Widget _searchField() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: FormTextField(
      focusNode: _searchFocus,
      controller: _search,
      onChanged: (value) => setState(() {
        _query = value;
        if (value.trim().isEmpty) {
          _resultsFocused = false;
          _clearFocused = false;
        }
      }),
      decoration: InputDecoration(
        hintText: tr('搜索设置，如：倍速、详情页、重置'),
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: _query.isEmpty
            ? null
            : Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _clearFocused = focused),
                child: FocusRing(
                  radius: 999,
                  scale: 1,
                  child: IconButton(
                    focusNode: _clearFocus,
                    icon: const Icon(Icons.clear_rounded),
                    tooltip: tr('清除'),
                    onPressed: _clearSearch,
                  ),
                ),
              ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: Theme.of(context).colorScheme.onSurface,
            width: 2,
          ),
        ),
      ),
    ),
  );

  FocusNode _resultNodeAt(int index) {
    while (_resultFocus.length <= index) {
      _resultFocus.add(
        FocusNode(debugLabel: 'settings-result-${_resultFocus.length}'),
      );
    }
    return _resultFocus[index];
  }

  void _clearSearch() {
    final wasClearFocused = FocusManager.instance.primaryFocus == _clearFocus;
    setState(() {
      _search.clear();
      _query = '';
      // 结果/清除钮随即拆掉，焦点观察的 onFocusChange 不保证
      // 在拆树时回调，手动复位免得返回键被 canPop 永久拦住。
      _resultsFocused = false;
      _clearFocused = false;
    });
    // 焦点原在清除钮上（遥控 OK）时拆掉后回搜索框不停在
    // scope；触摸清除不抢焦点（平板不弹键盘，手机/PC 同）。
    if (wasClearFocused) {
      _postFrame(() => focusSync(_searchFocus));
    }
  }

  void _pickSearchResult(SettingsGroup group) {
    _select(group);
    if (_remote) {
      _postFrame(() => _focusDetail());
    }
  }

  /// 遥控形态搜索结果行：与 SettingsTile 同尺寸同配色，但挂
  /// 自有焦点节点进左栏上下链（SettingsTile 内部节点拿不到，
  /// 结果行此前遥控根本选不了）。
  Widget _remoteResultTile(
    SettingsSearchEntry entry,
    int index,
    void Function(SettingsGroup) onPick,
  ) {
    final dark = glassDarkOf(context);
    final skin = appSkinOf(context);
    final tertiary = dark ? V3.textTertiary : skin.tertiaryText;
    return Theme(
      data: Theme.of(context).copyWith(focusColor: Colors.transparent),
      child: FocusRing(
        radius: 20,
        scale: 1,
        child: ListTile(
          focusNode: _resultNodeAt(index),
          minTileHeight: 68,
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          horizontalTitleGap: 14,
          leading: SettingsIconBadge(
            icon: entry.group.icon,
            color: entry.group.color,
          ),
          title: Text(
            entry.title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: dark ? V3.textPrimary : skin.primaryText,
            ),
          ),
          subtitle: Text(
            entry.group.label,
            style: TextStyle(fontSize: 13, color: tertiary),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: tertiary,
          ),
          onTap: () => onPick(entry.group),
        ),
      ),
    );
  }

  Widget _searchResultsCard({
    required void Function(SettingsGroup) onPick,
    bool remote = false,
  }) {
    final results = _searchResults;
    if (_query.trim().isEmpty) return const SizedBox.shrink();
    final card = SettingsCard(
      children: results.isEmpty
          ? [
              SettingsTile(
                title: tr('没有找到相关设置'),
                subtitle: tr('换个词试试，或到「高级」里重置'),
              ),
            ]
          : remote
          ? [
              for (final (index, entry) in results.indexed)
                _remoteResultTile(entry, index, onPick),
            ]
          : [
              for (final entry in results)
                SettingsTile(
                  icon: entry.group.icon,
                  iconColor: entry.group.color,
                  title: entry.title,
                  subtitle: entry.group.label,
                  onTap: () => onPick(entry.group),
                ),
            ],
    );
    if (!remote) {
      return Padding(padding: const EdgeInsets.only(bottom: 12), child: card);
    }
    // 遥控形态结果区限高可滚动：此前卡片在左栏非滚动区，
    // 结果多时溢出屏外够不到、还挤掉分组列。限高后逐格下键
    // 靠 focusSync 的 ensureVisible 把行滚入；分组列仍占
    // Expanded 剩余高度可滚。手机/PC 走上面原样不变。
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => setState(() => _resultsFocused = focused),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (MediaQuery.sizeOf(context).height * 0.42)
                .clamp(180.0, 460.0)
                .toDouble(),
          ),
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView(
              controller: _resultScroll,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: [card],
            ),
          ),
        ),
      ),
    );
  }

  Widget _section(SettingsGroup group) => SettingsSection(
    group: group,
    store: widget.store,
    editor: _editor!,
    open: _open,
  );

  void _open(String title, WidgetBuilder body) {
    if (!settingsSplit(context)) {
      _openFullPage(context, title, body);
      return;
    }
    _opener = FocusManager.instance.primaryFocus;
    setState(() => _subpage = (title: title, body: body));
    _postFrame(() => _focusDetail());
  }

  void _closeSubpage() {
    final opener = _opener;
    _opener = null;
    setState(() => _subpage = null);
    if (!_remote) return;
    _postFrame(() {
      // detach 不清 context，只看 context 会落空（282 审计 P2）；
      // 入口已不在树上就回当前分组，不停在 scope。
      if (focusNodeAttached(opener)) {
        revealFocus(opener!);
      } else {
        focusSync(_groupFocus[_group.index]);
      }
    });
  }

  void _select(SettingsGroup group) {
    if (group == _group) return;
    setState(() {
      _group = group;
      _subpage = null;
      _opener = null;
    });
  }

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    // 切分组后 focusedChild 还指着上一组已拆掉的节点：
    // 只看 canRequestFocus 会 reveal 落空、焦点停分组列
    // 进不去详情（282 审计 P1），必须验真在树上。
    if (resume &&
        last != null &&
        last.canRequestFocus &&
        focusNodeAttached(last)) {
      return last;
    }
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope || !focusNodeAttached(first) ? null : first;
  }

  void _focusDetail() {
    if (!mounted || !_remote) return;
    _detailRetry?.cancel();
    if (_detailTarget(resume: false) case final target?) {
      revealFocus(target, fallback: () => focusSync(_groupFocus[_group.index]));
      return;
    }
    // 子页异步加载期无可聚焦项（mihomo 状态等）：焦点已随
    // 底层 ExcludeFocus 掉到 scope，限时重试等首项构建，
    // 用户已自行落到真实节点则停，不抢焦。
    var attempts = 0;
    _detailRetry = Timer.periodic(const Duration(milliseconds: 120), (timer) {
      if (!mounted || ++attempts > 25) {
        timer.cancel();
        return;
      }
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode) {
        timer.cancel();
        return;
      }
      if (_detailTarget(resume: false) case final target?) {
        timer.cancel();
        revealFocus(
          target,
          fallback: () => focusSync(_groupFocus[_group.index]),
        );
      }
    });
  }

  /// 左栏链落焦：目标已构建同步落焦（连按逐格，不走延迟链）；
  /// 分组绕回目标在 ListView 屏外未构建时先滚分组列到该端
  /// 再落焦。滚动方向按目标所在端定（搜索上键绕末组要滚到
  /// 尾，此前按按键方向滚到头、末组永远构建不出来）。
  void _focusLeftNode(FocusNode target, List<FocusNode> groupNodes) {
    if (focusNodeAttached(target)) {
      focusSync(target);
      return;
    }
    ensureFocus(
      target,
      scrollIntoView: () {
        if (!_groupScroll.hasClients) return;
        final position = _groupScroll.position;
        position.jumpTo(
          target == groupNodes.lastOrNull
              ? position.maxScrollExtent
              : position.minScrollExtent,
        );
      },
      fallback: () => focusSync(_groupFocus[_group.index]),
    );
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final primary = FocusManager.instance.primaryFocus;
    // 遥控形态左栏一条链：搜索框 -> 搜索结果逐格 -> 各分组
    // -> 绕回搜索框。此前上下键只在搜索框+分组循环，下键从
    // 搜索框跳首分组、结果行根本选不了（283 自审 P0 同类）。
    // 清除钮不在竖链里：搜索框光标到末尾按右到清除钮，左回
    // 搜索框，上下同搜索框位置进链。结果行左键回当前分组、
    // 右键/OK 进该分组详情，返回键先回分组（见 PopScope）。
    final results = _remote && _query.trim().isNotEmpty
        ? _searchResults
        : const <SettingsSearchEntry>[];
    final resultNodes = [
      for (var i = 0; i < results.length; i++) _resultNodeAt(i),
    ];
    if (_remote &&
        (key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown)) {
      final visible = [
        for (final group in SettingsGroup.values)
          if (group.visibleFor(television: AppScope.of(context).television))
            group,
      ];
      final groupNodes = [
        for (final group in visible) _groupFocus[group.index],
      ];
      final down = key == LogicalKeyboardKey.arrowDown;
      if (primary == _clearFocus) {
        _focusLeftNode(
          down
              ? (resultNodes.firstOrNull ?? groupNodes.first)
              : groupNodes.last,
          groupNodes,
        );
        return KeyEventResult.handled;
      }
      final nodes = [_searchFocus, ...resultNodes, ...groupNodes];
      final at = nodes.indexOf(primary ?? _searchFocus);
      if (at >= 0 && nodes.length > 1) {
        final delta = down ? 1 : -1;
        _focusLeftNode(nodes[(at + delta) % nodes.length], groupNodes);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_remote && key == LogicalKeyboardKey.arrowLeft) {
      if (primary == _clearFocus) {
        focusSync(_searchFocus);
        return KeyEventResult.handled;
      }
      if (resultNodes.contains(primary)) {
        focusSync(_groupFocus[_group.index]);
        return KeyEventResult.handled;
      }
      if (primary == _searchFocus) {
        final shell = AppShellState.of(context);
        if (shell == null || !shell.focusSideSettings()) {
          Navigator.of(context).maybePop();
        }
        return KeyEventResult.handled;
      }
      // 分组列最左再按左交壳层侧栏设置钮，不只能靠返回键
      // 退出（282 审计 P2）。
      if (_groupFocus.contains(primary)) {
        final shell = AppShellState.of(context);
        // TV 侧栏设置钮未挂载（顶栏形态）时退页，不吞键空转。
        if (shell == null || !shell.focusSideSettings()) {
          Navigator.of(context).maybePop();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key != LogicalKeyboardKey.arrowRight &&
        !(_remote &&
            (key == LogicalKeyboardKey.select ||
                key == LogicalKeyboardKey.gameButtonA ||
                // ENTER 型遥控盒子 OK 发 enter/numpadEnter，
                // 只认 select 时分组 OK 进不了详情。
                key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.space ||
                key == LogicalKeyboardKey.numpadEnter))) {
      return KeyEventResult.ignored;
    }
    if (_remote) {
      // 搜索框右键：光标未到末尾/有选区先移光标（交回输入框，
      // 平板 EditableText 光标路径不误伤）；到末尾且有查询时
      // 到清除钮；无查询时右键是进详情（与分组右键同义），落
      // 详情恢复位——此前无查询右键 ignored，六键下从搜索框
      // 只能先下到分组再右进详情，多绕一圈还像没反应。
      // OK 是开输入，不误跳详情。
      if (primary == _searchFocus) {
        if (key != LogicalKeyboardKey.arrowRight ||
            textFieldKeepsKey(key)) {
          return KeyEventResult.ignored;
        }
        if (_query.isNotEmpty) {
          focusSync(_clearFocus);
          return KeyEventResult.handled;
        }
        final target = _detailTarget(resume: true);
        if (target != null) {
          revealFocus(target, fallback: () => focusSync(_searchFocus));
        }
        // 详情暂无可聚焦项（异步加载）也 handled 停在搜索框，
        // 不让右键漏到全局遍历横跳到无关控件。
        return KeyEventResult.handled;
      }
      // 结果行右键/OK 进该分组详情（与分组右键/OK 同义）。
      final resultAt = resultNodes.indexOf(primary ?? _searchFocus);
      if (resultAt >= 0) {
        _pickSearchResult(results[resultAt].group);
        return KeyEventResult.handled;
      }
      if (primary == _clearFocus) {
        // OK 交清除钮原生激活；右键是边缘停住，不横跳详情。
        return key == LogicalKeyboardKey.arrowRight
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      // OK/右键只在分组上进详情。
      if (!_groupFocus.contains(primary)) {
        return KeyEventResult.ignored;
      }
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target, fallback: () => focusSync(_groupFocus[_group.index]));
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (!_remote) return KeyEventResult.ignored;
    // 设置详情四方向显式在本页内逐格走（倍速/画质 chips、
    // 开关、滑杆），不依赖全局遍历；左边缘回分组列。
    // 候选收窄到详情 scope：传整页 context 时右/上键最近
    // 候选可能是左侧分组列，绕开左边缘回分组语义横跳
    // （282 审计 P1）。
    return remotePageKey(
      _detailScope.context ?? context,
      event,
      onLeftEdge: () => focusSync(_groupFocus[_group.index]),
    );
  }

  @override
  Widget build(BuildContext context) =>
      settingsSplit(context) ? _split(context) : _phone(context);

  Widget _phone(BuildContext context) {
    if (_phoneGroup case final group?) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _phoneGroup = null);
        },
        child: _groupPage(
          group,
          onBack: () => setState(() => _phoneGroup = null),
        ),
      );
    }
    final scope = AppScope.of(context);
    final television = scope.television;
    return Theme(
      data: glassOverlayTheme(context),
      child: Scaffold(
        appBar: GlassAppBar(title: tr('设置')),
        body: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) => ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              6,
              16,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              _searchField(),
              _searchResultsCard(onPick: _openGroup),
              SettingsCard(
                children: [
                  for (final group in SettingsGroup.values)
                    if (group.visibleFor(television: television))
                      SettingsTile(
                        icon: group.icon,
                        iconColor: group.color,
                        title: group.label,
                        subtitle: _summary(group),
                        onTap: () => _openGroup(group),
                      ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openGroup(SettingsGroup group) => openPage<void>(
    context,
    (_) => _groupPage(group),
    target: ('settings-group', group),
  );

  Widget _groupPage(SettingsGroup group, {VoidCallback? onBack}) => Theme(
    data: glassOverlayTheme(context),
    child: Scaffold(
      appBar: GlassAppBar(title: group.label, onBack: onBack),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          6,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [_section(group)],
      ),
    ),
  );

  Widget _split(BuildContext context) {
    final television = AppScope.of(context).television;
    final remote = _remote;
    return PopScope(
      // 详情/搜索结果/清除钮上按返回先回当前分组，不直接
      // 退出设置；分组上按返回才离开（与左键回分组同义）。
      canPop:
          _subpage == null &&
          !(remote &&
              (_detailFocused ||
                  _detailLost ||
                  _resultsFocused ||
                  _clearFocused)),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else {
          setState(() => _detailLost = false);
          focusSync(_groupFocus[_group.index]);
        }
      },
      child: Theme(
        data: glassOverlayTheme(context),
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
                    onFocusChange: (focused) {
                      if (focused && _detailLost) {
                        setState(() => _detailLost = false);
                      }
                    },
                    onKeyEvent: (_, event) => _onGroupsKey(event),
                    child: FocusScope(
                      node: _groupsScope,
                      child: _groupList(television),
                    ),
                  ),
                ),
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onFocusChange: (focused) {
                      setState(() => _detailFocused = focused);
                      if (!focused && _remote) {
                        _postFrame(() {
                          if (!mounted || _detailFocused) return;
                          final primary = FocusManager.instance.primaryFocus;
                          if ((primary == null || primary is FocusScopeNode) &&
                              !_detailLost) {
                            setState(() => _detailLost = true);
                          }
                        });
                      }
                    },
                    onKeyEvent: (_, event) => _onDetailKey(event),
                    child: FocusScope(
                      node: _detailScope,
                      child: _detail(television),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupList(bool television) {
    final left = television ? televisionInset : 16.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(left, television ? 27 : 20, 12, 0),
          child: SizedBox(
            height: 48,
            child: Row(
              spacing: 4,
              children: [
                if (!television)
                  BarButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: tr('返回'),
                    onPressed: () => Navigator.pop(context),
                  ),
                Padding(
                  padding: EdgeInsets.only(left: television ? 8 : 0),
                  child: Text(
                    tr('设置'),
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(left, 8, 12, 0),
          child: _searchField(),
        ),
        if (_query.trim().isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(left, 0, 12, 0),
            child: _searchResultsCard(
              onPick: _pickSearchResult,
              remote: _remote,
            ),
          ),
        Expanded(
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView(
              controller: _groupScroll,
              padding: television
                  ? const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27)
                  : const EdgeInsets.fromLTRB(16, 4, 12, 24),
              children: _groupItems(television),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _groupItems(bool television) => [
    for (final group in SettingsGroup.values)
      if (group.visibleFor(television: television))
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SettingsGroupItem(
            key: ValueKey('settings-${group.name}'),
            label: group.label,
            icon: group.icon,
            iconColor: group.color,
            selected: group == _group,
            focusNode: _groupFocus[group.index],
            autofocus: _remote && group == _group,
            onTap: () => _select(group),
            onFocus: _remote ? () => _select(group) : null,
          ),
        ),
  ];

  Widget _detail(bool television) {
    final subpage = _subpage;
    final top = television ? 27.0 : 20.0;
    final right = television ? televisionInset : 24.0;
    final content = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, 8, right, television ? 27 : 32),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: _section(_group),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: subpage != null,
          child: ExcludeFocus(
            excluding: subpage != null,
            child: _PaneSwitcher(
              duration: television ? Duration.zero : Motion.medium,
              offset: const Offset(0, 0.02),
              child: Column(
                key: ValueKey(_group),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _DetailHeader(title: _group.label, top: top, right: right),
                  Expanded(child: content),
                ],
              ),
            ),
          ),
        ),
        if (subpage != null)
          Column(
            key: ValueKey(subpage.title),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DetailHeader(
                title: subpage.title,
                top: top,
                right: right,
                onBack: television ? null : _closeSubpage,
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: 8, right: right - 16),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 776),
                      child: subpage.body(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _PaneSwitcher extends StatelessWidget {
  const _PaneSwitcher({
    required this.duration,
    required this.offset,
    required this.child,
  });

  final Duration duration;
  final Offset offset;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, duration),
    reverseDuration: Motion.of(context, Motion.short),
    switchInCurve: Motion.enter,
    switchOutCurve: Motion.exit,
    layoutBuilder: (current, previous) => Stack(
      fit: StackFit.expand,
      children: [
        for (final child in previous) _inert(child, true),
        if (current != null) _inert(current, false),
      ],
    ),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: offset, end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: child,
  );

  // 新旧内容保持同一层级和同一 key，切换时不会重建内部状态
  static Widget _inert(Widget child, bool inert) => ExcludeFocus(
    key: child.key,
    excluding: inert,
    child: IgnorePointer(
      ignoring: inert,
      child: ExcludeSemantics(excluding: inert, child: child),
    ),
  );
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.top,
    required this.right,
    this.onBack,
  });
  final String title;
  final double top;
  final double right;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(onBack == null ? 24 : 16, top, right, 0),
    child: SizedBox(
      height: 48,
      child: Row(
        spacing: 4,
        children: [
          if (onBack != null)
            BarButton(
              icon: Icons.arrow_back_rounded,
              tooltip: tr('返回'),
              onPressed: onBack,
            ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
