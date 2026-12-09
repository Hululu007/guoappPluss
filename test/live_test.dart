import 'dart:convert';

import 'package:duanju_app/live/live_epg.dart';
import 'package:duanju_app/live/live_models.dart';
import 'package:duanju_app/live/live_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('M3U 解析', () {
    const m3u = '''
#EXTM3U x-tvg-url="https://example.com/epg.xml,https://example.com/epg2.xml"
#EXTINF:-1 tvg-id="cctv1" tvg-logo="https://example.com/cctv1.png" group-title="央视",CCTV-1 综合
https://example.com/cctv1.m3u8
#EXTINF:-1 tvg-id="cctv1" group-title="央视",CCTV-1 综合
https://backup.example.com/cctv1.m3u8|User-Agent=CustomUA&Referer=https://example.com/
#EXTINF:-1 group-title="卫视;高清",湖南卫视
#EXTVLCOPT:http-user-agent=VlcUA
https://example.com/hunan.m3u8
#EXTINF:-1 tvg-name="无名台",
https://example.com/noname.m3u8
''';

    test('频道/分组/台标/tvg-id 与 EPG 头', () {
      final playlist = parseLivePlaylist(m3u);
      expect(playlist.epgUrls, [
        'https://example.com/epg.xml',
        'https://example.com/epg2.xml',
      ]);
      expect(playlist.channels, hasLength(3));
      final cctv = playlist.channels.first;
      expect(cctv.name, 'CCTV-1 综合');
      expect(cctv.group, '央视');
      expect(cctv.logo, 'https://example.com/cctv1.png');
      expect(cctv.tvgId, 'cctv1');
    });

    test('同名合并多线路，管道头解析', () {
      final cctv = parseLivePlaylist(m3u).channels.first;
      expect(cctv.lines, hasLength(2));
      expect(cctv.lines[1].url, 'https://backup.example.com/cctv1.m3u8');
      expect(cctv.lines[1].headers['User-Agent'], 'CustomUA');
      expect(cctv.lines[1].headers['Referer'], 'https://example.com/');
    });

    test('多分组只进第一个，EXTVLCOPT 头生效，tvg-name 兜底', () {
      final channels = parseLivePlaylist(m3u).channels;
      final hunan = channels[1];
      expect(hunan.group, '卫视');
      expect(hunan.lines.single.headers['User-Agent'], 'VlcUA');
      expect(channels[2].name, '无名台');
    });
  });

  group('TXT 解析', () {
    const txt = '''
央视,#genre#
CCTV-1,https://example.com/cctv1.m3u8
CCTV-1,https://backup.example.com/cctv1.m3u8
CCTV-2,https://example.com/cctv2.m3u8#https://backup.example.com/cctv2.m3u8
卫视,#genre#
湖南卫视,https://example.com/hunan.m3u8
坏行没有逗号
无效,not-a-url
''';

    test('分组与同名多线路合并', () {
      final channels = parseLivePlaylist(txt).channels;
      expect(channels, hasLength(3));
      expect(channels[0].group, '央视');
      expect(channels[0].lines, hasLength(2));
      expect(channels[1].name, 'CCTV-2');
      expect(channels[1].lines, hasLength(2));
      expect(channels[2].group, '卫视');
    });
  });

  group('JSON 解析', () {
    test('FongMi lives 展开子订阅', () {
      final playlist = parseLivePlaylist(
        jsonEncode({
          'lives': [
            {
              'name': '源A',
              'url': 'https://example.com/a.m3u',
              'epg': 'https://example.com/epg.xml',
              'logo': 'https://example.com/logo.png',
            },
            {'name': '源B', 'url': 'https://example.com/b.txt'},
            {'name': '坏源'},
          ],
        }),
        sourceId: 'sub1',
      );
      expect(playlist.channels, isEmpty);
      expect(playlist.sources, hasLength(2));
      expect(playlist.sources.first.id, 'sub1-0');
      expect(playlist.sources.first.epgUrl, 'https://example.com/epg.xml');
      expect(playlist.sources.first.logo, 'https://example.com/logo.png');
    });

    test('简单数组频道', () {
      final channels = parseLivePlaylist(
        jsonEncode([
          {
            'name': 'CCTV-1',
            'url': 'https://example.com/1.m3u8#https://example.com/2.m3u8',
            'logo': 'https://example.com/logo.png',
            'group': '央视',
          },
          {
            'name': '湖南卫视',
            'urls': ['https://example.com/hunan.m3u8'],
            'ua': 'JsonUA',
          },
        ]),
      ).channels;
      expect(channels, hasLength(2));
      expect(channels.first.lines, hasLength(2));
      expect(channels.first.group, '央视');
      expect(channels[1].lines.single.headers['User-Agent'], 'JsonUA');
    });

    test('分组嵌套数组', () {
      final channels = parseLivePlaylist(
        jsonEncode([
          {
            'name': '央视',
            'channels': [
              {'name': 'CCTV-1', 'url': 'https://example.com/1.m3u8'},
            ],
          },
        ]),
      ).channels;
      expect(channels.single.group, '央视');
    });

    test('坏 JSON 与空文本不崩', () {
      expect(parseLivePlaylist('{oops').isEmpty, isTrue);
      expect(parseLivePlaylist('').isEmpty, isTrue);
      expect(parseLivePlaylist('随便写点什么').isEmpty, isTrue);
    });
  });

  group('EPG XMLTV 解析', () {
    const xmltv = '''
<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="cctv1"><display-name>CCTV-1 综合</display-name></channel>
  <channel id="hunan"><display-name>湖南卫视</display-name></channel>
  <programme start="20261210080000 +0800" stop="20261210090000 +0800" channel="cctv1">
    <title>朝闻天下</title><desc>新闻 &amp; 资讯</desc>
  </programme>
  <programme start="20261210090000 +0800" stop="20261210100000 +0800" channel="cctv1">
    <title>新闻直播间</title>
  </programme>
  <programme start="20261210083000 +0800" stop="20261210093000 +0800" channel="hunan">
    <title>快乐大本营</title>
  </programme>
</tv>
''';

    test('tvg-id 匹配当前/下一节目', () {
      final guide = parseXmltv(xmltv);
      const channel = LiveChannel(name: '随便什么名', tvgId: 'cctv1');
      final at = DateTime.utc(2026, 12, 10, 0, 30); // 北京时间 08:30
      final nowNext = guide.nowNext(channel, at: at.toLocal());
      expect(nowNext.current?.title, '朝闻天下');
      expect(nowNext.current?.description, '新闻 & 资讯');
      expect(nowNext.next?.title, '新闻直播间');
    });

    test('名称匹配（无 tvg-id）', () {
      final guide = parseXmltv(xmltv);
      const channel = LiveChannel(name: '湖南卫视');
      final at = DateTime.utc(2026, 12, 10, 0, 45).toLocal();
      expect(guide.nowNext(channel, at: at).current?.title, '快乐大本营');
    });

    test('全天节目单与无匹配降级', () {
      final guide = parseXmltv(xmltv);
      const channel = LiveChannel(name: 'CCTV-1 综合');
      final day = DateTime.utc(2026, 12, 10, 4).toLocal();
      expect(guide.dayProgrammes(channel, day: day), hasLength(2));
      const unknown = LiveChannel(name: '不存在的台');
      expect(guide.nowNext(unknown).current, isNull);
      expect(parseXmltv('not xml').isEmpty, isTrue);
    });

    test('时间解析带时区', () {
      final time = parseXmltvTime('20261210080000 +0800');
      expect(time!.toUtc(), DateTime.utc(2026, 12, 10, 0, 0));
      expect(parseXmltvTime('garbage'), isNull);
    });
  });

  group('收藏序列化', () {
    test('往返一致且键稳定', () {
      const favorites = [
        LiveChannel(
          name: 'CCTV-1 综合',
          group: '央视',
          logo: 'https://example.com/logo.png',
          tvgId: 'cctv1',
          lines: [
            LiveLine('https://example.com/1.m3u8', {'User-Agent': 'UA'}),
            LiveLine('https://example.com/2.m3u8'),
          ],
        ),
      ];
      final restored = liveFavoritesFromJson(
        jsonDecode(jsonEncode(liveFavoritesToJson(favorites))),
      );
      expect(restored, hasLength(1));
      expect(restored.single.key, favorites.single.key);
      expect(restored.single.lines, favorites.single.lines);
      expect(restored.single.tvgId, 'cctv1');
    });

    test('订阅往返一致', () {
      const sub = LiveSubscription(
        id: 'live1',
        name: '源A',
        url: 'https://example.com/a.m3u',
        epgUrl: 'https://example.com/epg.xml',
        updatedAt: 123,
        channels: [
          LiveChannel(
            name: 'CCTV-1',
            lines: [LiveLine('https://example.com/1.m3u8')],
          ),
        ],
      );
      final restored = LiveSubscription.fromJson(
        Map<String, Object?>.from(jsonDecode(jsonEncode(sub.toJson())) as Map),
      );
      expect(restored.id, 'live1');
      expect(restored.epgUrl, sub.epgUrl);
      expect(restored.channels.single.name, 'CCTV-1');
      expect(restored.refreshable, isTrue);
    });
  });
}
