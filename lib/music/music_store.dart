import 'dart:async';

import 'package:flutter/foundation.dart';

import '../diary_service.dart';
import '../local_store.dart';
import 'music_models.dart';

/// 听歌本机状态：音源脚本、歌单、收藏、音质与播放模式，
/// 落 `users/<id>/music.json`（串行写入与用户隔离）。
class MusicStore extends ChangeNotifier {
  MusicStore(this.store) {
    _epoch = store.profileEpoch;
    store.addListener(_onStoreChanged);
  }

  final LocalStore store;
  bool _loaded = false;
  bool _disposed = false;
  Future<void> _queue = Future<void>.value();
  late int _epoch;

  /// 备份恢复/同步/换机/切用户后 epoch 变化：重读 music.json，
  /// 否则页面拿着恢复前的旧歌单，保存时又被 epoch 守卫静默丢弃。
  void _onStoreChanged() {
    if (_disposed || store.profileEpoch == _epoch) return;
    _epoch = store.profileEpoch;
    _loaded = false;
    unawaited(load());
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_onStoreChanged);
    super.dispose();
  }

  List<LxSourceScript> scripts = [];
  List<MusicPlaylist> playlists = [];
  List<MusicSong> favorites = [];
  String quality = '320k';
  String playMode = 'sequence';

  /// 上次链接导入输入的音源地址，输入即自动保存，
  /// 导入失败/退出页面后回来不用重打。
  String lastSourceUrl = '';

  String get _file => 'users/${store.profile.id}/music.json';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    scripts = [];
    playlists = [];
    favorites = [];
    quality = '320k';
    playMode = 'sequence';
    lastSourceUrl = '';
    try {
      final raw = await store.files.read(_file);
      if (raw is Map) {
        final data = Map<String, Object?>.from(raw);
        scripts = [
          for (final item in data['scripts'] as List? ?? const [])
            if (item is Map)
              LxSourceScript.fromJson(Map<String, Object?>.from(item)),
        ];
        playlists = [
          for (final item in data['playlists'] as List? ?? const [])
            if (item is Map)
              MusicPlaylist.fromJson(Map<String, Object?>.from(item)),
        ];
        favorites = [
          for (final item in data['favorites'] as List? ?? const [])
            if (item is Map)
              MusicSong.fromJson(Map<String, Object?>.from(item)),
        ];
        quality = data['quality'] as String? ?? quality;
        playMode = data['playMode'] as String? ?? playMode;
        lastSourceUrl = data['lastSourceUrl'] as String? ?? '';
      }
    } catch (_) {
      // 文件损坏按空状态启动，不阻塞听歌页。
    }
    if (!_disposed) notifyListeners();
  }

  void _save() {
    final snapshot = <String, Object?>{
      'scripts': [for (final script in scripts) script.toJson()],
      'playlists': [for (final playlist in playlists) playlist.toJson()],
      'favorites': [for (final song in favorites) song.toJson()],
      'quality': quality,
      'playMode': playMode,
      'lastSourceUrl': lastSourceUrl,
    };
    final epoch = _epoch;
    final file = _file;
    _queue = _queue.then((_) async {
      // 快照属于保存时的 epoch：恢复/切用户后旧快照不能
      // 写回覆盖新数据（_epoch 已被重载更新，不能拿它比）。
      if (store.locked || store.profileEpoch != epoch) return;
      try {
        await store.files.write(file, snapshot);
      } catch (error) {
        DiaryService.addThrottled(
          'music-store-write',
          '[存储] 听歌记录落盘失败，下次变更会带最新快照重试：$error',
        );
      }
    });
    if (!_disposed) notifyListeners();
  }

  void upsertScript(LxSourceScript script) {
    // 同脚本重导（粘贴/文件）不丢已保存的来源地址与启用状态。
    final existing = scripts.where((item) => item.id == script.id).firstOrNull;
    final merged = existing == null
        ? script
        : script.copyWith(
            enabled: existing.enabled,
            sourceUrl: script.sourceUrl.isEmpty
                ? existing.sourceUrl
                : script.sourceUrl,
          );
    scripts = [
      merged,
      for (final item in scripts)
        if (item.id != script.id) item,
    ];
    if (merged.sourceUrl.isNotEmpty) lastSourceUrl = merged.sourceUrl;
    _save();
  }

  void setScriptEnabled(String id, bool enabled) {
    scripts = [
      for (final item in scripts)
        item.id == id ? item.copyWith(enabled: enabled) : item,
    ];
    _save();
  }

  void removeScript(String id) {
    scripts = [
      for (final item in scripts)
        if (item.id != id) item,
    ];
    _save();
  }

  List<LxSourceScript> scriptsFor(String platform, String action) => [
    for (final script in scripts)
      if (script.enabled && script.supports(platform, action)) script,
  ];

  bool isFavorite(MusicSong song) =>
      favorites.any((item) => item.key == song.key);

  void toggleFavorite(MusicSong song) {
    favorites = isFavorite(song)
        ? [
            for (final item in favorites)
              if (item.key != song.key) item,
          ]
        : [song, ...favorites];
    _save();
  }

  MusicPlaylist createPlaylist(String name) {
    final playlist = MusicPlaylist(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
    );
    playlists = [...playlists, playlist];
    _save();
    return playlist;
  }

  void removePlaylist(String id) {
    playlists = [
      for (final item in playlists)
        if (item.id != id) item,
    ];
    _save();
  }

  /// 加入歌单，返回是否新增（已存在返回 false）。
  bool addToPlaylist(String playlistId, MusicSong song) {
    var added = false;
    playlists = [
      for (final playlist in playlists)
        if (playlist.id == playlistId &&
            !playlist.songs.any((item) => item.key == song.key))
          () {
            added = true;
            return playlist.copyWith(songs: [...playlist.songs, song]);
          }()
        else
          playlist,
    ];
    if (added) _save();
    return added;
  }

  void removeFromPlaylist(String playlistId, MusicSong song) {
    playlists = [
      for (final playlist in playlists)
        playlist.id == playlistId
            ? playlist.copyWith(
                songs: [
                  for (final item in playlist.songs)
                    if (item.key != song.key) item,
                ],
              )
            : playlist,
    ];
    _save();
  }

  void setLastSourceUrl(String value) {
    final url = value.trim();
    if (url.isEmpty || url == lastSourceUrl) return;
    lastSourceUrl = url;
    _save();
  }

  void setQuality(String value) {
    quality = value;
    _save();
  }

  void setPlayMode(String value) {
    playMode = value;
    _save();
  }
}
