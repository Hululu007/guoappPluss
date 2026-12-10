import 'package:duanju_app/aggregate_search.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(String source, String id, String title, int episodes) =>
    Drama(id: '$source:$id', source: source, title: title, episodes: episodes);

void main() {
  group('聚合分组', () {
    final sites = [
      const SourceSite('a', '甲站', '', pagedSearch: true),
      const SourceSite('b', '乙站', '', pagedSearch: true, quickSearch: true),
      const SourceSite('c', '丙站', '', pagedSearch: true),
    ];

    test('同名保留各源备选，当前源优先、quickSearch 次之', () {
      final groups = AggregateSearch.groupResults(
        {
          'a': [drama('a', '1', '演示剧', 10)],
          'b': [drama('b', '2', '《演示剧》', 20)],
          'c': [drama('c', '3', '演示剧', 30), drama('c', '4', '另一部', 5)],
        },
        sites,
        currentSource: 'a',
      );
      expect(groups, hasLength(2));
      expect(groups.first.variants.map((d) => d.source), ['a', 'b', 'c']);
      expect(groups.last.title, '另一部');
    });

    test('换源精确同名过滤，续集不混入', () {
      final groups = AggregateSearch.groupResults(
        {
          'b': [drama('b', '1', '演示剧', 10), drama('b', '2', '演示剧第二季', 10)],
          'c': [drama('c', '3', '演示剧 ', 12)],
        },
        sites,
        currentSource: 'a',
        exactTitle: '演示剧',
      );
      expect(groups, hasLength(1));
      expect(groups.single.variants, hasLength(2));
    });

    test('同站同 id 去重', () {
      final groups = AggregateSearch.groupResults(
        {
          'b': [drama('b', '1', '演示剧', 10), drama('b', '1', '演示剧', 10)],
        },
        sites,
        currentSource: 'a',
      );
      expect(groups.single.variants, hasLength(1));
    });
  });

  group('自动换线轮转', () {
    PlayLine line(String id) => PlayLine(
      id: id,
      name: id,
      episodes: [
        Episode(const {'currentEpisode': 1}, 1),
      ],
    );

    test('按顺序挑未试线路，全部试过返回 null', () {
      final lines = [line('l1'), line('l2'), line('l3')];
      expect(nextUntriedLineId(lines, 'l1', {'l1'}), 'l2');
      expect(nextUntriedLineId(lines, 'l2', {'l1', 'l2'}), 'l3');
      expect(nextUntriedLineId(lines, 'l3', {'l1', 'l2', 'l3'}), isNull);
      expect(nextUntriedLineId([line('l1')], 'l1', {'l1'}), isNull);
    });
  });
}
