import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'music_models.dart';

/// 平台搜索（落雪本体内置的那部分）：音源脚本只解析播放地址，
/// 歌曲/歌单检索走各平台公开接口，产出的 musicInfo 与落雪格式一致。
/// 咪咕搜索接口已多次变更，暂不内置（脚本仍可解析其歌曲）。
class PlatformSearch {
  /// 平台搜索 JSON 响应上限：搜索结果正常几十 KB，
  /// 4MB 足够；超限抛 StateError 走现有搜索失败口径
  /// （全平台合并时该平台记空、单平台向上报错），
  /// 不把异常大响应整包读进内存再 jsonDecode。
  static const maxJsonBytes = 4 * 1024 * 1024;

  /// 歌单详情（全量歌曲）上限：大歌单几千首时网易/QQ 的
  /// 全量响应可超过搜索的 4MB，按搜索上限会误杀正常大
  /// 歌单；详情类单独放宽到 16MB，仍防异常大响应整包入内存。
  static const playlistMaxJsonBytes = 16 * 1024 * 1024;

  /// 带上限收集响应字节，累计超 [maxBytes] 立即抛 StateError。
  @visibleForTesting
  static Future<List<int>> collectJsonBytesLimited(
    Stream<List<int>> stream, {
    int maxBytes = maxJsonBytes,
  }) async {
    final bytes = <int>[];
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > maxBytes) {
        throw StateError('platform search response too large');
      }
      bytes.addAll(chunk);
    }
    return bytes;
  }

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  static Future<Object?> _getJson(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = maxJsonBytes,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.userAgentHeader, _ua);
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (response.contentLength > maxBytes) {
        throw StateError('platform search response too large');
      }
      final bytes = await collectJsonBytesLimited(response, maxBytes: maxBytes);
      var text = utf8.decode(bytes, allowMalformed: true).trim();
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start > 0 && end > start) text = text.substring(start, end + 1);
      return jsonDecode(text);
    } finally {
      client.close(force: true);
    }
  }

  static Map<String, Object?> _map(Object? value) =>
      value is Map ? Map<String, Object?>.from(value) : const {};
  static List<Object?> _list(Object? value) => value is List ? value : const [];
  static String _text(Object? value) => value?.toString() ?? '';
  static int _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse(_text(value)) ?? 0;

  static List<Map<String, Object?>> _types(List<String> qualities) => [
    for (final quality in qualities) {'type': quality, 'size': null},
  ];

  /// 按平台搜索歌曲。platform 为空表示全部平台并发合并。
  static Future<List<MusicSong>> search(
    String keyword, {
    String platform = '',
    int page = 1,
  }) async {
    if (platform.isNotEmpty) return _searchOne(platform, keyword, page);
    final results = await Future.wait([
      for (final item in ['wy', 'kw', 'kg', 'tx'])
        _searchOne(item, keyword, page).catchError((_) => <MusicSong>[]),
    ]);
    // 交错合并，各平台结果都露头。
    final merged = <MusicSong>[];
    var index = 0;
    while (results.any((list) => index < list.length)) {
      for (final list in results) {
        if (index < list.length) merged.add(list[index]);
      }
      index++;
    }
    return merged;
  }

  static Future<List<MusicSong>> _searchOne(
    String platform,
    String keyword,
    int page,
  ) => switch (platform) {
    'wy' => _searchWy(keyword, page),
    'kw' => _searchKw(keyword, page),
    'kg' => _searchKg(keyword, page),
    'tx' => _searchTx(keyword, page),
    _ => Future.value(const []),
  };

  static Future<Map<String, Object?>> _wySearch(
    String keyword,
    String type,
    int page,
  ) async {
    final data = _map(
      await _getJson(
        'https://music.163.com/api/cloudsearch/pc'
        '?s=${Uri.encodeQueryComponent(keyword)}&type=$type'
        '&offset=${(page - 1) * 30}&total=true&limit=30',
        headers: {'Referer': 'https://music.163.com/'},
      ),
    );
    final result = data['result'];
    if (result is! Map) throw StateError('wy search failed');
    return _map(result);
  }

  static Future<List<MusicSong>> _searchWy(String keyword, int page) async {
    final result = await _wySearch(keyword, '1', page);
    return [for (final item in _list(result['songs'])) _wySong(_map(item))];
  }

  static MusicSong _wySong(Map<String, Object?> song) {
    final album = _map(song['album'] ?? song['al']);
    final artists = _list(song['artists'] ?? song['ar']);
    final singer = artists.map((a) => _text(_map(a)['name'])).join('、');
    final img = _text(album['picUrl']);
    final types = _types(const ['128k', '320k', 'flac']);
    return MusicSong(
      source: 'wy',
      name: _text(song['name']),
      singer: singer,
      albumName: _text(album['name']),
      img: img,
      interval: _int(song['duration'] ?? song['dt']) ~/ 1000,
      musicInfo: {
        'name': _text(song['name']),
        'singer': singer,
        'source': 'wy',
        'songmid': song['id'],
        'albumId': album['id'],
        'albumName': _text(album['name']),
        'img': img,
        'types': types,
        '_types': {
          for (final t in types) t['type']: {'size': null},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static Future<List<MusicSong>> _searchKw(String keyword, int page) async {
    final url =
        'http://search.kuwo.cn/r.s?client=kt&all=${Uri.encodeQueryComponent(keyword)}'
        '&pn=${page - 1}&rn=30&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1'
        '&show_copyright_off=1&newver=1&ft=music&cluster=0&strategy=2012'
        '&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1';
    final data = _map(await _getJson(url));
    return [for (final item in _list(data['abslist'])) _kwSong(_map(item))];
  }

  static MusicSong _kwSong(Map<String, Object?> song) {
    final rid = _text(song['MUSICRID']).replaceFirst('MUSIC_', '');
    final pic = _text(song['web_albumpic_short']);
    final img = pic.isEmpty
        ? ''
        : 'https://img1.kuwo.cn/star/albumcover/${pic.replaceFirst(RegExp(r'^\d+/'), '500/')}';
    final types = _types(const ['128k', '320k', 'flac']);
    return MusicSong(
      source: 'kw',
      name: _text(song['NAME']),
      singer: _text(song['ARTIST']),
      albumName: _text(song['ALBUM']),
      img: img,
      interval: _int(song['DURATION']),
      musicInfo: {
        'name': _text(song['NAME']),
        'singer': _text(song['ARTIST']),
        'source': 'kw',
        'songmid': rid,
        'albumId': song['ALBUMID'],
        'albumName': _text(song['ALBUM']),
        'img': img,
        'types': types,
        '_types': {
          for (final t in types) t['type']: {'size': null},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static Future<List<MusicSong>> _searchKg(String keyword, int page) async {
    final url =
        'http://mobilecdn.kugou.com/api/v3/search/song?format=json'
        '&keyword=${Uri.encodeQueryComponent(keyword)}&page=$page'
        '&pagesize=30&showtype=1';
    final data = _map(await _getJson(url));
    final lists = _list(_map(data['data'])['info']);
    return [for (final item in lists) _kgSong(_map(item))];
  }

  static MusicSong _kgSong(Map<String, Object?> song) {
    String stripTags(String value) => value.replaceAll(RegExp(r'<[^>]+>'), '');
    final img = _text(
      _map(song['trans_param'])['union_cover'],
    ).replaceAll('{size}', '400');
    final types = <Map<String, Object?>>[
      {'type': '128k', 'size': song['filesize'], 'hash': song['hash']},
      if (_text(song['320hash']).isNotEmpty)
        {'type': '320k', 'size': song['320filesize'], 'hash': song['320hash']},
      if (_text(song['sqhash']).isNotEmpty)
        {'type': 'flac', 'size': song['sqfilesize'], 'hash': song['sqhash']},
    ];
    final name = stripTags(_text(song['songname']));
    final singer = stripTags(_text(song['singername']));
    final albumName = stripTags(_text(song['album_name']));
    return MusicSong(
      source: 'kg',
      name: name,
      singer: singer,
      albumName: albumName,
      img: img,
      interval: _int(song['duration']),
      musicInfo: {
        'name': name,
        'singer': singer,
        'source': 'kg',
        'songmid': song['hash'],
        'hash': song['hash'],
        'albumId': song['album_id'],
        'albumAudioId': song['album_audio_id'],
        'albumName': albumName,
        'img': img,
        'types': types,
        '_types': {
          for (final t in types)
            t['type']: {'size': t['size'], 'hash': t['hash']},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static Future<List<MusicSong>> _searchTx(String keyword, int page) async {
    final url =
        'https://c.y.qq.com/soso/fcgi-bin/client_search_cp?aggr=1&cr=1'
        '&flag_qc=0&p=$page&n=30&w=${Uri.encodeQueryComponent(keyword)}'
        '&format=json';
    final data = _map(
      await _getJson(url, headers: {'Referer': 'https://y.qq.com/'}),
    );
    final list = _list(_map(_map(data['data'])['song'])['list']);
    return [for (final item in list) _txSearchSong(_map(item))];
  }

  static MusicSong _txSearchSong(Map<String, Object?> song) {
    String stripTags(String value) => value.replaceAll(RegExp(r'<[^>]+>'), '');
    final singers = _list(song['singer']);
    final singer = singers
        .map((s) => stripTags(_text(_map(s)['name'])))
        .join('、');
    final albumMid = _text(song['albummid']);
    final img = albumMid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albumMid.jpg';
    final types = <Map<String, Object?>>[
      {'type': '128k', 'size': song['size128']},
      if (_int(song['size320']) > 0) {'type': '320k', 'size': song['size320']},
      if (_int(song['sizeflac']) > 0)
        {'type': 'flac', 'size': song['sizeflac']},
    ];
    final name = stripTags(_text(song['songname']));
    return MusicSong(
      source: 'tx',
      name: name,
      singer: singer,
      albumName: stripTags(_text(song['albumname'])),
      img: img,
      interval: _int(song['interval']),
      musicInfo: {
        'name': name,
        'singer': singer,
        'source': 'tx',
        'songmid': song['songmid'],
        'songId': song['songid'],
        'strMediaMid': song['strMediaMid'] ?? song['media_mid'],
        'albumMid': albumMid,
        'albumName': stripTags(_text(song['albumname'])),
        'img': img,
        'types': types,
        '_types': {
          for (final t in types) t['type']: {'size': t['size']},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static MusicSong _txSong(Map<String, Object?> song) {
    final album = _map(song['album']);
    final file = _map(song['file']);
    final singers = _list(song['singer']);
    final singer = singers.map((s) => _text(_map(s)['name'])).join('、');
    final albumMid = _text(album['mid']);
    final img = albumMid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albumMid.jpg';
    final types = <Map<String, Object?>>[
      {'type': '128k', 'size': file['size_128mp3']},
      if (_int(file['size_320mp3']) > 0)
        {'type': '320k', 'size': file['size_320mp3']},
      if (_int(file['size_flac']) > 0)
        {'type': 'flac', 'size': file['size_flac']},
    ];
    return MusicSong(
      source: 'tx',
      name: _text(song['name']),
      singer: singer,
      albumName: _text(album['name']),
      img: img,
      interval: _int(song['interval']),
      musicInfo: {
        'name': _text(song['name']),
        'singer': singer,
        'source': 'tx',
        'songmid': song['mid'],
        'songId': song['id'],
        'strMediaMid': file['media_mid'],
        'albumMid': albumMid,
        'albumName': _text(album['name']),
        'img': img,
        'types': types,
        '_types': {
          for (final t in types) t['type']: {'size': t['size']},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  /// 歌单搜索。platform 为空表示全部平台并发合并。
  static Future<List<RemotePlaylist>> searchPlaylists(
    String keyword, {
    String platform = '',
    int page = 1,
  }) async {
    if (platform.isNotEmpty) {
      return _searchPlaylistsOne(platform, keyword, page);
    }
    final results = await Future.wait([
      for (final item in ['wy', 'kw', 'kg', 'tx'])
        _searchPlaylistsOne(
          item,
          keyword,
          page,
        ).catchError((_) => <RemotePlaylist>[]),
    ]);
    final merged = <RemotePlaylist>[];
    var index = 0;
    while (results.any((list) => index < list.length)) {
      for (final list in results) {
        if (index < list.length) merged.add(list[index]);
      }
      index++;
    }
    return merged;
  }

  static Future<List<RemotePlaylist>> _searchPlaylistsOne(
    String platform,
    String keyword,
    int page,
  ) => switch (platform) {
    'wy' => _searchWyPlaylists(keyword, page),
    'kw' => _searchKwPlaylists(keyword, page),
    'kg' => _searchKgPlaylists(keyword, page),
    'tx' => _searchTxPlaylists(keyword, page),
    _ => Future.value(const []),
  };

  static Future<List<RemotePlaylist>> _searchWyPlaylists(
    String keyword,
    int page,
  ) async {
    final result = await _wySearch(keyword, '1000', page);
    return [
      for (final item in _list(result['playlists']))
        RemotePlaylist(
          source: 'wy',
          id: _text(_map(item)['id']),
          name: _text(_map(item)['name']),
          cover: _text(_map(item)['coverImgUrl']),
          count: _int(_map(item)['trackCount']),
          author: _text(_map(_map(item)['creator'])['nickname']),
        ),
    ];
  }

  static Future<List<RemotePlaylist>> _searchKwPlaylists(
    String keyword,
    int page,
  ) async {
    final url =
        'http://search.kuwo.cn/r.s?client=kt&all=${Uri.encodeQueryComponent(keyword)}'
        '&pn=${page - 1}&rn=30&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1'
        '&show_copyright_off=1&newver=1&ft=playlist&cluster=0&strategy=2012'
        '&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1';
    final data = _map(await _getJson(url));
    return [
      for (final item in _list(data['abslist']))
        RemotePlaylist(
          source: 'kw',
          id: _text(_map(item)['playlistid']),
          name: _text(_map(item)['name']),
          cover: _text(_map(item)['hts_pic']).isNotEmpty
              ? _text(_map(item)['hts_pic'])
              : _text(_map(item)['pic']),
          count: _int(_map(item)['songnum']),
          author: _text(_map(item)['nickname']),
        ),
    ];
  }

  static Future<List<RemotePlaylist>> _searchKgPlaylists(
    String keyword,
    int page,
  ) async {
    final url =
        'http://msearchretry.kugou.com/api/v3/search/special'
        '?keyword=${Uri.encodeQueryComponent(keyword)}&page=$page&pagesize=30'
        '&showtype=10&plat=2&version=7910&sver=2';
    final data = _map(await _getJson(url));
    return [
      for (final item in _list(_map(data['data'])['info']))
        RemotePlaylist(
          source: 'kg',
          id: _text(_map(item)['specialid']),
          name: _text(_map(item)['specialname']),
          cover: _text(_map(item)['imgurl']).replaceAll('{size}', '400'),
          count: _int(_map(item)['songcount']),
          author: _text(_map(item)['nickname']),
        ),
    ];
  }

  static Future<List<RemotePlaylist>> _searchTxPlaylists(
    String keyword,
    int page,
  ) async {
    final url =
        'https://c.y.qq.com/soso/fcgi-bin/client_music_search_songlist'
        '?page_no=${page - 1}&num_per_page=30'
        '&query=${Uri.encodeQueryComponent(keyword)}'
        '&remoteplace=txt.yqq.playlist&inCharset=utf8&outCharset=utf-8'
        '&format=json';
    final data = _map(
      await _getJson(url, headers: {'Referer': 'https://y.qq.com/'}),
    );
    return [
      for (final item in _list(_map(data['data'])['list']))
        RemotePlaylist(
          source: 'tx',
          id: _text(_map(item)['dissid']),
          name: _text(_map(item)['dissname']),
          cover: _text(_map(item)['imgurl']),
          count: _int(_map(item)['song_count'] ?? _map(item)['songnum']),
          author: _text(_map(_map(item)['creator'])['name']),
        ),
    ];
  }

  /// 平台歌单全部歌曲。
  static Future<List<MusicSong>> playlistSongs(RemotePlaylist playlist) =>
      switch (playlist.source) {
        'wy' => _wyPlaylistSongs(playlist.id),
        'kw' => _kwPlaylistSongs(playlist.id),
        'kg' => _kgPlaylistSongs(playlist),
        'tx' => _txPlaylistSongs(playlist.id),
        _ => Future.value(const []),
      };

  static Future<List<MusicSong>> _wyPlaylistSongs(String id) async {
    final data = _map(
      await _getJson(
        'https://music.163.com/api/v1/playlist/detail?id=$id',
        headers: {'Referer': 'https://music.163.com/'},
        maxBytes: playlistMaxJsonBytes,
      ),
    );
    final detail = _map(data['playlist']);
    final ids = [
      for (final item in _list(detail['trackIds'])) _int(_map(item)['id']),
    ].where((item) => item > 0).toList();
    if (ids.isEmpty) {
      return [for (final item in _list(detail['tracks'])) _wySong(_map(item))];
    }
    final byId = <int, MusicSong>{};
    for (var start = 0; start < ids.length; start += 500) {
      final batch = ids.sublist(
        start,
        start + 500 > ids.length ? ids.length : start + 500,
      );
      final songsData = _map(
        await _getJson(
          'https://music.163.com/api/song/detail'
          '?ids=${Uri.encodeQueryComponent(jsonEncode(batch))}',
          headers: {'Referer': 'https://music.163.com/'},
          maxBytes: playlistMaxJsonBytes,
        ),
      );
      for (final item in _list(songsData['songs'])) {
        final song = _wySong(_map(item));
        byId[_int(_map(item)['id'])] = song;
      }
    }
    final songs = [
      for (final trackId in ids)
        if (byId[trackId] != null) byId[trackId]!,
    ];
    if (songs.isNotEmpty) return songs;
    return [for (final item in _list(detail['tracks'])) _wySong(_map(item))];
  }

  static Future<List<MusicSong>> _kwPlaylistSongs(String id) async {
    final songs = <MusicSong>[];
    for (var page = 0; page < 20; page++) {
      final data = _map(
        await _getJson(
          'http://nplserver.kuwo.cn/pl.svc?op=getlistinfo&pid=$id'
          '&pn=$page&rn=100&encode=utf8&keyset=pl2012&identity=kuwo'
          '&pcmp4=1&vipver=MUSIC_9.0.5.0_W1&newver=1',
          maxBytes: playlistMaxJsonBytes,
        ),
      );
      final list = _list(data['musiclist']);
      songs.addAll([for (final item in list) _kwPlaylistSong(_map(item))]);
      if (list.length < 100 || songs.length >= _int(data['total'])) break;
    }
    return songs;
  }

  static MusicSong _kwPlaylistSong(Map<String, Object?> song) {
    final types = _types(const ['128k', '320k', 'flac']);
    final img = _text(song['albumpic']);
    return MusicSong(
      source: 'kw',
      name: _text(song['name']),
      singer: _text(song['artist']),
      albumName: _text(song['album']),
      img: img,
      interval: _int(song['duration']),
      musicInfo: {
        'name': _text(song['name']),
        'singer': _text(song['artist']),
        'source': 'kw',
        'songmid': _text(song['id']),
        'albumId': song['albumid'],
        'albumName': _text(song['album']),
        'img': img,
        'types': types,
        '_types': {
          for (final t in types) t['type']: {'size': null},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static Future<List<MusicSong>> _kgPlaylistSongs(
    RemotePlaylist playlist,
  ) async {
    final songs = <MusicSong>[];
    for (var page = 1; page <= 20; page++) {
      final data = _map(
        await _getJson(
          'http://mobilecdn.kugou.com/api/v3/special/song'
          '?specialid=${playlist.id}&page=$page&pagesize=100',
          maxBytes: playlistMaxJsonBytes,
        ),
      );
      final list = _list(_map(data['data'])['info']);
      songs.addAll([
        for (final item in list) _kgPlaylistSong(_map(item), playlist.cover),
      ]);
      if (list.length < 100 ||
          songs.length >= _int(_map(data['data'])['total'])) {
        break;
      }
    }
    return songs;
  }

  static MusicSong _kgPlaylistSong(Map<String, Object?> song, String cover) {
    final filename = _text(song['filename']);
    final split = filename.indexOf(' - ');
    final singer = split > 0 ? filename.substring(0, split) : '';
    final name = split > 0 ? filename.substring(split + 3) : filename;
    final types = <Map<String, Object?>>[
      {'type': '128k', 'size': song['filesize'], 'hash': song['hash']},
      if (_text(song['320hash']).isNotEmpty)
        {'type': '320k', 'size': song['320filesize'], 'hash': song['320hash']},
      if (_text(song['sqhash']).isNotEmpty)
        {'type': 'flac', 'size': song['sqfilesize'], 'hash': song['sqhash']},
    ];
    return MusicSong(
      source: 'kg',
      name: name,
      singer: singer,
      img: cover,
      interval: _int(song['duration']),
      musicInfo: {
        'name': name,
        'singer': singer,
        'source': 'kg',
        'songmid': song['hash'],
        'hash': song['hash'],
        'albumId': song['album_id'],
        'albumAudioId': song['album_audio_id'],
        'albumName': '',
        'img': cover,
        'types': types,
        '_types': {
          for (final t in types)
            t['type']: {'size': t['size'], 'hash': t['hash']},
        },
        'typeUrl': <String, Object?>{},
      },
    );
  }

  static Future<List<MusicSong>> _txPlaylistSongs(String id) async {
    final data = _map(
      await _getJson(
        'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg'
        '?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid=$id'
        '&format=json&g_tk=5381&loginUin=0&hostUin=0&inCharset=utf8'
        '&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0',
        headers: {'Referer': 'https://y.qq.com/'},
        maxBytes: playlistMaxJsonBytes,
      ),
    );
    final cdlist = _list(data['cdlist']);
    if (cdlist.isEmpty) return const [];
    return [
      for (final item in _list(_map(cdlist.first)['songlist']))
        _txSong(_map(item)),
    ];
  }
}
