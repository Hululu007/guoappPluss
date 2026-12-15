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
}
