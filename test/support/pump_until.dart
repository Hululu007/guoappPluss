import 'package:flutter_test/flutter_test.dart';

/// 延迟落焦用例的轮询泵帧：revealFocus/ensureFocus 是
/// 「先滚、下一帧落焦」+ postFrame 里再登记一帧的链，
/// 实际帧数随滚动重建/形态切换变化，手动数 pump 必然
/// 时红时绿（shard1 两条 ensureFocus 用例连红实证）。
/// 改为每帧 pump 16ms 轮询条件，最多 [maxFrames] 帧；
/// 超时仍不成立才断言失败，不再靠猜帧数。
///
/// 先泵帧再检查，且可要求条件连续成立 [stableFrames] 帧：
/// 切 tab 时焦点先同步落到 nav-follow、下一帧被新
/// Navigator scope 抢走、壳层再抢回——只查一次会把
/// 中间态当终态假绿，连续成立才算落稳。
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxFrames = 20,
  int stableFrames = 1,
  String? reason,
}) async {
  var stable = 0;
  for (var frame = 0; frame < maxFrames + stableFrames; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    stable = condition() ? stable + 1 : 0;
    if (stable >= stableFrames) return;
    if (frame >= maxFrames && stable == 0) break;
  }
  expect(
    stable >= stableFrames,
    isTrue,
    reason: reason ?? 'pumpUntil 轮询 $maxFrames 帧后条件仍不成立',
  );
}

/// 否定断言专用：给旧链/兜底链留足帧数抢焦，再断言没抢。
/// pumpUntil 只能证明「最终成立」，证明不了「始终不发生」。
Future<void> pumpFrames(WidgetTester tester, int frames) async {
  for (var frame = 0; frame < frames; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
