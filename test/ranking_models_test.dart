import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';

Drama drama(String id, {String heat = ''}) =>
    Drama(id: id, source: 'hongguo', title: '剧$id', heat: heat);

void main() {
  test('两级分组隐藏 legacy 兼容榜，无分组退回单组', () {
    RankingBoard board(String id, String group, String groupName) =>
        RankingBoard(
          id: id,
          source: 'hongguo',
          name: id,
          group: group,
          groupName: groupName,
        );
    final groups = groupRankingBoards([
      board('hongguo-rank:all:ranklist_hot_sc', 'all', '全部'),
      board('hongguo-rank:all:ranklist_subscribe', 'all', '全部'),
      board('hongguo-rank:human:human_hot_play', 'human', '真人剧'),
      board('hongguo-hot', 'legacy', '热播'),
    ]);
    expect(groups.map((g) => g.name), ['全部', '真人剧']);
    expect(groups.first.boards.length, 2);
    expect(groups.expand((g) => g.boards).any((b) => b.isLegacy), isFalse);

    final flat = groupRankingBoards([board('hongguo-hot', 'legacy', '热播')]);
    expect(flat.single.boards.single.id, 'hongguo-hot');
    expect(groupRankingBoards(const []), isEmpty);
  });

  test('预约榜识别与指标口径透传', () {
    const board = RankingBoard(
      id: 'hongguo-rank:comic_series_rank:comic_series_subscribe',
      source: 'hongguo',
      name: '预约榜',
      group: 'comic_series_rank',
      groupName: '漫剧',
    );
    expect(board.isSubscribe, isTrue);
    final item = RankingItem.fromJson({
      'rank': 1,
      'drama': {'id': 'hongguo:1', 'source': 'hongguo', 'title': '待上线剧'},
      'metric': '681.9万人预约 · 预计12月18日上线',
      'metricType': 'expect',
    });
    expect(item.isUpcoming, isTrue);
    expect(item.metric, contains('万人预约'));
    // 旧缓存无 metricType/group 字段不崩。
    final legacy = RankingItem.fromJson({
      'rank': 2,
      'drama': {'id': 'hongguo:2', 'source': 'hongguo', 'title': '旧剧'},
    });
    expect(legacy.metricType, '');
    expect(RankingBoard.fromJson({'id': 'x'}).group, '');
  });

  test('热度万亿换算', () {
    expect(heatValue(drama('1', heat: '7129万')), 71290000);
    expect(heatValue(drama('2', heat: '1.2亿')), 120000000);
    expect(heatValue(drama('3')), 0);
  });

  test('空成功不覆盖旧榜，翻页空页停翻保留', () {
    final current = RankingPage(
      items: [RankingItem(1, drama('1'), metricType: 'expect')],
      page: 1,
      hasMore: true,
    );
    const empty = RankingPage(items: [], page: 1);
    final kept = mergeRankingPage(current, empty, more: false);
    expect(kept.items.length, 1);
    expect(kept.items.single.isUpcoming, isTrue);
    expect(kept.stale, isTrue);
    final stopped = mergeRankingPage(current, empty, more: true);
    expect(stopped.items.length, 1);
    expect(stopped.hasMore, isFalse);
    // 无旧数据时空页如实空；有新数据正常替换/追加。
    expect(mergeRankingPage(null, empty, more: false).items, isEmpty);
    final next = RankingPage(items: [RankingItem(2, drama('2'))], page: 2);
    expect(mergeRankingPage(current, next, more: true).items.length, 2);
    expect(mergeRankingPage(current, next, more: false).items.single.rank, 2);
  });
}
