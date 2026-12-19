import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../review_models.dart';
import '../app_scope.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';

/// 剧评面板内容：真实评论列表（游标分页），与评分信息合并在
/// 同一面板（[summary] 为评分/热度/播放 pills），不重复控件。
/// 手机触摸滚动、PC 鼠标滚动/点击加载更多、TV 遥控逐行焦点
/// 移动（焦点行自动滚入可见区）+ 加载更多按钮可聚焦。
class ReviewsSheet extends StatefulWidget {
  const ReviewsSheet({
    super.key,
    required this.drama,
    required this.load,
    this.summary,
  });
  final Drama drama;

  /// 按游标拉一页剧评（首屏 cursor 为空）。
  final Future<DramaReviewPage> Function(String cursor) load;

  /// 评分/热度/播放等真实信息 pills（无数据时为 null）。
  final Widget? summary;

  @override
  State<ReviewsSheet> createState() => _ReviewsSheetState();
}

class _ReviewsSheetState extends State<ReviewsSheet> {
  final _scroll = ScrollController();
  final _items = <DramaReview>[];
  final _seen = <String>{};
  String _cursor = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  Object? _loadMoreError;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFirst());
  }

  @override
  void dispose() {
    _generation++;
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadFirst() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.load('');
      if (!mounted || generation != _generation) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _seen
          ..clear()
          ..addAll(page.items.map((item) => item.id));
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore || _cursor.isEmpty) return;
    final generation = _generation;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final page = await widget.load(_cursor);
      if (!mounted || generation != _generation) return;
      final fresh = [
        for (final item in page.items)
          if (_seen.add(item.id)) item,
      ];
      setState(() {
        _items.addAll(fresh);
        _cursor = page.cursor;
        // 接口说还有但一页没新条目时停，避免空转分页。
        _hasMore = page.hasMore && fresh.isNotEmpty;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadMoreError = error;
        _loadingMore = false;
      });
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - 240) {
      unawaited(_loadMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * .78;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('剧评'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: V3.textPrimary,
                      ),
                    ),
                  ),
                  // TV 加载/空态/失败时关闭钮是初始落点，
                  // 不出现弹层无焦点；有评论后方向键下到首行。
                  if (AppScope.televisionOf(context))
                    FocusRing(
                      radius: 999,
                      child: IconButton(
                        autofocus: true,
                        icon: const Icon(Icons.close_rounded),
                        tooltip: tr('关闭'),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                ],
              ),
              Text(
                widget.drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, color: V3.textSecondary),
              ),
              ?widget.summary,
              Flexible(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 36),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
      );
    }
    if (_error case final error?) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            const Icon(
              Icons.mode_comment_outlined,
              size: 36,
              color: V3.textTertiary,
            ),
            Text(
              '$error',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, color: V3.textSecondary),
            ),
            _actionButton(tr('重试'), () => unawaited(_loadFirst())),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            const Icon(
              Icons.mode_comment_outlined,
              size: 36,
              color: V3.textTertiary,
            ),
            Text(
              tr('暂无剧评'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: V3.textSecondary,
              ),
            ),
          ],
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: ListView.separated(
        controller: _scroll,
        shrinkWrap: true,
        itemCount: _items.length + 1,
        separatorBuilder: (_, _) =>
            const Divider(height: 1, thickness: .5, color: V3.glassCardBorder),
        itemBuilder: (context, index) {
          if (index == _items.length) return _footer();
          return _ReviewRow(review: _items[index], autofocus: index == 0);
        },
      ),
    );
  }

  Widget _footer() {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (_loadMoreError case final error?) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            Text(
              '$error',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: V3.textSecondary),
            ),
            _actionButton(tr('重试'), () => unawaited(_loadMore())),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: _actionButton(tr('加载更多'), () => unawaited(_loadMore())),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Text(
        tr('没有更多了'),
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 12, color: V3.textTertiary),
      ),
    );
  }

  Widget _actionButton(String label, VoidCallback onTap) => FocusRing(
    radius: 999,
    child: Material(
      color: V3.glassCard,
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 9),
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: V3.textPrimary,
            ),
          ),
        ),
      ),
    ),
  );
}

class _ReviewRow extends StatefulWidget {
  const _ReviewRow({required this.review, this.autofocus = false});
  final DramaReview review;
  final bool autofocus;

  @override
  State<_ReviewRow> createState() => _ReviewRowState();
}

class _ReviewRowState extends State<_ReviewRow> {
  final _focusNode = FocusNode();
  bool _focused = false;

  DramaReview get review => widget.review;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChange(bool focused) {
    setState(() => _focused = focused);
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          context,
          alignment: .12,
          duration: const Duration(milliseconds: 180),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    // TV 遥控/PC 键盘逐行焦点：聚焦时高亮并滚入可见区；
    // 手机触摸滚动不受影响（行本身无点击动作）。
    return Focus(
      autofocus:
          widget.autofocus &&
          AppScope.formFactorOf(context) != FormFactor.phone,
      focusNode: _focusNode,
      onFocusChange: _onFocusChange,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _focused ? V3.glassCard : Colors.transparent,
          border: Border.all(
            color: _focused ? Colors.white : Colors.transparent,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              _avatar(),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 5,
                  children: [
                    Row(
                      spacing: 8,
                      children: [
                        Flexible(
                          child: Text(
                            review.author.isEmpty ? tr('匿名用户') : review.author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: V3.textSecondary,
                            ),
                          ),
                        ),
                        if (review.score.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 3,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                size: 14,
                                color: V3.rating,
                              ),
                              Text(
                                review.score,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: V3.rating,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    if (review.scoreText.isNotEmpty || review.createdAt > 0)
                      Text(
                        [
                          if (review.scoreText.isNotEmpty) review.scoreText,
                          if (review.createdAt > 0) _dateText(review.createdAt),
                        ].join(' · '),
                        style: const TextStyle(
                          fontSize: 11,
                          color: V3.textTertiary,
                        ),
                      ),
                    Text(
                      review.text,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.45,
                        color: V3.textPrimary,
                      ),
                    ),
                    if (review.likeCount > 0 || review.replyCount > 0)
                      Row(
                        spacing: 16,
                        children: [
                          if (review.likeCount > 0)
                            _count(Icons.thumb_up_outlined, review.likeCount),
                          if (review.replyCount > 0)
                            _count(
                              Icons.chat_bubble_outline_rounded,
                              review.replyCount,
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _avatar() {
    const fallback = DecoratedBox(
      decoration: BoxDecoration(color: V3.glassCard, shape: BoxShape.circle),
      child: Icon(Icons.person_rounded, size: 18, color: V3.textTertiary),
    );
    return SizedBox.square(
      dimension: 34,
      child: review.avatar.isEmpty
          ? fallback
          : ClipOval(
              child: Image.network(
                review.avatar,
                fit: BoxFit.cover,
                cacheWidth: 102,
                errorBuilder: (_, _, _) => fallback,
              ),
            ),
    );
  }

  Widget _count(IconData icon, int count) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      Icon(icon, size: 14, color: V3.textTertiary),
      Text(
        '$count',
        style: const TextStyle(fontSize: 12, color: V3.textTertiary),
      ),
    ],
  );

  String _dateText(int seconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)}';
  }
}
