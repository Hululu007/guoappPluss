import 'package:duanju_app/models.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_persona.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_taste.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(
  String id, {
  String category = '',
  List<String> tags = const [],
  int episodes = 60,
  String releaseStatus = '',
  String? title,
}) => Drama(
  id: id,
  source: 'hongguo',
  title: title ?? '剧$id',
  category: category,
  tags: tags,
  episodes: episodes,
  releaseStatus: releaseStatus,
);

WatchEntry watched(
  Drama row, {
  int episode = 1,
  double position = 0,
  double duration = 100,
  required DateTime updatedAt,
}) => WatchEntry(
  drama: row,
  episode: episode,
  position: position,
  duration: duration,
  updatedAt: updatedAt,
);

void main() {
  final now = DateTime(2026, 12, 10);

  group('口味画像统计', () {
    test('收藏+完播加权，弃剧降权', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        favorites: [drama('f1', category: '穿越')],
        history: [
          // 完播一部穿越完结剧。
          watched(
            drama('h1', category: '穿越', releaseStatus: 'finished'),
            episode: 60,
            position: 100,
            updatedAt: now,
          ),
          // 虐恋看了 1 集就放了 10 天：弃剧。
          watched(
            drama('h2', category: '虐恋'),
            episode: 1,
            position: 10,
            updatedAt: now.subtract(const Duration(days: 10)),
          ),
        ],
      );
      expect(profile.hasSignal, isTrue);
      expect(profile.topLikes, contains('穿越'));
      expect(profile.weights['虐恋'], lessThan(0));
      expect(profile.finishedCount, 1);
      expect(profile.abandonedCount, 1);
      expect(profile.summaryLine(), contains('爱看：穿越'));
    });

    test('搜索记录抽题材，否定搜索记避雷，剧名搜索不污染', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        recentSearches: ['穿越短剧', '不要虐恋', '某部具体剧名'],
      );
      expect(profile.weights['穿越'], greaterThan(0));
      expect(profile.weights['虐恋'], lessThan(0));
      expect(profile.searchCount, 2);
    });

    test('明确不喜欢硬避雷，宁可少推不凑数', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        explicitAvoids: {'虐恋': 1},
        explicitLikes: {'甜宠': 1},
      );
      final rows = profile.rank([
        drama('a', category: '虐恋'),
        drama('b', category: '甜宠'),
        drama('c', category: '虐恋', tags: ['甜宠']),
      ]);
      expect(rows.map((d) => d.id), ['b']);
      expect(profile.topAvoids, contains('虐恋'));
    });

    test('被拒的剧本体排除、同题材降权', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        favorites: [drama('f1', category: '都市')],
        rejected: [drama('r1', category: '都市', title: '被拒的那部')],
      );
      final rows = profile.rank(
        [
          drama('r2', category: '都市', title: '被拒的那部'),
          drama('x', category: '都市'),
        ],
        excludeTitles: {XiaozhiTasteProfile.titleKeyOf('被拒的那部')},
      );
      expect(rows.map((d) => d.id), ['x']);
    });

    test('排序对味优先且多样性防一个味', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        favorites: [
          drama('f1', category: '穿越'),
          drama('f2', category: '穿越'),
          drama('f3', category: '甜宠'),
          drama('f4', category: '甜宠'),
        ],
      );
      final rows = profile.rank([
        drama('a', category: '悬疑'),
        drama('b', category: '穿越'),
        drama('c', category: '穿越'),
        drama('d', category: '甜宠'),
      ], limit: 3);
      expect(rows.first.id, 'b');
      // 第二位不该还是穿越，甜宠靠多样性顶上来。
      expect(rows[1].id, 'd');
      expect(profile.reasonsFor(rows.first), contains('穿越'));
    });

    test('刚推过的降权，换一批不原样重复', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        favorites: [drama('f1', category: '穿越')],
      );
      final rows = profile.rank(
        [drama('a', category: '穿越'), drama('b', category: '穿越')],
        pushedIds: {'a'},
      );
      expect(rows.first.id, 'b');
    });

    test('冷启动不装懂，保持池子顺序', () {
      final profile = XiaozhiTasteProfile.build(now: now);
      expect(profile.hasSignal, isFalse);
      expect(profile.summaryLine(), contains('还不了解'));
      final rows = profile.rank([
        drama('a', category: '悬疑'),
        drama('b', category: '穿越'),
      ]);
      expect(rows.map((d) => d.id), ['a', 'b']);
    });

    test('完结党偏好已完结', () {
      final profile = XiaozhiTasteProfile.build(
        now: now,
        history: [
          watched(
            drama('h1', category: '都市', releaseStatus: 'finished'),
            episode: 60,
            position: 100,
            updatedAt: now,
          ),
          watched(
            drama('h2', category: '都市', releaseStatus: 'finished'),
            episode: 60,
            position: 100,
            updatedAt: now,
          ),
        ],
      );
      final finished = drama('a', category: '都市', releaseStatus: 'finished');
      final ongoing = drama('b', category: '都市', releaseStatus: 'ongoing');
      expect(profile.score(finished), greaterThan(profile.score(ongoing)));
      expect(profile.reasonsFor(finished), contains('已完结不用等更'));
    });
  });

  group('提示词', () {
    test('什么剧都能聊、调侃、按口味不盲推', () {
      expect(XiaozhiPersona.version, 'candy-v7');
      expect(XiaozhiPersona.prompt, contains('什么剧都能聊'));
      expect(XiaozhiPersona.prompt, contains('风趣幽默的推荐高手'));
      expect(XiaozhiPersona.prompt, contains('推荐绝不盲目'));
      expect(XiaozhiPersona.prompt, contains('明确不喜欢的题材绝不推'));
      expect(XiaozhiPersona.prompt, contains('还不了解他口味时不许装懂'));
    });
  });
}
