import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'music_models.dart';

/// 平台搜索（落雪本体内置的那部分）：音源脚本只解析播放地址，
/// 歌曲/歌单检索走各平台公开接口，产出的 musicInfo 与落雪格式一致。
/// 咪咕搜索接口已多次变更，暂不内置（脚本仍可解析其歌曲）。
class PlatformSearch {
  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  static Future<Object?> _getJson(
    String url, {
    Map<String, String> headers = const {},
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
      final text = await response.transform(utf8.decoder).join();
      return jsonDecode(text);
    } finally {
      client.close(force: true);
    }
  }

  static Future<Object?> _postForm(
    String url,
    Map<String, String> form, {
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.userAgentHeader, _ua);
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      headers.forEach(request.headers.set);
      request.write(
        form.entries
            .map(
              (e) =>
                  '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
            )
            .join('&'),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final text = await response.transform(utf8.decoder).join();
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

  static Future<List<MusicSong>> _searchWy(String keyword, int page) async {
    final data = _map(
      await _postForm(
        'https://music.163.com/api/search/get/web?csrf_token=',
        {
          's': keyword,
          'type': '1',
          'offset': '${(page - 1) * 30}',
          'total': 'true',
          'limit': '30',
        },
        headers: {'Referer': 'https://music.163.com/'},
      ),
    );
    final songs = _list(_map(data['result'])['songs']);
    return [for (final item in songs) _wySong(_map(item))];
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
        'https://songsearch.kugou.com/song_search_v2?keyword=${Uri.encodeQueryComponent(keyword)}'
        '&page=$page&pagesize=30&userid=-1&clientver=&platform=WebFilter'
        '&tag=em&filter=2&iscorrection=1&privilege_filter=0';
    final data = _map(await _getJson(url));
    final lists = _list(_map(data['data'])['lists']);
    return [for (final item in lists) _kgSong(_map(item))];
  }

  static MusicSong _kgSong(Map<String, Object?> song) {
    String stripTags(String value) => value.replaceAll(RegExp(r'<[^>]+>'), '');
    final img = _text(song['Image']).replaceAll('{size}', '400');
    final types = <Map<String, Object?>>[
      {'type': '128k', 'size': song['FileSize'], 'hash': song['FileHash']},
      if (_text(song['HQFileHash']).isNotEmpty)
        {
          'type': '320k',
          'size': song['HQFileSize'],
          'hash': song['HQFileHash'],
        },
      if (_text(song['SQFileHash']).isNotEmpty)
        {
          'type': 'flac',
          'size': song['SQFileSize'],
          'hash': song['SQFileHash'],
        },
    ];
    return MusicSong(
      source: 'kg',
      name: stripTags(_text(song['SongName'])),
      singer: stripTags(_text(song['SingerName'])),
      albumName: stripTags(_text(song['AlbumName'])),
      img: img,
      interval: _int(song['Duration']),
      musicInfo: {
        'name': stripTags(_text(song['SongName'])),
        'singer': stripTags(_text(song['SingerName'])),
        'source': 'kg',
        'songmid': song['FileHash'],
        'hash': song['FileHash'],
        'albumId': song['AlbumID'],
        'albumAudioId': song['MixSongID'],
        'albumName': stripTags(_text(song['AlbumName'])),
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
        'https://c.y.qq.com/soso/fcgi-bin/client_search_cp?ct=24&qqmusic_ver=1298'
        '&new_json=1&remoteplace=txt.yqq.song&t=0&aggr=1&cr=1&catZhida=1'
        '&lossless=0&flag_qc=0&p=$page&n=30&w=${Uri.encodeQueryComponent(keyword)}'
        '&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8'
        '&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0';
    final data = _map(
      await _getJson(url, headers: {'Referer': 'https://y.qq.com/'}),
    );
    final list = _list(_map(_map(data['data'])['song'])['list']);
    return [for (final item in list) _txSong(_map(item))];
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

  /// 网易云歌单搜索。
  static Future<List<RemotePlaylist>> searchWyPlaylists(
    String keyword, {
    int page = 1,
  }) async {
    final data = _map(
      await _postForm(
        'https://music.163.com/api/search/get/web?csrf_token=',
        {
          's': keyword,
          'type': '1000',
          'offset': '${(page - 1) * 30}',
          'total': 'true',
          'limit': '30',
        },
        headers: {'Referer': 'https://music.163.com/'},
      ),
    );
    final playlists = _list(_map(data['result'])['playlists']);
    return [
      for (final item in playlists)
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

  static Future<List<MusicSong>> wyPlaylistSongs(String id) async {
    final data = _map(
      await _getJson(
        'https://music.163.com/api/playlist/detail?id=$id',
        headers: {'Referer': 'https://music.163.com/'},
      ),
    );
    final tracks = _list(_map(data['result'])['tracks']);
    return [for (final item in tracks) _wySong(_map(item))];
  }
}
