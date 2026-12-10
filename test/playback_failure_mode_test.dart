import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('播放失败时四档', () {
    test('自动先换线后换站，只换线/只换站/关闭各走一路', () {
      expect(PlaybackFailureMode.auto.triesLine, isTrue);
      expect(PlaybackFailureMode.auto.triesSource, isTrue);
      expect(PlaybackFailureMode.line.triesLine, isTrue);
      expect(PlaybackFailureMode.line.triesSource, isFalse);
      expect(PlaybackFailureMode.source.triesLine, isFalse);
      expect(PlaybackFailureMode.source.triesSource, isTrue);
      expect(PlaybackFailureMode.off.triesLine, isFalse);
      expect(PlaybackFailureMode.off.triesSource, isFalse);
    });

    test('默认自动不落盘，非默认往返一致，坏值回退自动', () {
      expect(
        const PlaybackPreferences().toJson(),
        isNot(contains('failureMode')),
      );
      for (final mode in PlaybackFailureMode.values) {
        final restored = PlaybackPreferences.fromJson(
          PlaybackPreferences(failureMode: mode).toJson(),
        );
        expect(restored.failureMode, mode);
      }
      expect(
        PlaybackPreferences.fromJson(const {'failureMode': 'nope'}).failureMode,
        PlaybackFailureMode.auto,
      );
    });
  });

  group('恢复门控', () {
    const plan = PlaybackPlan(
      url: 'https://media.test/1.m3u8',
      session: 's',
      routeCount: 3,
    );

    test('允许备用路由时先走 alternative', () {
      expect(PlaybackRecovery().next(plan), PlaybackRecoveryAction.alternative);
    });

    test('只换站/关闭时不走备用路由，只刷新一次后停', () {
      final recovery = PlaybackRecovery();
      expect(
        recovery.next(plan, allowAlternative: false),
        PlaybackRecoveryAction.refresh,
      );
      expect(
        recovery.next(plan, allowAlternative: false),
        PlaybackRecoveryAction.stop,
      );
    });
  });

  group('自动换站候选', () {
    Drama drama(String source, String id) =>
        Drama(id: id, source: source, title: '演示剧');

    test('剔除已试站点，同站只留第一份，保持顺序', () {
      final candidates = untriedSourceCandidates(
        [drama('a', '1'), drama('b', '2'), drama('b', '3'), drama('c', '4')],
        {'a'},
      );
      expect(candidates.map((d) => d.id), ['2', '4']);
    });
  });
}
