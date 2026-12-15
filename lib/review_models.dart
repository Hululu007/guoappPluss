import 'models.dart';

/// 整剧剧评一条：字段全部来自站源接口原文（作者/评分/点赞/
/// 回复数/时间），无数据时为空/0，界面不编造。
class DramaReview {
  const DramaReview({
    required this.id,
    required this.text,
    this.author = '',
    this.avatar = '',
    this.score = '',
    this.scoreText = '',
    this.likeCount = 0,
    this.replyCount = 0,
    this.createdAt = 0,
  });
  final String id;
  final String text;
  final String author;
  final String avatar;

  /// 接口原文评分（红果 10 分制，如「9」）；无评分时为空。
  final String score;

  /// 接口原文评分附注（如「观看43分钟后点评」）。
  final String scoreText;
  final int likeCount;
  final int replyCount;

  /// 发布时间（Unix 秒，接口原文）；0 表示接口未提供。
  final int createdAt;
}

class DramaReviewPage {
  const DramaReviewPage({
    required this.items,
    this.cursor = '',
    this.hasMore = false,
    this.total = 0,
  });
  final List<DramaReview> items;
  final String cursor;
  final bool hasMore;

  /// 接口原文总数（口径随站源，界面不拿它当精确条数承诺）。
  final int total;

  factory DramaReviewPage.fromJson(Map<String, dynamic> json) {
    final rows = json['items'];
    final items = <DramaReview>[];
    final seen = <String>{};
    if (rows is List) {
      for (final row in rows.take(50)) {
        if (row is! Map) continue;
        final id = '${row['id'] ?? ''}'.trim();
        final text = '${row['text'] ?? ''}'.trim();
        if (id.isEmpty || id.length > 120 || text.isEmpty || !seen.add(id)) {
          continue;
        }
        final avatar = '${row['avatar'] ?? ''}'.trim();
        items.add(
          DramaReview(
            id: id,
            text: text,
            author: '${row['author'] ?? ''}'.trim(),
            avatar:
                avatar.length <= 2048 &&
                    (avatar.startsWith('https://') ||
                        avatar.startsWith('http://'))
                ? avatar
                : '',
            score: '${row['score'] ?? ''}'.trim(),
            scoreText: '${row['scoreText'] ?? ''}'.trim(),
            likeCount: intValue(row['likeCount']),
            replyCount: intValue(row['replyCount']),
            createdAt: intValue(row['createdAt']),
          ),
        );
      }
    }
    final cursor = '${json['cursor'] ?? ''}';
    return DramaReviewPage(
      items: items,
      cursor: cursor.length <= 8192 ? cursor : '',
      hasMore: json['hasMore'] == true && cursor.isNotEmpty,
      total: intValue(json['total']),
    );
  }
}

/// 该剧是否展示剧评入口：站源声明 reviews 能力才显示，
/// 无评论能力的站源隐藏入口（评分入口保留，见详情页）。
/// 红果听书 book- 条目未实证剧评，不挂入口。
bool dramaHasReviews(Drama drama) =>
    SourceSite.byId(drama.source).reviews &&
    !drama.sourceId.startsWith('book-');
