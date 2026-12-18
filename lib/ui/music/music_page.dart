import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../music/music_models.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../../music/platform_search.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../v3/v3_chips.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/page_header.dart';
import 'music_player_page.dart';

/// 听歌页：搜索（歌曲/网易歌单）、本地歌单与收藏、落雪音源导入管理。
class MusicPage extends StatefulWidget {
  const MusicPage({super.key, required this.store});

  final LocalStore store;

  @override
  State<MusicPage> createState() => _MusicPageState();
}

class _MusicPageState extends State<MusicPage>
    with SingleTickerProviderStateMixin {
  late final MusicStore _music = MusicStore(widget.store);
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final _keyword = TextEditingController();
  String _platform = '';
  bool _playlistMode = false;
  bool _searching = false;
  String? _searchError;
  List<MusicSong> _results = [];
  List<RemotePlaylist> _remotePlaylists = [];

  MusicPlayer get _player => MusicPlayer.instance;
  AppRepository get _repository => AppScope.of(context).repository;

  @override
  void initState() {
    super.initState();
    unawaited(_music.load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _player.bind(_repository, _music);
  }

  @override
  void dispose() {
    _tabs.dispose();
    _keyword.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _search() async {
    final keyword = _keyword.text.trim();
    if (keyword.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      if (_playlistMode) {
        _remotePlaylists = await PlatformSearch.searchPlaylists(
          keyword,
          platform: _platform,
        );
        _results = [];
      } else {
        _results = await PlatformSearch.search(keyword, platform: _platform);
        _remotePlaylists = [];
      }
      if (_results.isEmpty && _remotePlaylists.isEmpty) {
        _searchError = tr('没有找到结果');
      }
    } catch (_) {
      _searchError = tr('搜索失败，请检查网络后重试');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // TV/pad 遥控接页键逐格走（残留 P1：音乐主页此前无
    // handler，长列表靠全局遍历折叠处卡死、串相邻 tab）；
    // 手机/PC 窗口不接。搜索框左右移光标由 remotePageKey
    // 内 textFieldKeepsKey 保护。
    final form = AppScope.formFactorOf(context);
    final remote = form == FormFactor.television || form == FormFactor.pad;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          remote ? remotePageKey(context, event) : KeyEventResult.ignored,
      child: Scaffold(
        backgroundColor: V3.bgPrimary,
        body: SafeArea(
          bottom: false,
          child: ListenableBuilder(
            listenable: Listenable.merge([_music, _player, _tabs]),
        builder: (context, _) => Column(
          children: [
            PageHeader(title: tr('听歌')),
            TabBar(
              controller: _tabs,
              labelStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
              unselectedLabelStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
              labelColor: V3.textPrimary,
              unselectedLabelColor: V3.textTertiary,
              indicatorColor: V3.accentSolid,
              tabs: [
                Tab(text: tr('搜索')),
                Tab(text: tr('歌单')),
                Tab(text: tr('音源')),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  // 遥控形态相邻 tab 页会被预构建，不排除方向
                  // 键候选会串到屏外相邻页（下载页同口径）。
                  for (final (index, tab) in [
                    _searchTab(),
                    _playlistsTab(),
                    _sourcesTab(),
                  ].indexed)
                    if (remote)
                      ExcludeFocus(
                        excluding: index != _tabs.index,
                        child: tab,
                      )
                    else
                      tab,
                ],
              ),
            ),
            if (_player.hasCurrent) _miniBar(),
          ],
        ),
          ),
        ),
      ),
    );
  }

  Widget _miniBar() {
    final song = _player.current!;
    return InkWell(
      onTap: () => openPage<void>(
        context,
        (_) => MusicPlayerPage(store: widget.store, music: _music),
      ),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: V3.bgCard,
          borderRadius: BorderRadius.circular(V3.radiusCard),
          border: Border.all(color: V3.borderDefault),
        ),
        child: Row(
          children: [
            _cover(song.img, 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    _player.error ?? song.singer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            if (_player.loading)
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              IconButton(
                icon: Icon(
                  _player.playing
                      ? Icons.pause_circle_filled
                      : Icons.play_circle_filled,
                  color: V3.accentSolid,
                  size: 36,
                ),
                onPressed: () => unawaited(_player.toggle()),
              ),
            IconButton(
              icon: const Icon(Icons.skip_next, color: V3.textSecondary),
              onPressed: () => unawaited(_player.next()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cover(String url, double size) => ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: url.isEmpty
        ? Container(
            width: size,
            height: size,
            color: V3.bgTertiary,
            child: const Icon(Icons.music_note, color: V3.textTertiary),
          )
        : Image.network(
            url,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 3).round(),
            errorBuilder: (_, _, _) => Container(
              width: size,
              height: size,
              color: V3.bgTertiary,
              child: const Icon(Icons.music_note, color: V3.textTertiary),
            ),
          ),
  );

  // ---- 搜索 ----

  Widget _searchTab() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: FormTextField(
                controller: _keyword,
                decoration: InputDecoration(
                  hintText: tr('搜索歌曲、歌手'),
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                ),
                onSubmitted: (_) => unawaited(_search()),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _searching ? null : () => unawaited(_search()),
              child: Text(tr('搜索')),
            ),
          ],
        ),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          spacing: 8,
          children: [
            V3Chip(
              label: tr('歌曲'),
              selected: !_playlistMode,
              onTap: () => setState(() => _playlistMode = false),
            ),
            V3Chip(
              label: tr('歌单'),
              selected: _playlistMode,
              onTap: () => setState(() => _playlistMode = true),
            ),
            const SizedBox(width: 8),
            V3Chip(
              label: tr('全部'),
              selected: _platform.isEmpty,
              onTap: () => setState(() => _platform = ''),
            ),
            for (final entry in musicPlatforms.entries)
              if (entry.key != 'mg')
                V3Chip(
                  label: entry.value,
                  selected: _platform == entry.key,
                  onTap: () => setState(() => _platform = entry.key),
                ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Expanded(child: _searchBody()),
    ],
  );

  Widget _searchBody() {
    if (_searching) return const Center(child: CircularProgressIndicator());
    if (_searchError != null) {
      return Center(
        child: Text(
          _searchError!,
          style: const TextStyle(color: V3.textTertiary),
        ),
      );
    }
    if (_playlistMode) {
      if (_remotePlaylists.isEmpty) return _emptyHint();
      return ListView.builder(
        itemCount: _remotePlaylists.length,
        itemBuilder: (context, index) {
          final playlist = _remotePlaylists[index];
          return ListTile(
            leading: _cover(playlist.cover, 48),
            title: Text(
              playlist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: V3.textPrimary),
            ),
            subtitle: Text(
              tr('{0} 首 · {1} · {2}', [
                playlist.count,
                musicPlatforms[playlist.source] ?? playlist.source,
                playlist.author,
              ]),
              style: const TextStyle(color: V3.textTertiary, fontSize: 12),
            ),
            onTap: () => unawaited(_openRemotePlaylist(playlist)),
          );
        },
      );
    }
    if (_results.isEmpty) return _emptyHint();
    return _songList(_results);
  }

  Widget _emptyHint() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        _music.scripts.isEmpty ? tr('先到「音源」导入落雪音源脚本，再搜索播放') : tr('输入关键词搜索歌曲'),
        textAlign: TextAlign.center,
        style: const TextStyle(color: V3.textTertiary),
      ),
    ),
  );

  Future<void> _openRemotePlaylist(RemotePlaylist playlist) async {
    try {
      final songs = await PlatformSearch.playlistSongs(playlist);
      if (!mounted) return;
      if (songs.isEmpty) {
        _toast(tr('歌单加载失败'));
        return;
      }
      await openPage<void>(
        context,
        (_) => _PlaylistSongsPage(
          title: playlist.name,
          songs: songs,
          music: _music,
          player: _player,
          onSave: () {
            final created = _music.createPlaylist(playlist.name);
            for (final song in songs) {
              _music.addToPlaylist(created.id, song);
            }
            _toast(tr('已保存到我的歌单'));
          },
        ),
      );
    } catch (_) {
      _toast(tr('歌单加载失败'));
    }
  }

  Widget _songList(List<MusicSong> songs) => ListView.builder(
    itemCount: songs.length,
    itemBuilder: (context, index) => _songTile(
      songs[index],
      () => unawaited(_player.playQueue(songs, index)),
    ),
  );

  Widget _songTile(MusicSong song, VoidCallback onPlay) {
    final active = _player.current?.key == song.key;
    return ListTile(
      leading: _cover(song.img, 48),
      title: Text(
        song.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: active ? V3.accentSolid : V3.textPrimary,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(
        [
          song.singer,
          if (song.albumName.isNotEmpty) song.albumName,
          song.platformName,
          if (song.durationText.isNotEmpty) song.durationText,
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: V3.textTertiary, fontSize: 12),
      ),
      trailing: PopupMenuButton<String>(
        icon: const Icon(Icons.more_vert, color: V3.textTertiary),
        onSelected: (value) {
          if (value == 'favorite') {
            _music.toggleFavorite(song);
            _toast(_music.isFavorite(song) ? tr('已收藏') : tr('已取消收藏'));
          } else if (value == 'playlist') {
            unawaited(_pickPlaylist(song));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'favorite',
            child: Text(_music.isFavorite(song) ? tr('取消收藏') : tr('收藏')),
          ),
          PopupMenuItem(value: 'playlist', child: Text(tr('加入歌单'))),
        ],
      ),
      onTap: onPlay,
    );
  }

  Future<void> _pickPlaylist(MusicSong song) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      builder: (context) {
        // 歌单多时原 Column 罗列溢出屏外、遥控够不到底部，
        // 且无 autofocus 打开不知焦点在哪（283 自审 P0
        // 同类）。限高可滚动列表 + 遥控形态 autofocus 首项
        // + remotePageKey 逐格（240 放宽/先滚再找，下键
        // 不在折叠处卡死）；手机/PC 触摸鼠标不变。
        final remote =
            AppScope.televisionOf(context) ||
            AppScope.formFactorOf(context) == FormFactor.pad;
        return SafeArea(
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) => remote
                ? remotePageKey(context, event)
                : KeyEventResult.ignored,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.7,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    autofocus: remote,
                    leading: const Icon(Icons.add),
                    title: Text(tr('新建歌单')),
                    onTap: () => Navigator.pop(context, ''),
                  ),
                  for (final playlist in _music.playlists)
                    ListTile(
                      leading: const Icon(Icons.queue_music),
                      title: Text(playlist.name),
                      subtitle: Text(tr('{0} 首', [playlist.songs.length])),
                      onTap: () => Navigator.pop(context, playlist.id),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    var playlistId = chosen;
    if (playlistId.isEmpty) {
      final name = await _promptText(tr('新建歌单'), tr('歌单名称'));
      if (name == null || name.trim().isEmpty) return;
      playlistId = _music.createPlaylist(name.trim()).id;
    }
    _toast(
      _music.addToPlaylist(playlistId, song) ? tr('已加入歌单') : tr('歌单里已有这首歌'),
    );
  }

  Future<String?> _promptText(
    String title,
    String hint, {
    String initial = '',
    ValueChanged<String>? onChanged,
  }) async {
    final controller = TextEditingController(text: initial);
    // 输入即自动保存（防抖落盘）：取消/导入失败也不用重打地址。
    Timer? debounce;
    void changed(String value) {
      if (onChanged == null) return;
      debounce?.cancel();
      debounce = Timer(
        const Duration(milliseconds: 500),
        () => onChanged(value),
      );
    }

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: FormTextField(
          controller: controller,
          autofocus: true,
          url: onChanged != null,
          decoration: InputDecoration(hintText: hint),
          onChanged: changed,
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('确定')),
          ),
        ],
      ),
    );
    debounce?.cancel();
    // 关弹窗时把最后输入 flush 落盘，不等防抖。
    if (controller.text.trim().isNotEmpty) onChanged?.call(controller.text);
    return result;
  }

  // ---- 歌单 ----

  Widget _playlistsTab() => ListView(
    padding: const EdgeInsets.symmetric(vertical: 8),
    children: [
      ListTile(
        leading: const Icon(Icons.favorite, color: V3.accentSolid),
        title: Text(tr('我的收藏'), style: const TextStyle(color: V3.textPrimary)),
        subtitle: Text(
          tr('{0} 首', [_music.favorites.length]),
          style: const TextStyle(color: V3.textTertiary, fontSize: 12),
        ),
        onTap: () => openPage<void>(
          context,
          (_) => _PlaylistSongsPage(
            title: tr('我的收藏'),
            songs: _music.favorites,
            music: _music,
            player: _player,
          ),
        ),
      ),
      for (final playlist in _music.playlists)
        ListTile(
          leading: const Icon(Icons.queue_music, color: V3.textSecondary),
          title: Text(
            playlist.name,
            style: const TextStyle(color: V3.textPrimary),
          ),
          subtitle: Text(
            tr('{0} 首', [playlist.songs.length]),
            style: const TextStyle(color: V3.textTertiary, fontSize: 12),
          ),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline, color: V3.textTertiary),
            onPressed: () => _music.removePlaylist(playlist.id),
          ),
          onTap: () => openPage<void>(
            context,
            (_) => _PlaylistSongsPage(
              title: playlist.name,
              songs: playlist.songs,
              music: _music,
              player: _player,
              playlistId: playlist.id,
            ),
          ),
        ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: OutlinedButton.icon(
          icon: const Icon(Icons.add),
          label: Text(tr('新建歌单')),
          onPressed: () async {
            final name = await _promptText(tr('新建歌单'), tr('歌单名称'));
            if (name != null && name.trim().isNotEmpty) {
              _music.createPlaylist(name.trim());
            }
          },
        ),
      ),
    ],
  );

  // ---- 音源 ----

  Widget _sourcesTab() {
    final admin = widget.store.profile.admin;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          tr('兼容落雪音乐（LX Music）自定义音源脚本。脚本可访问任意公网网站，请只导入你信任的来源。'),
          style: const TextStyle(color: V3.textTertiary, fontSize: 14),
        ),
        const SizedBox(height: 12),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.content_paste),
                label: Text(tr('粘贴脚本')),
                onPressed: admin ? () => unawaited(_importPaste()) : null,
              ),
            ),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.link),
                label: Text(tr('链接导入')),
                onPressed: admin ? () => unawaited(_importUrl()) : null,
              ),
            ),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.folder_open),
                label: Text(tr('文件导入')),
                onPressed: admin ? () => unawaited(_importFile()) : null,
              ),
            ),
          ],
        ),
        if (!admin)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              tr('仅管理员可导入音源'),
              style: const TextStyle(color: V3.textTertiary, fontSize: 12),
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text(tr('音质'), style: const TextStyle(color: V3.textPrimary)),
            const SizedBox(width: 12),
            for (final quality in musicQualities)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: V3Chip(
                  label: quality,
                  selected: _music.quality == quality,
                  onTap: () => _music.setQuality(quality),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (_music.scripts.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              tr('还没有音源脚本'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: V3.textTertiary),
            ),
          ),
        for (final script in _music.scripts)
          Card(
            color: V3.bgCard,
            child: ListTile(
              title: Text(
                script.name,
                style: const TextStyle(color: V3.textPrimary),
              ),
              subtitle: Text(
                [
                  if (script.version.isNotEmpty) 'v${script.version}',
                  if (script.author.isNotEmpty) script.author,
                  script.platformSummary,
                  if (script.sourceUrl.isNotEmpty) script.sourceUrl,
                ].join(' · '),
                style: const TextStyle(color: V3.textTertiary, fontSize: 12),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: script.enabled,
                    onChanged: (value) =>
                        _music.setScriptEnabled(script.id, value),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline,
                      color: V3.textTertiary,
                    ),
                    onPressed: admin
                        ? () => _music.removeScript(script.id)
                        : null,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _importScript(String script, {String sourceUrl = ''}) async {
    if (script.trim().isEmpty) return;
    try {
      final result = await _repository.lxInit(script);
      final info = result['info'] is Map
          ? Map<String, Object?>.from(result['info'] as Map)
          : const <String, Object?>{};
      _music.upsertScript(
        LxSourceScript(
          id: '${result['id']}',
          name: '${info['name'] ?? tr('未命名音源')}',
          version: '${info['version'] ?? ''}',
          author: '${info['author'] ?? ''}',
          description: '${info['description'] ?? ''}',
          script: script,
          sourceUrl: sourceUrl,
          sources: result['sources'] is Map
              ? {
                  for (final entry in (result['sources'] as Map).entries)
                    '${entry.key}': entry.value is Map
                        ? Map<String, Object?>.from(entry.value as Map)
                        : <String, Object?>{},
                }
              : const {},
        ),
      );
      _toast(tr('音源导入成功'));
    } catch (failure) {
      _toast(failure is AppFailure ? failure.message : '$failure');
    }
  }

  Future<void> _importPaste() async {
    final controller = TextEditingController();
    final script = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('粘贴音源脚本')),
        content: SizedBox(
          width: 520,
          child: FormTextField(
            controller: controller,
            autofocus: true,
            multiline: true,
            decoration: InputDecoration(hintText: tr('把落雪音源脚本全文粘贴到这里')),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('导入')),
          ),
        ],
      ),
    );
    if (script != null) await _importScript(script);
  }

  Future<void> _importUrl() async {
    final url = await _promptText(
      tr('链接导入'),
      tr('音源脚本链接'),
      initial: _music.lastSourceUrl,
      onChanged: _music.setLastSourceUrl,
    );
    if (url == null || url.trim().isEmpty) return;
    // 确认即先保存地址，下载/导入失败下次打开还在。
    _music.setLastSourceUrl(url);
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final request = await client.getUrl(Uri.parse(url.trim()));
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
        final script = await response.transform(utf8.decoder).join();
        await _importScript(script, sourceUrl: url.trim());
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      _toast(tr('下载音源脚本失败'));
    }
  }

  Future<void> _importFile() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['js', 'txt'],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      await _importScript(utf8.decode(bytes));
    } catch (_) {
      _toast(tr('读取音源文件失败'));
    }
  }
}

/// 歌单歌曲列表（本地歌单/收藏/平台歌单共用）。
class _PlaylistSongsPage extends StatelessWidget {
  const _PlaylistSongsPage({
    required this.title,
    required this.songs,
    required this.music,
    required this.player,
    this.playlistId,
    this.onSave,
  });

  final String title;
  final List<MusicSong> songs;
  final MusicStore music;
  final MusicPlayer player;
  final String? playlistId;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final remote = form == FormFactor.television || form == FormFactor.pad;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          remote ? remotePageKey(context, event) : KeyEventResult.ignored,
      child: Scaffold(
        backgroundColor: V3.bgPrimary,
        body: SafeArea(
          child: Column(
        children: [
          PageHeader(
            title: title,
            actions: [
              if (onSave != null)
                IconButton(
                  icon: const Icon(Icons.bookmark_add_outlined),
                  tooltip: tr('保存到我的歌单'),
                  onPressed: onSave,
                ),
              if (songs.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.play_arrow),
                  tooltip: tr('播放全部'),
                  onPressed: () => unawaited(player.playQueue(songs, 0)),
                ),
            ],
          ),
          Expanded(
            child: songs.isEmpty
                ? Center(
                    child: Text(
                      tr('歌单是空的'),
                      style: const TextStyle(color: V3.textTertiary),
                    ),
                  )
                : ListenableBuilder(
                    listenable: player,
                    builder: (context, _) => ListView.builder(
                      itemCount: songs.length,
                      itemBuilder: (context, index) {
                        final song = songs[index];
                        final active = player.current?.key == song.key;
                        return ListTile(
                          leading: Text(
                            '${index + 1}',
                            style: const TextStyle(color: V3.textTertiary),
                          ),
                          title: Text(
                            song.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: active ? V3.accentSolid : V3.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            '${song.singer} · ${song.platformName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: V3.textTertiary,
                              fontSize: 12,
                            ),
                          ),
                          trailing: playlistId == null
                              ? null
                              : IconButton(
                                  icon: const Icon(
                                    Icons.remove_circle_outline,
                                    color: V3.textTertiary,
                                  ),
                                  onPressed: () => music.removeFromPlaylist(
                                    playlistId!,
                                    song,
                                  ),
                                ),
                          onTap: () =>
                              unawaited(player.playQueue(songs, index)),
                        );
                      },
                    ),
                  ),
          ),
        ],
          ),
        ),
      ),
    );
  }
}
