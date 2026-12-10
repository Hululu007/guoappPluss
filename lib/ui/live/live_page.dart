import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../live/live_epg.dart';
import '../../live/live_models.dart';
import '../../live/live_repository.dart';
import '../../live/live_store.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';

/// 直播页：左分组右频道（手机为顶部胶囊分组）、搜索、收藏置顶、
/// EPG 当前/下一节目、订阅管理。播放复用 PlaybackHandle/PlaybackPage，
/// 频道作 Drama、线路作 PlayLine（见 live_repository.dart）。
class LivePage extends StatefulWidget {
  const LivePage({super.key, required this.store, this.live});

  final LocalStore store;

  /// 外部已加载的 LiveStore（开机直达时复用，避免重复读盘）。
  final LiveStore? live;

  @override
  State<LivePage> createState() => _LivePageState();
}

const _favoritesGroup = '\u0000favorites';
const _allGroup = '\u0000all';

class _LivePageState extends State<LivePage> {
  late final LiveStore _live = widget.live ?? LiveStore(widget.store);
  final _search = TextEditingController();
  String _group = _allGroup;
  String _query = '';
  bool _playing = false;
  Timer? _epgTimer;

  @override
  void initState() {
    super.initState();
    unawaited(
      _live.load().then((_) {
        if (!mounted) return;
        if (_live.favorites.isNotEmpty) {
          setState(() => _group = _favoritesGroup);
        }
        unawaited(_live.loadEpg());
      }),
    );
    // EPG 当前节目/进度每分钟刷新一次。
    _epgTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _epgTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  List<(String, String, int)> get _groupEntries => [
    if (_live.favorites.isNotEmpty)
      (_favoritesGroup, tr('收藏'), _live.favorites.length),
    (_allGroup, tr('全部'), _live.channelCount),
    for (final group in _live.groups)
      (
        group,
        group.isEmpty ? tr('未分组') : group,
        _live.channelsInGroup(group).length,
      ),
  ];

  List<LiveChannel> get _visibleChannels {
    if (_query.isNotEmpty) {
      final query = liveChannelKey(_query);
      return [
        for (final channel in _live.allChannels)
          if (channel.key.contains(query) ||
              liveChannelKey(channel.group).contains(query))
            channel,
      ];
    }
    return switch (_group) {
      _favoritesGroup => _live.favorites,
      _allGroup => _live.allChannels,
      _ => _live.channelsInGroup(_group),
    };
  }

  Future<void> _play(LiveChannel channel) async {
    if (_playing || channel.lines.isEmpty) return;
    _playing = true;
    try {
      final scope = AppScope.of(context);
      scope.backgroundPlayback?.stop();
      final handle = PlaybackHandle(
        repository: LiveRepository(scope.repository),
        store: widget.store,
        detail: liveDramaDetail(channel),
        index: 0,
        position: 0,
        preopen: false,
        television: scope.television,
      );
      handle.session.start(0, position: 0);
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaybackPage(store: widget.store, handle: handle),
        ),
      );
    } finally {
      _playing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    return Scaffold(
      backgroundColor: V3.bgPrimary,
      body: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: _live,
          builder: (context, _) {
            final entries = _groupEntries;
            if (!entries.any((entry) => entry.$1 == _group)) {
              _group = _allGroup;
            }
            return Column(
              children: [
                PageHeader(
                  title: tr('直播'),
                  actions: [
                    IconButton(
                      tooltip: tr('刷新全部订阅'),
                      icon: const Icon(Icons.refresh_rounded),
                      color: V3.textSecondary,
                      onPressed: _live.subscriptions.isEmpty
                          ? null
                          : () async {
                              await _live.refreshAll();
                              _toast(tr('订阅已刷新'));
                            },
                    ),
                    // 空状态已有「添加订阅」大按钮（同一入口），顶部不再重复。
                    if (_live.subscriptions.isNotEmpty)
                      IconButton(
                        tooltip: tr('订阅管理'),
                        icon: const Icon(Icons.playlist_add_rounded),
                        color: V3.textSecondary,
                        onPressed: _openManage,
                      ),
                  ],
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    television ? televisionInset : 16,
                    4,
                    television ? televisionInset : 16,
                    10,
                  ),
                  child: TextField(
                    controller: _search,
                    style: const TextStyle(color: V3.textPrimary),
                    decoration: InputDecoration(
                      hintText: tr('搜索频道'),
                      hintStyle: const TextStyle(color: V3.textTertiary),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: V3.textTertiary,
                      ),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(
                                Icons.close_rounded,
                                color: V3.textTertiary,
                              ),
                              onPressed: () {
                                _search.clear();
                                setState(() => _query = '');
                              },
                            ),
                      filled: true,
                      fillColor: V3.bgCard,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(V3.radiusPill),
                        borderSide: const BorderSide(color: V3.borderDefault),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(V3.radiusPill),
                        borderSide: const BorderSide(color: V3.borderDefault),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(V3.radiusPill),
                        borderSide: const BorderSide(color: V3.accentSolid),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    onChanged: (value) => setState(() => _query = value.trim()),
                  ),
                ),
                Expanded(child: _body(television, entries)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _body(bool television, List<(String, String, int)> entries) {
    if (_live.subscriptions.isEmpty) return _empty();
    final channels = _visibleChannels;
    final wide = television || MediaQuery.sizeOf(context).width >= 600;
    final list = channels.isEmpty
        ? Center(
            child: Text(
              _query.isNotEmpty ? tr('没有匹配的频道') : tr('这个分组还没有频道'),
              style: const TextStyle(color: V3.textTertiary),
            ),
          )
        : ListView.builder(
            padding: EdgeInsets.fromLTRB(
              wide ? 12 : 16,
              4,
              television ? televisionInset : 16,
              24,
            ),
            itemCount: channels.length,
            itemBuilder: (context, index) => _ChannelTile(
              channel: channels[index],
              epg: _live.epg,
              favorite: _live.isFavorite(channels[index]),
              autofocus: television && index == 0 && _query.isEmpty,
              onPlay: () => _play(channels[index]),
              onToggleFavorite: () => _live.toggleFavorite(channels[index]),
              onProgrammes: () => _openProgrammes(channels[index]),
            ),
          );
    if (!wide) {
      return Column(
        children: [
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final entry in entries) ...[
                  _GroupChip(
                    label: entry.$2,
                    count: entry.$3,
                    selected: _group == entry.$1 && _query.isEmpty,
                    onTap: () => setState(() => _group = entry.$1),
                  ),
                  const SizedBox(width: V3.chipGap),
                ],
              ],
            ),
          ),
          Expanded(child: list),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: television ? 240 : 180,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              television ? televisionInset : 16,
              4,
              4,
              24,
            ),
            children: [
              for (final entry in entries)
                _GroupRailItem(
                  label: entry.$2,
                  count: entry.$3,
                  selected: _group == entry.$1 && _query.isEmpty,
                  onTap: () => setState(() => _group = entry.$1),
                ),
            ],
          ),
        ),
        Expanded(child: list),
      ],
    );
  }

  Widget _empty() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.live_tv_rounded, size: 56, color: V3.textTertiary),
          const SizedBox(height: 16),
          Text(
            tr('还没有直播订阅'),
            style: const TextStyle(
              color: V3.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            tr('添加 M3U / TXT / JSON 直播源后即可选台观看'),
            style: const TextStyle(color: V3.textTertiary),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            autofocus: AppScope.of(context).television,
            onPressed: _openManage,
            icon: const Icon(Icons.add_rounded),
            label: Text(tr('添加订阅')),
          ),
        ],
      ),
    ),
  );

  // ---------------------------------------------------------- 节目单

  void _openProgrammes(LiveChannel channel) {
    final programmes = _live.epg.dayProgrammes(channel);
    final now = DateTime.now();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: V3.bgCard,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('{0} · 今日节目单', [channel.name]),
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: _live.isFavorite(channel)
                        ? tr('取消收藏')
                        : tr('收藏频道'),
                    icon: Icon(
                      _live.isFavorite(channel)
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      color: V3.rating,
                    ),
                    onPressed: () {
                      _live.toggleFavorite(channel);
                      Navigator.pop(context);
                    },
                  ),
                ],
              ),
            ),
            if (programmes.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                child: Text(
                  tr('暂无节目单（订阅未提供 EPG 或拉取失败）'),
                  style: const TextStyle(color: V3.textTertiary),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 16),
                  itemCount: programmes.length,
                  itemBuilder: (context, index) {
                    final programme = programmes[index];
                    final on = programme.isOnAt(now);
                    return ListTile(
                      dense: true,
                      leading: Text(
                        _time(programme.start),
                        style: TextStyle(
                          color: on ? V3.accentSolid : V3.textTertiary,
                          fontWeight: on ? FontWeight.w700 : FontWeight.normal,
                        ),
                      ),
                      title: Text(
                        programme.title,
                        style: TextStyle(
                          color: on ? V3.textPrimary : V3.textSecondary,
                          fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                      subtitle: programme.description.isEmpty
                          ? null
                          : Text(
                              programme.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: V3.textTertiary,
                                fontSize: 12,
                              ),
                            ),
                      trailing: on
                          ? Text(
                              tr('正在播出'),
                              style: const TextStyle(
                                color: V3.accentSolid,
                                fontSize: 12,
                              ),
                            )
                          : null,
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------- 订阅管理

  void _openManage() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: V3.bgCard,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _live,
        builder: (context, _) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.85,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              children: [
                Text(
                  tr('直播订阅'),
                  style: const TextStyle(
                    color: V3.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      autofocus: AppScope.of(context).television,
                      onPressed: () => _addByUrl(sheetContext),
                      icon: const Icon(Icons.link_rounded),
                      label: Text(tr('订阅地址')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _addByText(sheetContext),
                      icon: const Icon(Icons.content_paste_rounded),
                      label: Text(tr('粘贴文本')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _addByFile(sheetContext),
                      icon: const Icon(Icons.folder_open_rounded),
                      label: Text(tr('本地文件')),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_live.subscriptions.isEmpty)
                  Text(
                    tr('支持 M3U、TXT、FongMi lives JSON 格式'),
                    style: const TextStyle(color: V3.textTertiary),
                  ),
                for (final sub in _live.subscriptions)
                  _SubscriptionTile(
                    subscription: sub,
                    refreshing: _live.refreshing.contains(sub.id),
                    onRefresh: sub.refreshable
                        ? () async {
                            try {
                              await _live.refresh(sub.id);
                              _toast(tr('「{0}」已刷新', [sub.name]));
                            } catch (error) {
                              _toast('$error');
                            }
                          }
                        : null,
                    onRename: () => _rename(sheetContext, sub),
                    onEditEpg: () => _editEpg(sheetContext, sub),
                    onDelete: () => _delete(sheetContext, sub),
                  ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    tr('开机进直播'),
                    style: const TextStyle(color: V3.textPrimary),
                  ),
                  subtitle: Text(
                    tr('启动时直接打开直播页（需已有订阅）'),
                    style: const TextStyle(color: V3.textTertiary),
                  ),
                  value: _live.bootToLive,
                  onChanged: _live.setBootToLive,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _addByUrl(BuildContext sheetContext) async {
    final result = await showDialog<({String name, String url, String epg})>(
      context: sheetContext,
      builder: (context) => const _AddUrlDialog(),
    );
    if (result == null || !mounted) return;
    try {
      final added = await _live.addSubscriptionUrl(
        result.url,
        name: result.name,
        epgUrl: result.epg,
      );
      _toast(tr('已添加 {0} 个直播订阅', [added]));
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _addByText(BuildContext sheetContext) async {
    final result = await showDialog<({String name, String text})>(
      context: sheetContext,
      builder: (context) => const _AddTextDialog(),
    );
    if (result == null || !mounted) return;
    try {
      final added = await _live.addSubscriptionText(
        result.text,
        name: result.name,
      );
      _toast(tr('已添加 {0} 个直播订阅', [added]));
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _addByFile(BuildContext sheetContext) async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['m3u', 'm3u8', 'txt', 'json'],
      );
      if (file == null || !mounted) return;
      final bytes = file.path != null
          ? await File(file.path!).readAsBytes()
          : await file.readAsBytes();
      final added = await _live.addSubscriptionText(
        decodeLiveBytes(bytes),
        name: file.name.replaceAll(RegExp(r'\.[^.]+$'), ''),
      );
      _toast(tr('已添加 {0} 个直播订阅', [added]));
    } on PlatformException {
      _toast(tr('当前设备没有系统文件管理器，请改用订阅地址或粘贴文本'));
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _rename(BuildContext sheetContext, LiveSubscription sub) async {
    final name = await _textDialog(
      sheetContext,
      title: tr('重命名订阅'),
      initial: sub.name,
    );
    if (name != null) _live.renameSubscription(sub.id, name);
  }

  Future<void> _editEpg(BuildContext sheetContext, LiveSubscription sub) async {
    final epg = await _textDialog(
      sheetContext,
      title: tr('EPG 节目表地址'),
      initial: sub.epgUrl,
      hint: 'https://…/epg.xml',
    );
    if (epg != null) _live.setSubscriptionEpg(sub.id, epg);
  }

  Future<void> _delete(BuildContext sheetContext, LiveSubscription sub) async {
    final confirmed = await showDialog<bool>(
      context: sheetContext,
      builder: (context) => AlertDialog(
        title: Text(tr('删除订阅「{0}」？', [sub.name])),
        content: Text(tr('收藏的频道不受影响。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (confirmed == true) _live.removeSubscription(sub.id);
  }

  Future<String?> _textDialog(
    BuildContext sheetContext, {
    required String title,
    required String initial,
    String? hint,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: sheetContext,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
  }
}

String _time(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:'
    '${time.minute.toString().padLeft(2, '0')}';

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: V3.radiusPill,
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(V3.radiusPill),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: V3.chipPaddingH,
            vertical: V3.chipPaddingV,
          ),
          decoration: BoxDecoration(
            gradient: selected ? V3.accentGradient : null,
            color: selected ? null : V3.bgCard,
            borderRadius: BorderRadius.circular(V3.radiusPill),
            border: Border.all(
              color: selected ? Colors.transparent : V3.borderDefault,
            ),
          ),
          child: Text(
            '$label $count',
            style: TextStyle(
              color: selected ? Colors.white : V3.textSecondary,
              fontSize: V3.fontChip,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    ),
  );
}

class _GroupRailItem extends StatelessWidget {
  const _GroupRailItem({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: FocusRing(
      radius: 14,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              gradient: selected ? V3.accentGradient : null,
              color: selected ? null : V3.bgCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? Colors.transparent : V3.borderDefault,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : V3.textSecondary,
                      fontWeight: selected
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? Colors.white70 : V3.textTertiary,
                    fontSize: 12,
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

class _ChannelTile extends StatelessWidget {
  const _ChannelTile({
    required this.channel,
    required this.epg,
    required this.favorite,
    required this.autofocus,
    required this.onPlay,
    required this.onToggleFavorite,
    required this.onProgrammes,
  });

  final LiveChannel channel;
  final EpgGuide epg;
  final bool favorite;
  final bool autofocus;
  final VoidCallback onPlay;
  final VoidCallback onToggleFavorite;
  final VoidCallback onProgrammes;

  @override
  Widget build(BuildContext context) {
    final nowNext = epg.nowNext(channel);
    final current = nowNext.current;
    final next = nowNext.next;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FocusRing(
        radius: 16,
        child: Material(
          color: V3.bgCard,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            autofocus: autofocus,
            onTap: onPlay,
            onLongPress: onProgrammes,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
              child: Row(
                children: [
                  _logo(),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                channel.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: V3.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (channel.lines.length > 1) ...[
                              const SizedBox(width: 8),
                              Text(
                                tr('{0} 条线路', [channel.lines.length]),
                                style: const TextStyle(
                                  color: V3.textTertiary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (current != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            '${_time(current.start)} ${current.title}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: V3.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          _progress(current),
                        ],
                        if (next != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            tr('下一节目 {0} {1}', [_time(next.start), next.title]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: V3.textTertiary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: tr('节目单'),
                    icon: const Icon(
                      Icons.list_alt_rounded,
                      color: V3.textTertiary,
                      size: 20,
                    ),
                    onPressed: onProgrammes,
                  ),
                  IconButton(
                    tooltip: favorite ? tr('取消收藏') : tr('收藏频道'),
                    icon: Icon(
                      favorite ? Icons.star_rounded : Icons.star_border_rounded,
                      color: favorite ? V3.rating : V3.textTertiary,
                      size: 20,
                    ),
                    onPressed: onToggleFavorite,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _progress(EpgProgramme current) {
    final total = current.stop.difference(current.start).inSeconds;
    final elapsed = DateTime.now().difference(current.start).inSeconds;
    final value = total <= 0 ? 0.0 : (elapsed / total).clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: value,
        minHeight: 3,
        backgroundColor: V3.bgTertiary,
        valueColor: const AlwaysStoppedAnimation(V3.accentSolid),
      ),
    );
  }

  Widget _logo() {
    const size = 44.0;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: V3.bgTertiary,
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Icon(
        Icons.live_tv_rounded,
        color: V3.textTertiary,
        size: 22,
      ),
    );
    if (channel.logo.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.network(
        channel.logo,
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _SubscriptionTile extends StatelessWidget {
  const _SubscriptionTile({
    required this.subscription,
    required this.refreshing,
    required this.onRefresh,
    required this.onRename,
    required this.onEditEpg,
    required this.onDelete,
  });

  final LiveSubscription subscription;
  final bool refreshing;
  final VoidCallback? onRefresh;
  final VoidCallback onRename;
  final VoidCallback onEditEpg;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final sub = subscription;
    final updated = sub.updatedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(sub.updatedAt)
        : null;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(sub.name, style: const TextStyle(color: V3.textPrimary)),
      subtitle: Text(
        [
          tr('{0} 个频道', [sub.channels.length]),
          if (sub.epgUrl.isNotEmpty) tr('含 EPG'),
          if (updated != null)
            tr('更新于 {0}-{1} {2}', [updated.month, updated.day, _time(updated)]),
          if (sub.error.isNotEmpty) sub.error,
        ].join(' · '),
        style: TextStyle(
          color: sub.error.isNotEmpty ? Colors.redAccent : V3.textTertiary,
          fontSize: 12,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (refreshing)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            IconButton(
              tooltip: sub.refreshable ? tr('刷新') : tr('导入的源不可刷新'),
              icon: const Icon(Icons.refresh_rounded, size: 20),
              color: V3.textSecondary,
              onPressed: onRefresh,
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, color: V3.textSecondary),
            onSelected: (value) {
              if (value == 'rename') {
                onRename();
              } else if (value == 'epg') {
                onEditEpg();
              } else {
                onDelete();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'rename', child: Text(tr('重命名'))),
              PopupMenuItem(value: 'epg', child: Text(tr('EPG 地址'))),
              PopupMenuItem(value: 'delete', child: Text(tr('删除'))),
            ],
          ),
        ],
      ),
    );
  }
}

class _AddUrlDialog extends StatefulWidget {
  const _AddUrlDialog();

  @override
  State<_AddUrlDialog> createState() => _AddUrlDialogState();
}

class _AddUrlDialogState extends State<_AddUrlDialog> {
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _epg = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _epg.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('添加直播订阅')),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _url,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: tr('订阅地址（M3U / TXT / JSON）'),
              hintText: 'https://…/live.m3u',
            ),
          ),
          TextField(
            controller: _name,
            decoration: InputDecoration(labelText: tr('名称（可选）')),
          ),
          TextField(
            controller: _epg,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: tr('EPG 地址（可选）'),
              hintText: 'https://…/epg.xml',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (
          name: _name.text,
          url: _url.text,
          epg: _epg.text,
        )),
        child: Text(tr('添加')),
      ),
    ],
  );
}

class _AddTextDialog extends StatefulWidget {
  const _AddTextDialog();

  @override
  State<_AddTextDialog> createState() => _AddTextDialogState();
}

class _AddTextDialogState extends State<_AddTextDialog> {
  final _name = TextEditingController();
  final _text = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('粘贴直播源')),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            decoration: InputDecoration(labelText: tr('名称（可选）')),
          ),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 6,
            maxLines: 12,
            decoration: InputDecoration(
              labelText: tr('M3U / TXT / JSON 内容'),
              alignLabelWithHint: true,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(context, (name: _name.text, text: _text.text)),
        child: Text(tr('导入')),
      ),
    ],
  );
}
