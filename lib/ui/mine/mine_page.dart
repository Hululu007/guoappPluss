import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../listen/listen_page.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../remote/remote_page.dart';
import '../../reserve/reserve_page.dart';
import '../../stats/watch_stats_page.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../history/history_page.dart';
import '../live/live_page.dart';
import '../modules/modules_page.dart';
import '../music/music_page.dart';
import '../shell/app_shell.dart';
import '../settings/settings_page.dart';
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

  void _openSettings(BuildContext context) =>
      openPage<void>(context, (_) => SettingsPage(store: store));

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
  /// Emby 在模块页内（模块入口保留）。
  Widget _entries(BuildContext context) {
    final groups = <(String, List<_Entry>)>[
      (
        tr('我的'),
        [
          if (store.canDownload)
            _Entry(
              icon: Icons.download_rounded,
              title: tr('下载'),
              color: const Color(0xFF3B82F6),
              v3: _v3,
              onTap: () => _openDownloads(context),
            ),
          if (store.profile.admin)
            _Entry(
              icon: Icons.extension_outlined,
              title: tr('模块'),
              color: const Color(0xFF8B5CF6),
              v3: _v3,
              onTap: () => _openModules(context),
            ),
          _Entry(
            icon: Icons.notifications_active_outlined,
            title: tr('预约'),
            color: const Color(0xFFF59E0B),
            v3: _v3,
            onTap: () => _openReserve(context),
          ),
          _Entry(
            icon: Icons.bar_chart_rounded,
            title: tr('观看统计'),
            color: const Color(0xFF38BDF8),
            v3: _v3,
            onTap: () => _openStats(context),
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
              padding: const EdgeInsets.fromLTRB(4, 18, 0, 8),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: V3.textTertiary,
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: V3.glassCard,
                borderRadius: BorderRadius.circular(V3.radiusCard),
                border: Border.all(color: V3.glassCardBorder),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(V3.radiusCard),
                child: Column(
                  children: [
                    for (final (index, entry) in entries.indexed) ...[
                      if (index > 0)
                        const Divider(
                          height: 1,
                          indent: 66,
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
    double width, {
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
    const width = 100.0;
    final history = store.history.take(20).toList();
    return ListView(
      padding: EdgeInsets.only(bottom: _v3 ? 112 : 24),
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
    const sectionPadding = EdgeInsets.fromLTRB(4, 12, 0, 0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 48;
        final split = width >= side + gap + 400;
        final summary = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _userCard(context),
            const SizedBox(height: 16),
            _entries(context),
          ],
        );
        final recent = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              title: tr('最近观看'),
              action: tr('全部'),
              onAction: () => _openHistory(context),
              padding: split ? const EdgeInsets.only(left: 4) : sectionPadding,
            ),
            const SizedBox(height: 10),
            _historyGrid(
              context,
              split ? width - side - gap : width,
              desktop: desktop,
            ),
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
                          icon: Icons.extension_outlined,
                          v3: _v3,
                          color: const Color(0xFF8B5CF6),
                          title: tr('模块'),
                          subtitle: tr('安装与管理站源模块'),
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
    double width, {
    required bool desktop,
  }) {
    final minimum = desktop ? 140.0 : 120.0;
    final columnGap = desktop ? 18.0 : 16.0;
    final rowGap = desktop ? 22.0 : 20.0;
    final columns = ((width + columnGap) / (minimum + columnGap)).floor().clamp(
      1,
      99,
    );
    final tile = (width - columnGap * (columns - 1)) / columns;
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
                      ? _poster(context, history[index], tile)
                      : const SizedBox.shrink(),
                ),
            ],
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
  });
  final IconData icon;
  final String title;
  final VoidCallback onTap;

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
              height: 58,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  spacing: 14,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: color ?? V3.bgTertiary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(icon, size: 20, color: Colors.white),
                    ),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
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
