import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_skip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SkipAction evaluate({
  double position = 0,
  double duration = 1800,
  SkipRule rule = const SkipRule(introSeconds: 60, outroSeconds: 90),
  bool introDone = false,
  bool outroDone = false,
  bool audio = false,
  bool hasNext = true,
}) => evaluateSkip(
  positionSeconds: position,
  durationSeconds: duration,
  rule: rule,
  introDone: introDone,
  outroDone: outroDone,
  audio: audio,
  hasNext: hasNext,
);

void main() {
  group('evaluateSkip intro', () {
    test('seeks when position is inside the intro', () {
      expect(evaluate(position: 0), SkipAction.seekIntro);
      expect(evaluate(position: 59.5), SkipAction.seekIntro);
    });

    test('does not seek at or past the intro end', () {
      expect(evaluate(position: 60), SkipAction.none);
      expect(evaluate(position: 600), SkipAction.none);
    });

    test('does not repeat after triggering or manual drag back', () {
      expect(evaluate(position: 10, introDone: true), SkipAction.none);
    });

    test('disabled when intro is zero or not shorter than duration', () {
      expect(evaluate(rule: const SkipRule(outroSeconds: 90)), SkipAction.none);
      expect(evaluate(duration: 60), SkipAction.none);
      expect(evaluate(duration: 30), SkipAction.none);
    });
  });

  group('evaluateSkip outro', () {
    test('advances when remaining time reaches the outro', () {
      expect(evaluate(position: 1710), SkipAction.advanceOutro);
      expect(evaluate(position: 1799), SkipAction.advanceOutro);
      expect(evaluate(position: 1709), SkipAction.none);
    });

    test('stops when there is no next episode', () {
      expect(evaluate(position: 1750, hasNext: false), SkipAction.stopOutro);
    });

    test('does not repeat once triggered', () {
      expect(evaluate(position: 1750, outroDone: true), SkipAction.none);
    });

    test('short clips are not skipped wholesale by the outro', () {
      const outroOnly = SkipRule(outroSeconds: 90);
      expect(
        evaluate(position: 1, duration: 90, rule: outroOnly),
        SkipAction.none,
      );
      expect(
        evaluate(position: 89, duration: 90, rule: outroOnly),
        SkipAction.none,
      );
    });

    test('outro wins over intro near the end', () {
      expect(evaluate(position: 1750), SkipAction.advanceOutro);
    });
  });

  group('evaluateSkip guards', () {
    test('live or unknown duration never triggers', () {
      expect(evaluate(duration: 0), SkipAction.none);
      expect(evaluate(position: 100, duration: 0), SkipAction.none);
    });

    test('audio never triggers', () {
      expect(evaluate(audio: true), SkipAction.none);
      expect(evaluate(position: 1750, audio: true), SkipAction.none);
    });

    test('empty rule never triggers', () {
      expect(evaluate(rule: const SkipRule()), SkipAction.none);
      expect(evaluate(position: 1799, rule: const SkipRule()), SkipAction.none);
    });
  });

  group('SkipRule and preferences serialization', () {
    test('rule round trips and clamps', () {
      const rule = SkipRule(introSeconds: 45, outroSeconds: 120);
      expect(SkipRule.fromJson(rule.toJson()), rule);
      expect(
        SkipRule.fromJson(const {'intro': -5, 'outro': 9999}),
        const SkipRule(outroSeconds: skipSecondsMax),
      );
      expect(SkipRule.fromJson('junk'), isNull);
      expect(clampSkipSeconds(null), 0);
    });

    test('global defaults default to off and round trip', () {
      final old = PlaybackPreferences.fromJson(const {'speed': 1});
      expect(old.skipIntroSeconds, 0);
      expect(old.skipOutroSeconds, 0);
      expect(old.toJson().containsKey('skipIntroSeconds'), isFalse);

      const preferences = PlaybackPreferences(
        skipIntroSeconds: 60,
        skipOutroSeconds: 90,
      );
      final restored = PlaybackPreferences.fromJson(preferences.toJson());
      expect(restored.skipIntroSeconds, 60);
      expect(restored.skipOutroSeconds, 90);
      expect(restored.toJson(), preferences.toJson());
    });

    test('out of range global values are clamped, not rejected', () {
      final preferences = PlaybackPreferences.fromJson(const {
        'skipIntroSeconds': -30,
        'skipOutroSeconds': 99999,
      });
      expect(preferences.skipIntroSeconds, 0);
      expect(preferences.skipOutroSeconds, skipSecondsMax);
    });
  });

  group('SkipMemory', () {
    test('saves per drama, keyed by source and id, and clears', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final memory = SkipMemory(preferences);
      const drama = Drama(id: '42', source: 'hongguo', title: '剧');
      const otherSource = Drama(id: '42', source: 'catvod', title: '剧');

      expect(memory.ruleOf(drama), isNull);
      await memory.save(
        drama,
        const SkipRule(introSeconds: 30, outroSeconds: 60),
      );
      expect(
        memory.ruleOf(drama),
        const SkipRule(introSeconds: 30, outroSeconds: 60),
      );
      expect(memory.ruleOf(otherSource), isNull);

      await memory.clear(drama);
      expect(memory.ruleOf(drama), isNull);
    });

    test('corrupt payload reads as empty', () async {
      SharedPreferences.setMockInitialValues({'skipSegments.v1': 'not json'});
      final preferences = await SharedPreferences.getInstance();
      expect(
        SkipMemory(
          preferences,
        ).ruleOf(const Drama(id: '1', source: 'hongguo', title: '剧')),
        isNull,
      );
    });
  });
}
