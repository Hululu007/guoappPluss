import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

Drama _drama(String cover) =>
    Drama(id: 'hongguo:book-1', source: 'hongguo', title: '书', cover: cover);

Drama _episodes(int episodes) => Drama(
  id: 'hongguo:1',
  source: 'hongguo',
  title: '剧',
  episodes: episodes,
);

void main() {
  test('re-signed cover keeps the known address', () {
    const known = 'https://p3.example.com/static/a~620.heic?sig=1&exp=1';
    const resigned = 'https://p3.example.com/static/a~620.heic?sig=2&exp=2';
    expect(_drama(known).merge(_drama(resigned)).cover, known);
  });

  test('different cover replaces the old one', () {
    const old = 'https://p3.example.com/static/a.jpg';
    const fresh = 'https://p3.example.com/static/b.jpg';
    expect(_drama(old).merge(_drama(fresh)).cover, fresh);
    expect(_drama('').merge(_drama(fresh)).cover, fresh);
    expect(_drama(old).merge(_drama('')).cover, old);
  });

  test('displayEpisodes hides placeholder counts', () {
    expect(_episodes(0).displayEpisodes, 0);
    expect(_episodes(80).displayEpisodes, 80);
    expect(_episodes(999).displayEpisodes, 999);
    // 红果 episode_cnt 占位/上限值 1000 不展示。
    expect(_episodes(1000).displayEpisodes, 0);
    expect(_episodes(2000).displayEpisodes, 0);
  });
  test('标签过滤付费词与日期预约文案', () {
    const drama = Drama(
      id: 'hongguo:1',
      source: 'hongguo',
      title: '剧',
      tags: [
        '都市',
        'vip',
        'VIP',
        '付费',
        '付费短剧',
        'vip专享',
        '12月18日上线',
        '681.9万人预约',
        '甜宠',
      ],
    );
    expect(drama.displayTags, ['都市', '甜宠']);
    expect(isDisplayTag('上线'), isFalse);
    expect(isDisplayTag('逆袭'), isTrue);
  });

  test('集数文案统一全N集/更新至N集，remark优先，1000占位隐藏', () {
    Drama make({int episodes = 0, String remark = '', String status = ''}) =>
        Drama(
          id: 'hongguo:1',
          source: 'hongguo',
          title: '剧',
          episodes: episodes,
          remark: remark,
          releaseStatus: status,
        );
    expect(make(episodes: 80).episodeLabel, '全80集');
    expect(make(episodes: 40, status: 'ongoing').episodeLabel, '更新至40集');
    expect(make(episodes: 80, remark: '更新至40集').episodeLabel, '更新至40集');
    expect(make(remark: '共80集').episodeLabel, '全80集');
    expect(make(episodes: 1000).episodeLabel, '');
    expect(make(episodes: 1000, remark: '共1000集').episodeLabel, '');
    expect(make().episodeLabel, '');
    expect(episodeCountLabel(80), '全80集');
    expect(episodeCountLabel(40, ongoing: true), '更新至40集');
    // remark 全链路往返与合并保留。
    final roundTrip = Drama.fromJson(make(remark: '全80集').toJson());
    expect(roundTrip.remark, '全80集');
    expect(make(remark: '全80集').merge(make()).remark, '全80集');
  });
}
