import 'package:duanju_app/tmdb.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseTrending', () {
    test('只收电影/剧集且有海报的条目，去重并格式化评分', () {
      final trends = TmdbService.parseTrending({
        'results': [
          {
            'id': 1,
            'media_type': 'movie',
            'title': '丢失的圣诞礼物',
            'original_title': 'The Lost Christmas Gift',
            'poster_path': '/a.jpg',
            'backdrop_path': '/b.jpg',
            'vote_average': 6.27,
            'vote_count': 120,
            'release_date': '2026-12-01',
            'overview': '简介',
          },
          {
            'id': 2,
            'media_type': 'tv',
            'name': '某剧',
            'poster_path': '/c.jpg',
            'vote_average': 7.24,
            'first_air_date': '2025-03-02',
          },
          {
            'id': 3,
            'media_type': 'person',
            'name': '某人',
            'poster_path': '/d.jpg',
          },
          {'id': 4, 'media_type': 'movie', 'title': '无海报'},
          {
            'id': 1,
            'media_type': 'movie',
            'title': '重复',
            'poster_path': '/a.jpg',
          },
        ],
      });
      expect(trends.length, 2);
      expect(trends.first.title, '丢失的圣诞礼物');
      expect(trends.first.scoreLabel, '6.3');
      expect(trends.first.year, '2026');
      expect(trends.first.posterUrl, 'https://image.tmdb.org/t/p/w500/a.jpg');
      expect(trends.last.isMovie, isFalse);
      expect(trends.last.scoreLabel, '7.2');
    });

    test('结构不对返回空，不造假数据', () {
      expect(TmdbService.parseTrending(null), isEmpty);
      expect(TmdbService.parseTrending({'results': 'x'}), isEmpty);
    });
  });

  group('matchedScore', () {
    final trends = TmdbService.parseTrending({
      'results': [
        {
          'id': 1,
          'media_type': 'movie',
          'title': '沙丘3',
          'original_title': 'Dune: Part Three',
          'poster_path': '/a.jpg',
          'vote_average': 8.0,
        },
      ],
    });

    test('中文名/原名归一化命中', () {
      expect(TmdbService.matchedScore(trends, '《沙丘 3》'), '8.0');
      expect(TmdbService.matchedScore(trends, 'Dune Part Three'), '8.0');
    });

    test('不命中返回 null', () {
      expect(TmdbService.matchedScore(trends, '沙丘2'), isNull);
      expect(TmdbService.matchedScore(trends, ''), isNull);
    });
  });

  test('toDrama 带 tmdb 伪站源与评分徽章数据', () {
    const trend = TmdbTrend(
      id: 9,
      mediaType: 'tv',
      title: '某剧',
      posterPath: '/x.jpg',
      voteAverage: 7.24,
      year: '2026',
    );
    final drama = trend.toDrama();
    expect(drama.source, tmdbSourceId);
    expect(drama.id, 'tmdb:tv:9');
    expect(drama.score, '7.2');
    expect(drama.cover, 'https://image.tmdb.org/t/p/w500/x.jpg');
  });

  test('无 key 不发请求直接返回空', () async {
    expect(await TmdbService().trendingWeek('  '), isEmpty);
  });
}
