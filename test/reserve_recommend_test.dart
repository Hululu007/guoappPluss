import 'package:duanju_app/models.dart';
import 'package:duanju_app/reserve/reserve_recommend.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_taste.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(
  String id, {
  String category = '',
  List<String> tags = const [],
  String source = 'hongguo',
  bool? vip,
  String? title,
}) => Drama(
  id: id,
  source: source,
  title: title ?? '剧$id',
  category: category,
  tags: tags,
  episodes: 60,
  vip: vip,
);

void main() {
  final current = drama('cur', category: '穿越', tags: ['穿越', '甜宠']);
  final taste = XiaozhiTasteProfile.build(
    favorites: [
      drama('fav', category: '穿越', tags: ['穿越', '甜宠']),
    ],
    explicitAvoids: {'虐恋': 1},
  );

  group('预约后同类推荐排序', () {
    test('同类同风格排最前，口味决定同档次', () {
      final rows = ReserveRecommend.pick(
        current: current,
        pool: [
          drama('a', category: '都市', tags: ['都市']),
          drama('b', category: '穿越', tags: ['穿越']),
          drama('c', category: '穿越', tags: ['穿越', '甜宠']),
        ],
        taste: taste,
      );
      expect(rows.map((d) => d.id), ['c', 'b', 'a']);
    });

    test('排除当前剧、已看、被拒题材、VIP 与同名', () {
      final rows = ReserveRecommend.pick(
        current: current,
        pool: [
          current,
          drama('seen', category: '穿越', tags: ['穿越', '甜宠']),
          drama('avoid', category: '穿越', tags: ['穿越', '虐恋']),
          drama('vip', category: '穿越', tags: ['穿越'], vip: true),
          drama('dup1', category: '穿越', tags: ['穿越'], title: '同名剧'),
          drama('dup2', category: '穿越', tags: ['穿越'], title: '同名剧'),
          drama('ok', category: '穿越', tags: ['穿越']),
        ],
        taste: taste,
        excludeIds: {'seen'},
      );
      expect(rows.map((d) => d.id), ['dup1', 'ok']);
    });

    test('冷启动也按同类挑，不装懂口味', () {
      final rows = ReserveRecommend.pick(
        current: current,
        pool: [
          drama('a', category: '都市', tags: ['都市']),
          drama('b', category: '穿越', tags: ['穿越', '甜宠']),
        ],
        taste: XiaozhiTasteProfile.build(),
      );
      expect(rows.first.id, 'b');
    });

    test('推荐理由只说真实命中的标签', () {
      final reasons = ReserveRecommend.reasons(
        current: current,
        candidate: drama('c', category: '穿越', tags: ['穿越', '甜宠']),
        taste: taste,
      );
      expect(reasons, containsAll(['穿越', '甜宠']));
      expect(reasons.length, lessThanOrEqualTo(3));
    });

    test('倒计时在 3-5 秒内', () {
      expect(ReserveRecommend.countdownSeconds, inInclusiveRange(3, 5));
    });
  });
}
