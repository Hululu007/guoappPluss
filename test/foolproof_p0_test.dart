import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_recovery.dart';
import 'package:duanju_app/ui/player/player_surface.dart'
    show switchLineHintAfter;
import 'package:duanju_app/ui/settings/diagnostics_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// 傻瓜化 P0 第二组：删除撤销精确恢复、换线路轮转、
/// 报错 SnackBar 带复制诊断。
void main() {
  test('撤销删历史原样恢复进度，且不覆盖新记录', () async {
    final store = await openStore();
    final show = drama('h1', title: '历史剧');
    await store.saveWatch(
      watching(show, episode: 7, position: 42),
      quiet: true,
    );
    final snapshot = store.watched(show.id)!;

    await store.removeHistory({show.id});
    expect(store.watched(show.id), isNull);

    await store.restoreHistory([snapshot]);
    final restored = store.watched(show.id)!;
    expect(restored.episode, 7);
    expect(restored.position, 42);

    // 期间已重新看过：旧快照撤销不能把新进度冲掉。
    await store.saveWatch(watching(show, episode: 9, position: 5), quiet: true);
    await store.restoreHistory([snapshot]);
    expect(store.watched(show.id)!.episode, 9);
  });

  test('撤销取消追剧原样恢复追剧状态', () async {
    final store = await openStore();
    final show = drama('f1', title: '追剧剧');
    await store.toggleFavorite(show);
    final state = store.following(show.id);
    expect(state, isNotNull);

    await store.removeFavorites({show.id});
    expect(store.isFavorite(show.id), isFalse);

    await store.restoreFavorites([(drama: show, state: state)]);
    expect(store.isFavorite(show.id), isTrue);
    expect(store.following(show.id), isNotNull);
  });

  test('换线路轮转跳过当前线与空集线路，单线路无可换', () {
    List<Episode> episodes(int count) => [
      for (var number = 1; number <= count; number++)
        Episode({'currentEpisode': number}, number),
    ];
    final lines = [
      PlayLine(id: 'a', name: '线路A', episodes: episodes(3)),
      PlayLine(id: 'empty', name: '空线', episodes: const []),
      PlayLine(id: 'b', name: '线路B', episodes: episodes(3)),
    ];
    expect(nextUntriedLineId(lines, 'a', {'a'}), 'b');
    expect(nextUntriedLineId(lines, 'b', {'b'}), 'a');
    expect(nextUntriedLineId([lines.first], 'a', {'a'}), isNull);
    // 缓冲超阈才浮现换线路，阈值不能太短打扰正常加载。
    expect(
      switchLineHintAfter,
      greaterThanOrEqualTo(const Duration(seconds: 5)),
    );
  });

  testWidgets('报错 SnackBar 带复制诊断动作', (tester) async {
    final store = await openStore();
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    final snackBar = diagnosticsSnackBar(captured, store, '播放失败');
    expect(snackBar.action?.label, '复制诊断');
    expect((snackBar.content as Text).data, '播放失败');
  });
}
