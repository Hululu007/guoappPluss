import 'package:duanju_app/direct_playback.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('local files detail', () {
    test('multiple files become episodes with file titles', () {
      final detail = localFilesDetail(const [
        (path: '/tmp/第1集.mp4', name: '第1集.mp4'),
        (path: '/tmp/第2集.mkv', name: '第2集.mkv'),
      ]);
      expect(detail.drama.source, localSourceId);
      expect(detail.drama.episodes, 2);
      expect(detail.episodes.map((e) => e.title), ['第1集', '第2集']);
      expect(detail.episodes.map((e) => e.number), [1, 2]);
      expect(detail.episodes.first.audio, isFalse);

      final plan = directPlanOf(detail.drama, detail.episodes.first);
      expect(plan, isNotNull);
      expect(plan!.local, isTrue);
      expect(plan.url, startsWith('file://'));
      expect(plan.url, contains('%E7%AC%AC1%E9%9B%86.mp4'));
      expect(plan.session, isEmpty);
    });

    test('single audio file is marked audio and names the drama', () {
      final detail = localFilesDetail(const [
        (path: '/music/歌.flac', name: '歌.flac'),
      ]);
      expect(detail.drama.title, '歌');
      expect(detail.episodes.single.audio, isTrue);
    });

    test('content uri paths are kept as-is', () {
      final detail = localFilesDetail(const [
        (path: 'content://media/external/video/1', name: 'clip.mp4'),
      ]);
      expect(
        directPlanOf(detail.drama, detail.episodes.single)!.url,
        'content://media/external/video/1',
      );
    });
  });

  group('url detail and validation', () {
    test('accepts http/https direct links only', () {
      expect(
        normalizePlayUrl(' https://a.test/v.m3u8?token=1 '),
        'https://a.test/v.m3u8?token=1',
      );
      expect(normalizePlayUrl('http://a.test/v.mp4'), isNotNull);
      expect(normalizePlayUrl('file:///tmp/v.mp4'), isNull);
      expect(normalizePlayUrl('ftp://a.test/v.mp4'), isNull);
      expect(normalizePlayUrl('a.test/v.mp4'), isNull);
      expect(normalizePlayUrl('https://a.test/v 1.mp4'), isNull);
      expect(normalizePlayUrl(''), isNull);
    });

    test('builds a one-episode detail with derived or given title', () {
      final derived = urlDetail('https://a.test/path/%E5%89%A7%E9%9B%86.mp4');
      expect(derived.drama.source, urlSourceId);
      expect(derived.drama.title, '剧集');
      final plan = directPlanOf(derived.drama, derived.episodes.single);
      expect(plan!.local, isFalse);
      expect(plan.url, 'https://a.test/path/%E5%89%A7%E9%9B%86.mp4');

      final named = urlDetail('https://a.test/live.m3u8', title: '直播源');
      expect(named.drama.title, '直播源');
      expect(urlTitleOf('https://a.test/'), 'a.test');
    });

    test('non-direct dramas have no direct plan', () {
      const drama = Drama(id: '1', source: 'hongguo', title: '剧');
      final episode = Episode({
        'id': 'e1',
        'title': '第1集',
        'directUrl': 'https://a.test/v.mp4',
      }, 1);
      expect(directPlanOf(drama, episode), isNull);
      expect(isDirectSource('hongguo'), isFalse);
      expect(isDirectSource(localSourceId), isTrue);
      expect(isDirectSource(urlSourceId), isTrue);
    });
  });

  group('UrlPlayHistory', () {
    test('adds newest first, deduplicates, removes and clears', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final history = UrlPlayHistory(preferences);

      await history.add('https://a.test/1.m3u8', title: '一', at: 1);
      await history.add('https://a.test/2.mp4', at: 2);
      await history.add('https://a.test/1.m3u8', title: '一改', at: 3);
      expect(history.entries.map((e) => e.url), [
        'https://a.test/1.m3u8',
        'https://a.test/2.mp4',
      ]);
      expect(history.entries.first.title, '一改');

      await history.remove('https://a.test/1.m3u8');
      expect(history.entries.single.url, 'https://a.test/2.mp4');

      await history.clear();
      expect(history.entries, isEmpty);
    });

    test('corrupt or invalid rows are dropped', () async {
      SharedPreferences.setMockInitialValues({
        'directUrlHistory.v1':
            '[{"url":"file:///tmp/x.mp4"},{"url":"https://a.test/v.mp4","title":"好"},42]',
      });
      final preferences = await SharedPreferences.getInstance();
      final entries = UrlPlayHistory(preferences).entries;
      expect(entries.single.url, 'https://a.test/v.mp4');
      expect(entries.single.title, '好');
    });
  });
}
