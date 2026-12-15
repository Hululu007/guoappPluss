import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/review_models.dart';
import 'package:duanju_app/ui/detail/reviews_sheet.dart';

Drama _drama({String source = 'hongguo', String sourceId = '123'}) => Drama(
  id: '$source:$sourceId',
  source: source,
  sourceId: sourceId,
  title: '测试剧',
);

void main() {
  group('DramaReviewPage.fromJson', () {
    test('解析真实字段并去重、过滤坏行', () {
      final page = DramaReviewPage.fromJson({
        'items': [
          {
            'id': '1',
            'text': '好看',
            'author': '甲',
            'avatar': 'https://a.example/x.jpg',
            'score': '9',
            'scoreText': '观看43分钟后点评',
            'likeCount': 42,
            'replyCount': 3,
            'createdAt': 1783237142,
          },
          {'id': '1', 'text': '重复'},
          {'id': '', 'text': '无 id'},
          {'id': '2', 'text': '  '},
          {'id': '3', 'text': '头像不合法', 'avatar': 'javascript:alert(1)'},
          'not-a-map',
        ],
        'cursor': 'next',
        'hasMore': true,
        'total': 477,
      });
      expect(page.items.map((item) => item.id), ['1', '3']);
      expect(page.items.first.author, '甲');
      expect(page.items.first.score, '9');
      expect(page.items.first.likeCount, 42);
      expect(page.items.last.avatar, isEmpty);
      expect(page.hasMore, isTrue);
      expect(page.cursor, 'next');
      expect(page.total, 477);
    });

    test('无游标时 hasMore 强制 false，旧模块空字段不崩', () {
      final page = DramaReviewPage.fromJson({'hasMore': true});
      expect(page.items, isEmpty);
      expect(page.hasMore, isFalse);
      expect(page.cursor, isEmpty);
    });
  });

  group('dramaHasReviews', () {
    setUp(() {
      SourceSite.install(const [
        SourceSite('hongguo', '红果', '', available: true, reviews: true),
        SourceSite('other', '其他站', '', available: true),
      ]);
    });

    test('有评论能力的站源显示入口', () {
      expect(dramaHasReviews(_drama()), isTrue);
    });

    test('无评论能力的站源隐藏入口', () {
      expect(dramaHasReviews(_drama(source: 'other')), isFalse);
    });

    test('红果听书 book- 条目不挂入口', () {
      expect(dramaHasReviews(_drama(sourceId: 'book-123')), isFalse);
    });
  });

  group('ReviewsSheet', () {
    Future<void> pumpSheet(
      WidgetTester tester,
      Future<DramaReviewPage> Function(String cursor) load,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReviewsSheet(drama: _drama(), load: load),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('首屏展示真实剧评并可分页加载更多', (tester) async {
      final cursors = <String>[];
      await pumpSheet(tester, (cursor) async {
        cursors.add(cursor);
        if (cursor.isEmpty) {
          return const DramaReviewPage(
            items: [
              DramaReview(
                id: '1',
                text: '第一页剧评',
                author: '甲',
                score: '9',
                scoreText: '观看43分钟后点评',
                likeCount: 42,
                replyCount: 3,
                createdAt: 1783237142,
              ),
            ],
            cursor: 'next',
            hasMore: true,
            total: 477,
          );
        }
        return const DramaReviewPage(
          items: [DramaReview(id: '2', text: '第二页剧评', author: '乙')],
          total: 477,
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('剧评'), findsOneWidget);
      expect(find.text('第一页剧评'), findsOneWidget);
      expect(find.text('甲'), findsOneWidget);
      expect(find.text('9'), findsOneWidget);
      expect(find.text('42'), findsOneWidget);
      expect(find.text('加载更多'), findsOneWidget);

      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(cursors, ['', 'next']);
      expect(find.text('第二页剧评'), findsOneWidget);
      expect(find.text('没有更多了'), findsOneWidget);
    });

    testWidgets('空态如实展示暂无剧评', (tester) async {
      await pumpSheet(tester, (_) async => const DramaReviewPage(items: []));
      await tester.pumpAndSettle();
      expect(find.text('暂无剧评'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
    });

    testWidgets('失败展示错误并可重试', (tester) async {
      var attempts = 0;
      await pumpSheet(tester, (_) async {
        attempts++;
        if (attempts == 1) throw Exception('网络失败');
        return const DramaReviewPage(
          items: [DramaReview(id: '1', text: '重试后剧评', author: '甲')],
        );
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('网络失败'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试后剧评'), findsOneWidget);
    });
  });
}
