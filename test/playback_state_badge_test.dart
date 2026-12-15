import 'package:duanju_app/ui/player/playback_state_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('qualityMark 已选与在播分离', () {
    test('已选自动、实际 720P：自动标已选，720P 标在播', () {
      expect(
        qualityMark(option: 0, selected: 0, actual: 720),
        PlaybackMark.selected,
      );
      expect(
        qualityMark(option: 720, selected: 0, actual: 720),
        PlaybackMark.playing,
      );
      expect(
        qualityMark(option: 1080, selected: 0, actual: 720),
        PlaybackMark.none,
      );
    });

    test('已选 1080P 回退到 720P：两项分别标已选/在播', () {
      expect(
        qualityMark(option: 1080, selected: 1080, actual: 720),
        PlaybackMark.selected,
      );
      expect(
        qualityMark(option: 720, selected: 1080, actual: 720),
        PlaybackMark.playing,
      );
    });

    test('已选与实际同档只标在播', () {
      expect(
        qualityMark(option: 720, selected: 720, actual: 720),
        PlaybackMark.playing,
      );
    });

    test('实际未知（未就绪）不造在播徽标', () {
      for (final option in [0, 720, 1080]) {
        expect(
          qualityMark(option: option, selected: 1080, actual: 0),
          PlaybackMark.none,
        );
      }
    });
  });

  group('lineMark 已选与在播分离', () {
    test('回退到其他线路：已选与在播分开标', () {
      expect(
        lineMark(id: 'a', selectedId: 'a', playingId: 'b'),
        PlaybackMark.selected,
      );
      expect(
        lineMark(id: 'b', selectedId: 'a', playingId: 'b'),
        PlaybackMark.playing,
      );
      expect(
        lineMark(id: 'c', selectedId: 'a', playingId: 'b'),
        PlaybackMark.none,
      );
    });

    test('同线只标在播；未就绪不标', () {
      expect(
        lineMark(id: 'a', selectedId: 'a', playingId: 'a'),
        PlaybackMark.playing,
      );
      expect(
        lineMark(id: 'a', selectedId: 'a', playingId: null),
        PlaybackMark.none,
      );
      expect(
        lineMark(id: 'a', selectedId: null, playingId: ''),
        PlaybackMark.none,
      );
    });
  });

  testWidgets('徽标文案：在播/已选/无标记不渲染', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              PlaybackMarkBadge(mark: PlaybackMark.playing),
              PlaybackMarkBadge(mark: PlaybackMark.selected),
              PlaybackMarkBadge(mark: PlaybackMark.none),
            ],
          ),
        ),
      ),
    );
    expect(find.text('在播'), findsOneWidget);
    expect(find.text('已选'), findsOneWidget);
    expect(playbackMarkLabel(PlaybackMark.playing), '实际在播');
    expect(playbackMarkLabel(PlaybackMark.selected), '已选，未在播');
    expect(playbackMarkLabel(PlaybackMark.none), '');
  },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
