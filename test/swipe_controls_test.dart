import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/player/swipe_controls.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('上下滑换集防误触', () {
    test('默认关闭', () {
      expect(const PlaybackPreferences().swipeEpisodes, isFalse);
      expect(PlaybackPreferences.fromJson(const {}).swipeEpisodes, isFalse);
      expect(
        PlaybackPreferences.fromJson(
          const PlaybackPreferences(swipeEpisodes: true).toJson(),
        ).swipeEpisodes,
        isTrue,
      );
    });

    test('死区内不累计，小幅误碰不切集', () {
      expect(episodeSwipeDampedOffset(0), 0);
      expect(episodeSwipeDampedOffset(-episodeSwipeDeadZone), 0);
      expect(episodeSwipeProgress(20), 0);
      expect(episodeSwipeStep(-40), 0);
      expect(episodeSwipeStep(40), 0);
    });

    test('阻尼累计：约 110px 才触发，越滑阻力越大', () {
      expect(episodeSwipeStep(-100), 0);
      expect(episodeSwipeStep(-120), 1);
      expect(episodeSwipeStep(120), -1);
      // 阻尼后有效位移小于原始位移，且增量递减。
      final first = episodeSwipeDampedOffset(-80).abs();
      final second = episodeSwipeDampedOffset(-160).abs();
      final third = episodeSwipeDampedOffset(-240).abs();
      expect(second - first, lessThan(first));
      expect(third - second, lessThan(second - first));
      expect(episodeSwipeProgress(-120), 1);
      expect(episodeSwipeProgress(-80), inInclusiveRange(0.1, 0.9));
    });

    test('换集与亮度/音量共存：中间换集，两侧调亮度/音量', () {
      VerticalSwipeAction at(double fraction) => verticalSwipeAction(
        startXFraction: fraction,
        levels: true,
        episodes: true,
      );
      expect(at(.1), VerticalSwipeAction.brightness);
      expect(at(.5), VerticalSwipeAction.episode);
      expect(at(.9), VerticalSwipeAction.volume);
    });

    test('只开一个时整屏归它，都关时无手势', () {
      for (final fraction in [.1, .5, .9]) {
        expect(
          verticalSwipeAction(
            startXFraction: fraction,
            levels: false,
            episodes: true,
          ),
          VerticalSwipeAction.episode,
        );
        expect(
          verticalSwipeAction(
            startXFraction: fraction,
            levels: false,
            episodes: false,
          ),
          VerticalSwipeAction.none,
        );
      }
      expect(
        verticalSwipeAction(startXFraction: .25, levels: true, episodes: false),
        VerticalSwipeAction.brightness,
      );
      expect(
        verticalSwipeAction(startXFraction: .75, levels: true, episodes: false),
        VerticalSwipeAction.volume,
      );
    });
  });
}
