import 'dart:async';

import 'package:flutter/foundation.dart';

import '../diary_service.dart';
import '../local_store.dart';
import 'music_models.dart';

/// 听歌本机状态：音源脚本、歌单、收藏、音质与播放模式，
/// 落 `users/<id>/music.json`（与小智同一套串行写入与用户隔离）。
class MusicStore extends ChangeNotifier {
  MusicStore(this.store);

  final LocalStore store;
  bool _loaded = false;
  Future<void> _queue = Future<void>.value();
  late final int _epoch = store.profileEpoch;

  List<LxSourceScript> scripts = [];
  List<MusicPlaylist> playlists = [];
  List<MusicSong> favorites = [];
  String quality = '320k';
  String playMode = 'sequence';

  String get _file => 'users/${store.profile.id}/music.json';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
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
      }
    } catch (_) {
      // 文件损坏按空状态启动，不阻塞听歌页。
    }
    notifyListeners();
  }

  void _save() {
    final snapshot = <String, Object?>{
      'scripts': [for (final script in scripts) script.toJson()],
      'playlists': [for (final playlist in playlists) playlist.toJson()],
      'favorites': [for (final song in favorites) song.toJson()],
      'quality': quality,
      'playMode': playMode,
    };
    _queue = _queue.then((_) async {
      if (store.locked || store.profileEpoch != _epoch) return;
      try {
        await store.files.write(_file, snapshot);
      } catch (error) {
        DiaryService.addThrottled(
          'music-store-write',
          '[存储] 听歌记录落盘失败，下次变更会带最新快照重试：$error',
        );
      }
    });
    notifyListeners();
  }

  void upsertScript(LxSourceScript script) {
    scripts = [
      script,
      for (final item in scripts)
        if (item.id != script.id) item,
    ];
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

  void setQuality(String value) {
    quality = value;
    _save();
  }

  void setPlayMode(String value) {
    playMode = value;
    _save();
  }
}
