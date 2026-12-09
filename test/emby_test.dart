import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/emby.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalizes Emby server addresses', () {
    expect(
      normalizeEmbyBaseUrl('192.168.1.10:8096/emby/'),
      'http://192.168.1.10:8096',
    );
    expect(
      normalizeEmbyBaseUrl('https://example.com/media/emby'),
      'https://example.com/media',
    );
    expect(
      () => normalizeEmbyBaseUrl('ftp://example.com'),
      throwsA(isA<EmbyFailure>()),
    );
  });

  test('source id is stable and valid', () {
    final id = embySourceId('http://192.168.1.10:8096', 'jordan');
    expect(id, embySourceId('http://192.168.1.10:8096', 'jordan'));
    expect(validSourceId(id), isTrue);
    expect(id.length, lessThanOrEqualTo(32));
  });

  test('server exposes a browsable source site', () {
    const server = EmbyServer(
      id: 'emby-test',
      name: '家庭影院',
      baseUrl: 'http://192.168.1.10:8096',
      username: 'jordan',
      userId: 'user-1',
      token: 'token',
    );
    expect(server.site.name, '家庭影院');
    expect(server.site.pagedSearch, isTrue);
    expect(server.site.recommends, isTrue);
    expect(EmbyServer.fromJson(server.toJson()).token, 'token');
  });

  test('playback plan parses external subtitles', () {
    final plan = PlaybackPlan.fromJson({
      'url': 'https://example.com/video',
      'subtitles': [
        {
          'url': 'https://example.com/subtitle.srt',
          'title': '简体中文',
          'language': 'zh',
          'codec': 'srt',
          'isDefault': true,
        },
        {'url': ''},
      ],
    });
    expect(plan.subtitles, hasLength(1));
    expect(plan.subtitles.single.language, 'zh');
    expect(plan.subtitles.single.isDefault, isTrue);
  });

  test(
    'authenticates and maps library, detail, playback and progress',
    () async {
      final requests = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests.add('${request.method} ${request.uri.path}');
        await utf8.decoder.bind(request).join();
        request.response.headers.contentType = ContentType.json;
        final path = request.uri.path;
        final Object body;
        if (path.endsWith('/Users/AuthenticateByName')) {
          body = {
            'AccessToken': 'token-1',
            'User': {'Id': 'user-1', 'Name': 'jordan'},
          };
        } else if (path.endsWith('/System/Info')) {
          body = {'ServerName': '家庭影院'};
        } else if (path.endsWith('/Views')) {
          body = {
            'Items': [
              {'Id': 'lib-1', 'Name': '电影', 'CollectionType': 'movies'},
            ],
          };
        } else if (path.endsWith('/Items/movie-1')) {
          body = {
            'Id': 'movie-1',
            'Name': '测试电影',
            'Type': 'Movie',
            'Overview': '简介',
            'Genres': ['剧情'],
            'ImageTags': {'Primary': 'tag-1'},
          };
        } else if (path.endsWith('/Items')) {
          body = {
            'TotalRecordCount': 1,
            'Items': [
              {
                'Id': 'movie-1',
                'Name': '测试电影',
                'Type': 'Movie',
                'Genres': ['剧情'],
                'ImageTags': {'Primary': 'tag-1'},
              },
            ],
          };
        } else if (path.endsWith('/PlaybackInfo')) {
          body = {
            'PlaySessionId': 'play-1',
            'MediaSources': [
              {
                'Id': 'source-1',
                'SupportsDirectPlay': true,
                'MediaStreams': [
                  {'Type': 'Video', 'Height': 1080},
                  {
                    'Type': 'Subtitle',
                    'Index': 2,
                    'Codec': 'srt',
                    'Language': 'zh',
                    'DisplayTitle': '简体中文',
                    'IsExternal': true,
                    'IsDefault': true,
                  },
                ],
              },
            ],
          };
        } else {
          body = <String, dynamic>{};
        }
        request.response.write(jsonEncode(body));
        await request.response.close();
      });

      final directory = await Directory.systemTemp.createTemp('emby-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = EmbyService();
      await service.load(directory);
      final added = await service.addServer(
        name: '',
        address: '127.0.0.1:${server.port}',
        username: 'jordan',
        password: 'secret',
      );
      expect(added.name, '家庭影院');
      expect((await service.categories(added.id)).map((item) => item.name), [
        '全部',
        '电影',
      ]);
      final page = await service.catalog(added.id, category: 'lib-1');
      expect(page.items.single.title, '测试电影');
      expect(page.items.single.cover, 'emby-image:movie-1:Primary:tag-1');
      final detail = await service.detail(page.items.single);
      expect(detail.episodes, hasLength(1));
      final plan = await service.resolve(detail.drama, detail.episodes.single);
      expect(plan.url, contains('/emby/Videos/movie-1/stream'));
      expect(plan.url, contains('static=true'));
      expect(plan.subtitles.single.url, contains('/Subtitles/2/Stream.srt'));
      await service.reportProgress(
        plan,
        position: 42,
        duration: 100,
        paused: false,
      );
      await service.release(plan.session);
      expect(requests, contains('POST /emby/Sessions/Playing'));
      expect(requests, contains('POST /emby/Sessions/Playing/Progress'));
      expect(requests, contains('POST /emby/Sessions/Playing/Stopped'));
    },
  );
}
