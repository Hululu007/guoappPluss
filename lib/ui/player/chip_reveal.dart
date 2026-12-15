import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 横排胶囊最小滚动 reveal 的目标偏移（纯计算，可单测）。
///
/// [startOffset] 是胶囊贴视口左缘（alignment 0）时的滚动偏移，
/// [endOffset] 是贴右缘（alignment 1）时的偏移；胶囊完整可见
/// （含两侧 [margin]）当且仅当当前偏移落在
/// `[endOffset + margin, startOffset - margin]` 内，此时返回 null
/// 表示不用滚——焦点/当前组在横排内移动时不居中、不跳动。
/// 需要滚时只滚到最近的可见边界，并钳制在
/// `[minExtent, maxExtent]` 内，首末胶囊不会被居中出空白。
double? chipRevealTarget({
  required double pixels,
  required double minExtent,
  required double maxExtent,
  required double startOffset,
  required double endOffset,
  double margin = 12,
}) {
  final low = endOffset + margin;
  final high = startOffset - margin;
  // 胶囊比视口还宽（留不出双侧 margin）时退化为贴左缘附近，
  // 保证胶囊起始端可见，而不是来回横跳。
  final target = low <= high
      ? pixels.clamp(low, high).toDouble()
      : max(minExtent, min(startOffset - margin, maxExtent));
  final clamped = target.clamp(minExtent, maxExtent).toDouble();
  return (clamped - pixels).abs() <= .5 ? null : clamped;
}

/// 把横排里的 [chip] 滚入可见区：已可见不动，只滚最小距离，
/// 首末钳制不居中。详情分组胶囊、播放选集面板、TV 横排共用。
///
/// 前提是胶囊已构建（全构建 Row 而非懒加载列表），否则屏外
/// 胶囊没有 context、reveal 必然失败（远组滚不回的根因）。
void revealChipMinimally(
  BuildContext? chip, {
  double margin = 12,
  Duration duration = const Duration(milliseconds: 200),
  Curve curve = Curves.easeOut,
}) {
  if (chip == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!chip.mounted) return;
    final box = chip.findRenderObject();
    final position = Scrollable.maybeOf(
      chip,
      axis: Axis.horizontal,
    )?.position;
    if (box == null || position == null || !position.hasContentDimensions) {
      return;
    }
    final viewport = RenderAbstractViewport.of(box);
    final target = chipRevealTarget(
      pixels: position.pixels,
      minExtent: position.minScrollExtent,
      maxExtent: position.maxScrollExtent,
      startOffset: viewport.getOffsetToReveal(box, 0).offset,
      endOffset: viewport.getOffsetToReveal(box, 1).offset,
      margin: margin,
    );
    if (target == null) return;
    if (duration == Duration.zero) {
      position.jumpTo(target);
    } else {
      unawaited(position.animateTo(target, duration: duration, curve: curve));
    }
  });
}
