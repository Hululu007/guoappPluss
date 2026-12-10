import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../listen/listen_page.dart';
import '../../hongguo_sync.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../remote/remote_page.dart';
import '../../reserve/reservation_book.dart';
import '../../reserve/reserve_page.dart';
import '../../stats/watch_stats_page.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../history/history_page.dart';
import '../live/live_page.dart';
import '../modules/modules_page.dart';
import 'vod_config_page.dart';
import '../music/music_page.dart';
import '../shell/app_shell.dart';
import '../settings/hongguo_sync_view.dart';
import '../settings/settings_page.dart';
import '../settings/settings_sections.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';
import '../widgets/group_card.dart';
import '../v3/v3_tokens.dart';

class MinePage extends StatelessWidget {
  const MinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  bool get _v3 => store.v3Ui;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _v3 ? V3.bgPrimary : null,
    body: SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) => switch (AppScope.formFactorOf(context)) {
          FormFactor.phone => _phone(context),
          FormFactor.pad || FormFactor.window => _wide(context),
          FormFactor.television => _television(context),
        },
      ),
    ),
  );

  void _openHistory(BuildContext context) =>
      openPage<void>(context, (_) => HistoryPage(store: store));

  void _openDownloads(BuildContext context) => openPage<void>(
    context,
    (_) => DownloadsPage(
      store: store,
      downloads: downloads,
      converter: converter,
      merges: merges,
    ),
  );

  Widget _userCard(BuildContext context) =>
      _UserCard(store: store, v3: _v3, onTap: () => openUsers(context, store));

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openVodConfig(BuildContext context) =>
      openPage<void>(context, (_) => VodConfigPage(store: store));

  Future<void> _openSettings(BuildContext context, [SettingsGroup? group]) =>
      openPage<void>(
        context,
        (_) => SettingsPage(store: store, initialGroup: group),
      );

  void _openMusic(BuildContext context) =>
      openPage<void>(context, (_) => MusicPage(store: store));

  void _openLive(BuildContext context) =>
      openPage<void>(context, (_) => LivePage(store: store));

  void _openListen(BuildContext context) =>
      openPage<void>(context, (_) => ListenPage(store: store));

  void _openReserve(BuildContext context) =>
      openPage<void>(context, (_) => ReservePage(store: store));

  void _openStats(BuildContext context) =>
      openPage<void>(context, (_) => WatchStatsPage(store: store));

  void _openRemote(BuildContext context) =>
      openPage<void>(context, (_) => RemotePage(store: store));

  /// 入口分组（短剧之家「我的」）：我的 / 娱乐 / 设置，玻璃分组卡 +
  /// 彩色圆图标 + 行分隔；经典模式保持单卡列表。直播/听歌在娱乐组，
  /// 影视配置在上层（输入接口、站点启禁）。
  Widget _entries(BuildContext context) {
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    // V3 分组对齐参考图「设置」页：我的（我的下载/观看统计/本机用户）→
    // 播放（播放偏好/弹幕）→ 娱乐 → 设置。模块/预约等糖果
    // 独有入口保留在组内（手机预约走星座卡统计条，宽屏保留行入口）。
    final groups = <(String, List<_Entry>)>[
      (
        tr('我的'),
        [
          if (store.canDownload)
            _Entry(
              icon: Icons.download_rounded,
              title: _v3 ? tr('我的下载') : tr('下载'),
              color: const Color(0xFF8B5CF6),
              v3: _v3,
              onTap: () => _openDownloads(context),
            ),
          _Entry(
            icon: Icons.show_chart_rounded,
            title: tr('观看统计'),
            color: const Color(0xFF38BDF8),
            v3: _v3,
            onTap: () => _openStats(context),
          ),
          // 宽屏顶部已有用户卡（同为打开本机用户），行入口只在手机保留。
          if (_v3 && phone)
            _Entry(
              icon: Icons.people_outline_rounded,
              title: tr('本机用户'),
              color: const Color(0xFFF59E0B),
              v3: _v3,
              trailing: store.profile.admin ? tr('管理员') : tr('普通用户'),
              onTap: () => openUsers(context, store),
            ),
          if (store.profile.admin)
            _Entry(
              icon: Icons.settings_input_antenna_rounded,
              title: tr('影视配置'),
              color: const Color(0xFF0EA5E9),
              v3: _v3,
              trailing: store.vodConfigAddress.isEmpty
                  ? null
                  : Uri.tryParse(store.vodConfigAddress)?.host,
              onTap: () => _openVodConfig(context),
            ),
          if (store.profile.admin)
            _Entry(
              icon: Icons.extension_outlined,
              title: tr('模块'),
              color: const Color(0xFF6366F1),
              v3: _v3,
              onTap: () => _openModules(context),
            ),
          if (!_v3 || !phone)
            _Entry(
              icon: Icons.notifications_active_outlined,
              title: tr('预约'),
              color: const Color(0xFFF59E0B),
              v3: _v3,
              onTap: () => _openReserve(context),
            ),
        ],
      ),
      if (_v3)
        (
          tr('播放'),
          [
            _Entry(
              icon: Icons.play_circle_outline_rounded,
              title: tr('播放偏好'),
              color: const Color(0xFF34C759),
              v3: _v3,
              onTap: () => _openSettings(context, SettingsGroup.playback),
            ),
            _Entry(
              icon: Icons.subtitles_outlined,
              title: tr('弹幕'),
              color: const Color(0xFFF97316),
              v3: _v3,
              trailing: store.playbackPreferences.danmaku ? tr('开') : tr('关'),
              onTap: () => _openSettings(context, SettingsGroup.danmaku),
            ),
          ],
        ),
      (
        tr('娱乐'),
        [
          _Entry(
            icon: Icons.music_note_outlined,
            title: tr('听歌'),
            color: const Color(0xFF34C759),
            v3: _v3,
            onTap: () => _openMusic(context),
          ),
          _Entry(
            icon: Icons.live_tv_outlined,
            title: tr('直播'),
            color: const Color(0xFFF97316),
            v3: _v3,
            onTap: () => _openLive(context),
          ),
          _Entry(
            icon: Icons.headphones_outlined,
            title: tr('听剧'),
            color: const Color(0xFFEC4899),
            v3: _v3,
            onTap: () => _openListen(context),
          ),
          _Entry(
            icon: Icons.settings_remote_outlined,
            title: tr('手机遥控'),
            color: const Color(0xFF14B8A6),
            v3: _v3,
            onTap: () => _openRemote(context),
          ),
        ],
      ),
      (
        tr('设置'),
        [
          _Entry(
            icon: Icons.settings_outlined,
            title: tr('设置'),
            color: const Color(0xFF6B7280),
            v3: _v3,
            onTap: () => _openSettings(context),
          ),
        ],
      ),
    ];
    if (!_v3) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [for (final (_, entries) in groups) ...entries],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (label, entries) in groups)
          if (entries.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 20, 0, 8),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: V3.textTertiary,
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: V3.glassCard,
                // 参考图分组卡圆角约 20（令牌 radiusCard 24 偏大）。
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: V3.glassCardBorder),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Column(
                  children: [
                    for (final (index, entry) in entries.indexed) ...[
                      if (index > 0)
                        const Divider(
                          height: 1,
                          indent: 62,
                          color: V3.glassCardBorder,
                        ),
                      entry,
                    ],
                  ],
                ),
              ),
            ),
          ],
      ],
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double? width, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: total > 0 && entry.episode >= total && entry.finished
          ? tr('已看完')
          : tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      onTap: () => openPage<void>(
        context,
        (_) => DetailPage(store: store, drama: drama),
      ),
    );
  }

  Widget _phone(BuildContext context) {
    if (_v3) {
      // 参考图「设置」页：星座登录卡 + 分组玻璃卡，无页标题/最近观看排
      // （最近观看是独立底栏 tab，历史入口在星座卡统计条）。
      return ListView(
        padding: const EdgeInsets.only(top: 14, bottom: 112),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: _ConstellationCard(
              store: store,
              onLogin: () => _openSettings(context, SettingsGroup.backup),
              onFollow: () =>
                  AppShellState.of(context)?.selectTab(AppTab.follow),
              // 历史 tab 不可见（关了开关/TV）时压历史页，
              // 不能 selectTab 一个不在底栏的 tab 被重置跳发现。
              onHistory: () {
                if (store.historyTab && !AppScope.of(context).television) {
                  AppShellState.of(context)?.selectTab(AppTab.history);
                } else {
                  _openHistory(context);
                }
              },
              onReserve: () => _openReserve(context),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: _entries(context),
          ),
        ],
      );
    }
    const width = 100.0;
    final history = store.history.take(20).toList();
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        PageHeader(title: tr('我的')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _userCard(context),
        ),
        SectionHeader(
          title: tr('最近观看'),
          action: tr('全部'),
          onAction: () => _openHistory(context),
        ),
        const SizedBox(height: 6),
        if (history.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: _EmptyHistory(height: 150),
          )
        else
          SizedBox(
            height: ProgressPoster.extentFor(context, width),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: history.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) =>
                  _poster(context, history[index], width),
            ),
          ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _entries(context),
        ),
      ],
    );
  }

  Widget _wide(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final side = desktop ? 360.0 : 340.0;
    final gap = desktop ? 32.0 : 28.0;
    final minimum = desktop ? 140.0 : 120.0;
    final columnGap = desktop ? 18.0 : 16.0;
    final body = _MineWideBody(
      page: this,
      desktop: desktop,
      side: side,
      gap: gap,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 48;
        final split = width >= side + gap + 400;
        final gridWidth = split ? width - side - gap : width;
        final columns = ((gridWidth + columnGap) / (minimum + columnGap))
            .floor()
            .clamp(1, 99);
        return _MineLayoutScope(split: split, columns: columns, child: body);
      },
    );
  }

  Widget _television(BuildContext context) {
    const columns = 7;
    const gap = 20.0;
    const padding = EdgeInsets.fromLTRB(
      televisionInset,
      14,
      televisionInset,
      27,
    );
    final history = store.history;
    final recent = history.take(columns - 1).toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        final tile =
            (constraints.maxWidth - padding.horizontal - gap * (columns - 1)) /
            columns;
        final page = SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight - padding.vertical,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 22,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        tr('最近观看'),
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (recent.isEmpty)
                      const _EmptyHistory(height: 200)
                    else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap,
                        children: [
                          for (final (index, entry) in recent.indexed)
                            _poster(
                              context,
                              entry,
                              tile,
                              focusNode: index == 0 ? entryFocus : null,
                            ),
                          SizedBox(
                            width: tile,
                            child: _AllHistoryTile(
                              count: history.length,
                              onTap: () => _openHistory(context),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                Row(
                  spacing: 20,
                  children: [
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.person_rounded,
                        primary: true,
                        v3: _v3,
                        focusNode: recent.isEmpty ? entryFocus : null,
                        title: store.profile.name,
                        subtitle: tr('{0} · 切换用户', [
                          store.profile.admin ? tr('管理员') : tr('普通用户'),
                        ]),
                        onTap: () => openUsers(context, store),
                      ),
                    ),
                    if (store.profile.admin)
                      Expanded(
                        child: _TelevisionEntry(
                          icon: Icons.settings_input_antenna_rounded,
                          v3: _v3,
                          color: const Color(0xFF0EA5E9),
                          title: tr('影视配置'),
                          subtitle: tr('输入接口 · 站点启禁'),
                          onTap: () => _openVodConfig(context),
                        ),
                      ),
                    if (store.profile.admin)
                      Expanded(
                        child: _TelevisionEntry(
                          icon: Icons.extension_outlined,
                          v3: _v3,
                          color: const Color(0xFF8B5CF6),
                          title: tr('模块'),
                          subtitle: tr('Java / Python / JS 运行时引擎'),
                          onTap: () => _openModules(context),
                        ),
                      ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.music_note_outlined,
                        v3: _v3,
                        color: const Color(0xFF34C759),
                        title: tr('听歌'),
                        subtitle: tr('落雪音源 · 歌单与歌词'),
                        onTap: () => _openMusic(context),
                      ),
                    ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.live_tv_outlined,
                        v3: _v3,
                        color: const Color(0xFFF97316),
                        title: tr('直播'),
                        subtitle: tr('订阅选台 · 节目表'),
                        onTap: () => _openLive(context),
                      ),
                    ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.settings_outlined,
                        v3: _v3,
                        color: const Color(0xFF6B7280),
                        title: tr('设置'),
                        subtitle: tr('外观、播放、站源与网络'),
                        onTap: () => _openSettings(context),
                      ),
                    ),
                  ],
                ),
                Row(
                  spacing: 20,
                  children: [
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.settings_remote_outlined,
                        v3: _v3,
                        color: const Color(0xFF14B8A6),
                        title: tr('手机遥控'),
                        subtitle: tr('配对码 · 手机控制播放'),
                        onTap: () => _openRemote(context),
                      ),
                    ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.headphones_outlined,
                        v3: _v3,
                        color: const Color(0xFFEC4899),
                        title: tr('听剧'),
                        subtitle: tr('只留声音 · 后台继续'),
                        onTap: () => _openListen(context),
                      ),
                    ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.notifications_active_outlined,
                        v3: _v3,
                        color: const Color(0xFFF59E0B),
                        title: tr('预约'),
                        subtitle: tr('下一季 · 更新提醒'),
                        onTap: () => _openReserve(context),
                      ),
                    ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.bar_chart_rounded,
                        v3: _v3,
                        color: const Color(0xFF38BDF8),
                        title: tr('观看统计'),
                        subtitle: tr('时长 · 偏爱 · 日历'),
                        onTap: () => _openStats(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent ||
                event.logicalKey != LogicalKeyboardKey.arrowUp) {
              return KeyEventResult.ignored;
            }
            final moved = FocusManager.instance.primaryFocus?.focusInDirection(
              TraversalDirection.up,
            );
            if (moved != true) onExitUp();
            return KeyEventResult.handled;
          },
          child: page,
        );
      },
    );
  }

  Widget _historyGrid(
    BuildContext context,
    int columns, {
    required bool desktop,
  }) {
    final columnGap = desktop ? 18.0 : 16.0;
    final rowGap = desktop ? 22.0 : 20.0;
    final history = store.history.take(columns * 2).toList();
    if (history.isEmpty) return const _EmptyHistory(height: 240);
    return Column(
      spacing: rowGap,
      children: [
        for (var start = 0; start < history.length; start += columns)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: columnGap,
            children: [
              for (var index = start; index < start + columns; index++)
                Expanded(
                  child: index < history.length
                      ? _poster(context, history[index], null)
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
  }
}

/// 星座登录卡（参考图）：深蓝紫星图卡 +「登录红果」+ 白色登录胶囊 +
/// 底部追剧/历史/预约统计条。登录态读红果同步服务真实状态，
/// 点登录进设置 › 备份的红果账号同步卡（扫码/短信登录在那里）。
class _ConstellationCard extends StatefulWidget {
  const _ConstellationCard({
    required this.store,
    required this.onLogin,
    required this.onFollow,
    required this.onHistory,
    required this.onReserve,
  });
  final LocalStore store;
  final Future<void> Function() onLogin;
  final VoidCallback onFollow;
  final VoidCallback onHistory;
  final VoidCallback onReserve;

  @override
  State<_ConstellationCard> createState() => _ConstellationCardState();
}

class _ConstellationCardState extends State<_ConstellationCard> {
  var _loggedIn = false;
  var _accountName = '';
  var _busy = false;
  HongguoSyncService? _service;

  HongguoSyncService get _syncService => _service ??= HongguoSyncService.of(
    widget.store,
    AppScope.of(context).repository,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    await _syncService.state.load();
    if (!mounted) return;
    setState(() {
      _loggedIn = _syncService.state.loggedIn;
      _accountName = _syncService.state.accountName;
    });
  }

  /// 未登录直接弹扫码/短信登录框；已登录进同步设置，回来刷新状态
  /// （此前只跳备份页还要再点一次，且返回后卡片不刷新登录态）。
  Future<void> _handleLogin() async {
    if (_busy) return;
    if (_loggedIn) {
      await widget.onLogin();
      await _refresh();
      return;
    }
    if (!widget.store.profile.admin) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('仅管理员用户可登录红果账号同步'))));
      return;
    }
    setState(() => _busy = true);
    try {
      await showHongguoLogin(context, _syncService);
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final reserveCount = ReservationBook(
      store.preferences,
      profileId: store.profile.id,
    ).active.length;
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF141B3D), Color(0xFF1B1440), Color(0xFF3D1440)],
            stops: [0, 0.55, 1],
          ),
        ),
        child: Stack(
          children: [
            const Positioned.fill(child: CustomPaint(painter: _StarPainter())),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 左侧文案限宽 64%，窄屏不压右侧星座图（约占右 30%）。
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: 0.64,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '✦ CONSTELLATION',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 2.2,
                            color: Color(0xFFB9C4F2),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _loggedIn
                                    ? const Color(0xFF34C759)
                                    : const Color(0xFFFF8FA3),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              _loggedIn ? tr('红果 · 已连接') : tr('红果 · 尚未连接'),
                              style: const TextStyle(
                                fontSize: 13,
                                color: Color(0xFFC9CFE8),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _loggedIn
                              ? (_accountName.isEmpty
                                    ? tr('红果已登录')
                                    : _accountName)
                              : tr('登录红果'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _loggedIn
                              ? tr('追剧与观看记录与官方双向同步')
                              : tr('把散落在红果的每一颗星，\n连成你的片单'),
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.45,
                            color: Color(0xFFD6DAF2),
                          ),
                        ),
                        const SizedBox(height: 16),
                        FocusRing(
                          radius: 999,
                          child: Material(
                            color: V3.pillWhite,
                            shape: const StadiumBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: _busy ? null : _handleLogin,
                              splashColor: Colors.transparent,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                child: ConstrainedBox(
                                  // 胶囊触控目标至少 48dp 高。
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _loggedIn ? tr('同步设置') : tr('立即登录'),
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: V3.onPillWhite,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      const Icon(
                                        Icons.arrow_forward_rounded,
                                        size: 17,
                                        color: V3.onPillWhite,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Row(
                      children: [
                        _stat(
                          store.favorites.length,
                          tr('追剧'),
                          widget.onFollow,
                        ),
                        _divider(),
                        _stat(store.history.length, tr('历史'), widget.onHistory),
                        _divider(),
                        _stat(reserveCount, tr('预约'), widget.onReserve),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Container(
    width: 1,
    height: 34,
    color: Colors.white.withValues(alpha: 0.14),
  );

  Widget _stat(int count, String label, VoidCallback onTap) => Expanded(
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Column(
            children: [
              Text(
                '$count',
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '✦ $label',
                style: const TextStyle(fontSize: 12, color: Color(0xFFAEB6D8)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 星图：右侧房子形星座连线 + 播放三角 + 散星（自绘，不用参考图素材）。
class _StarPainter extends CustomPainter {
  const _StarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final star = Paint()..color = Colors.white.withValues(alpha: 0.55);
    final random = math.Random(42);
    for (var i = 0; i < 46; i++) {
      final x = random.nextDouble() * size.width;
      final y = random.nextDouble() * size.height;
      canvas.drawCircle(
        Offset(x, y),
        random.nextDouble() * 1.1 + 0.4,
        Paint()
          ..color = Colors.white.withValues(
            alpha: 0.18 + random.nextDouble() * 0.4,
          ),
      );
    }
    // 星座连线（右上区域）：屋顶 + 屋身 + 粉色播放三角。
    // 等比绘制：宽高都由同一个边长推导，不再分别按卡片宽/高百分比
    // 缩放（卡片变高或变宽时房子和播放三角会被拉变形）。
    final boxW = math.min(size.width * 0.30, 150.0);
    final boxH = boxW * 1.28;
    final origin = Offset(
      size.width - boxW - 18,
      math.min(size.height * 0.14, 56.0),
    );
    Offset at(double x, double y) =>
        Offset(origin.dx + boxW * x, origin.dy + boxH * y);
    final roof = at(0.5, 0);
    final left = at(0, 0.38);
    final right = at(1, 0.38);
    final leftBottom = at(0, 1);
    final rightBottom = at(1, 1);
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (final (a, b) in [
      (roof, left),
      (roof, right),
      (left, leftBottom),
      (right, rightBottom),
      (leftBottom, rightBottom),
    ]) {
      canvas.drawLine(a, b, line);
    }
    for (final point in [roof, left, right, leftBottom, rightBottom]) {
      canvas.drawCircle(point, 2.2, star);
    }
    final play = Paint()
      ..color = const Color(0xFFFF8FA3).withValues(alpha: 0.85)
      ..strokeWidth = 1.2;
    final p1 = at(0.30, 0.55);
    final p2 = at(0.30, 0.85);
    final p3 = at(0.72, 0.70);
    canvas.drawLine(p1, p2, play);
    canvas.drawLine(p2, p3, play);
    canvas.drawLine(p3, p1, play);
    canvas.drawCircle(p3, 2.6, Paint()..color = const Color(0xFFFFB3C2));
  }

  @override
  bool shouldRepaint(_StarPainter oldDelegate) => false;
}

class _MineLayoutScope extends InheritedWidget {
  const _MineLayoutScope({
    required this.split,
    required this.columns,
    required super.child,
  });
  final bool split;
  final int columns;

  static _MineLayoutScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MineLayoutScope>()!;

  @override
  bool updateShouldNotify(_MineLayoutScope oldWidget) =>
      split != oldWidget.split || columns != oldWidget.columns;
}

class _MineWideBody extends StatelessWidget {
  const _MineWideBody({
    required this.page,
    required this.desktop,
    required this.side,
    required this.gap,
  });
  final MinePage page;
  final bool desktop;
  final double side;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final layout = _MineLayoutScope.of(context);
    final split = layout.split;
    const sectionPadding = EdgeInsets.fromLTRB(4, 12, 0, 0);
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        page._userCard(context),
        const SizedBox(height: 16),
        page._entries(context),
      ],
    );
    final recent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: tr('最近观看'),
          action: tr('全部'),
          onAction: () => page._openHistory(context),
          padding: split ? const EdgeInsets.only(left: 4) : sectionPadding,
        ),
        const SizedBox(height: 10),
        page._historyGrid(context, layout.columns, desktop: desktop),
      ],
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        PageHeader(title: tr('我的')),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
          child: split
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: gap,
                  children: [
                    SizedBox(width: side, child: summary),
                    Expanded(child: recent),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [summary, recent],
                ),
        ),
      ],
    );
  }
}

class _UserCard extends StatelessWidget {
  const _UserCard({required this.store, required this.onTap, this.v3 = false});
  final LocalStore store;
  final VoidCallback onTap;
  final bool v3;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final profile = store.profile;
    return FocusRing(
      radius: v3 ? V3.radiusCard : 20,
      child: Material(
        color: v3 ? V3.glassCard : colors.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(v3 ? V3.radiusCard : 20),
          side: v3
              ? const BorderSide(color: V3.glassCardBorder)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          splashColor: v3 ? Colors.transparent : null,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              spacing: 14,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: v3 ? V3.pillWhite : colors.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.person_rounded,
                    size: 26,
                    color: v3 ? V3.onPillWhite : colors.onPrimaryContainer,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        tr('{0} · 轻点切换用户', [
                          profile.admin ? tr('管理员') : tr('普通用户'),
                        ]),
                        style: TextStyle(
                          fontSize: 13,
                          color: v3 ? V3.textTertiary : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: v3 ? V3.textTertiary : colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.title,
    required this.onTap,
    this.color,
    this.v3 = false,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;

  /// 行尾灰字（如「管理员」「开」），参考图设置行形态。
  final String? trailing;

  /// V3 彩色圆图标底色（短剧之家设置行）。
  final Color? color;
  final bool v3;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (v3) {
      return FocusRing(
        radius: V3.radiusCard,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            splashColor: Colors.transparent,
            highlightColor: Colors.white.withValues(alpha: 0.04),
            child: SizedBox(
              height: 56,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  spacing: 14,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: color ?? V3.bgTertiary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(icon, size: 18, color: Colors.white),
                    ),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (trailing case final trailing?)
                      Text(
                        trailing,
                        style: const TextStyle(
                          fontSize: 14,
                          color: V3.textTertiary,
                        ),
                      ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: V3.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return FocusRing(
      radius: 20,
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 14,
                children: [
                  Icon(icon, size: 22, color: colors.onSurfaceVariant),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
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

class _AllHistoryTile extends StatelessWidget {
  const _AllHistoryTile({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: 16,
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  tr('全部'),
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  tr('{0} 部', [count]),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TelevisionEntry extends StatelessWidget {
  const _TelevisionEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.focusNode,
    this.v3 = false,
    this.color,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool primary;
  final FocusNode? focusNode;
  final bool v3;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: v3 ? V3.radiusCard : 20,
      scale: 1,
      child: Material(
        color: v3 ? V3.glassCard : colors.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(v3 ? V3.radiusCard : 20),
          side: v3
              ? const BorderSide(color: V3.glassCardBorder)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: SizedBox(
            height: 84,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                spacing: 16,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: v3
                          ? (primary ? V3.pillWhite : color ?? V3.bgTertiary)
                          : primary
                          ? colors.primaryContainer
                          : colors.secondaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: primary ? 26 : 24,
                      color: v3
                          ? (primary ? V3.onPillWhite : Colors.white)
                          : primary
                          ? colors.onPrimaryContainer
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 2,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: v3
                                ? V3.textTertiary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ],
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

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(Icons.history_rounded, size: 32, color: colors.onSurfaceVariant),
          Text(
            tr('还没有观看记录'),
            style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
