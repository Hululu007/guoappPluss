import 'dart:ui';

import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('old payloads fall back to the danmaku defaults', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 1.5,
      'quality': 720,
    });
    expect(preferences.speed, 1.5);
    expect(preferences.quality, 720);
    expect(preferences.danmakuScale, 1);
    expect(preferences.danmakuOpacity, 1);
    expect(preferences.danmakuBold, isTrue);
    expect(preferences.danmakuStroke, 0);
    expect(preferences.danmakuShadow, 3);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuSpeed, 1);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuWords, isEmpty);
  });

  test('danmaku values round trip through json', () {
    const preferences = PlaybackPreferences(
      danmakuScale: 1.4,
      danmakuColor: 0xFFFFE066,
      danmakuOpacity: .6,
      danmakuBold: false,
      danmakuStroke: 2,
      danmakuShadow: 6,
      danmakuCoverage: DanmakuCoverage.full,
      danmakuSpeed: 1.5,
      danmakuMerge: DanmakuMerge.thirty,
      danmakuWords: ['剧透', '广告'],
    );
    final restored = PlaybackPreferences.fromJson(preferences.toJson());
    expect(restored.toJson(), preferences.toJson());
    expect(restored.danmakuColor, 0xFFFFE066);
    expect(restored.danmakuCoverage, DanmakuCoverage.full);
    expect(restored.danmakuMerge, DanmakuMerge.thirty);
    expect(restored.danmakuWords, ['剧透', '广告']);
  });

  test('out of range danmaku values are clamped', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'danmakuScale': 9,
      'danmakuOpacity': 0,
      'danmakuStroke': -4,
      'danmakuShadow': 99,
      'danmakuSpeed': 9,
      'danmakuCoverage': 'unknown',
      'danmakuMerge': 'weekly',
      'danmakuColor': 0xFF123456,
    });
    expect(preferences.danmakuScale, danmakuScaleMax);
    expect(preferences.danmakuOpacity, .1);
    expect(preferences.danmakuStroke, danmakuStrokeMin);
    expect(preferences.danmakuShadow, danmakuShadowMax);
    expect(preferences.danmakuSpeed, danmakuSpeedMax);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuColor, 0xFFFFFFFF);
  });

  test('blocked words are trimmed and deduplicated without a count cap', () {
    expect(normalizeDanmakuWords(null), isEmpty);
    expect(normalizeDanmakuWords('剧透'), isEmpty);
    expect(normalizeDanmakuWords(const [' 剧透 ', '', '剧透', 12]), ['剧透']);
    expect(normalizeDanmakuWords(const ['SB', 'ｓｂ', '!!']), ['SB']);

    final many = [for (var i = 0; i < 500; i++) 'w$i'];
    expect(normalizeDanmakuWords(many), many);

    final long = 'a' * (danmakuWordLength + 1);
    expect(normalizeDanmakuWords([long]), isEmpty);
  });

  test('one corrupt field does not reset the rest', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 'fast',
      'quality': 720,
      'danmaku': 'yes',
      'directPlay': true,
      'danmakuScale': double.nan,
    });
    expect(preferences.speed, 1);
    expect(preferences.quality, 720);
    expect(preferences.danmaku, isTrue);
    expect(preferences.directPlay, isTrue);
    expect(preferences.danmakuScale, 1);
  });

  test('custom speed round trips, out of range still rejects', () {
    expect(PlaybackPreferences.fromJson(const {'speed': 1.35}).speed, 1.35);
    expect(clampCustomSpeed(0.1), customSpeedMin);
    expect(clampCustomSpeed(9), customSpeedMax);
    expect(clampCustomSpeed(1.234), 1.23);
    // 0.01 微调：1.03 这类值原样保留并落盘往返。
    expect(customSpeedStep, .01);
    expect(clampCustomSpeed(1.03), 1.03);
    expect(PlaybackPreferences.fromJson(const {'speed': 1.03}).speed, 1.03);
    expect(speedLabel(1.03), '1.03x');
    expect(
      () => PlaybackPreferences.fromJson(const {'speed': 9}),
      throwsFormatException,
    );
  });

  test('reserve recommend defaults on and off round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).reserveRecommend,
      isTrue,
    );
    expect(
      const PlaybackPreferences().toJson(),
      isNot(contains('reserveRecommend')),
    );
    const off = PlaybackPreferences(reserveRecommend: false);
    expect(
      PlaybackPreferences.fromJson(off.toJson()).reserveRecommend,
      isFalse,
    );
    expect(off.copyWith(reserveRecommend: true).reserveRecommend, isTrue);
  });

  test('video fit defaults to auto and round trips through json', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).videoFit,
      VideoFit.auto,
    );
    expect(
      PlaybackPreferences.fromJson(const {'videoFit': 'unknown'}).videoFit,
      VideoFit.auto,
    );
    const preferences = PlaybackPreferences(videoFit: VideoFit.ratio4x3);
    expect(
      PlaybackPreferences.fromJson(preferences.toJson()).videoFit,
      VideoFit.ratio4x3,
    );
  });

  test('video fit sizes a 16:9 video inside a 400x400 box', () {
    const box = Size(400, 400);
    const video = Size(1920, 1080);
    Size size(VideoFit fit) => fit.size(box, video, 2);
    expect(size(VideoFit.auto), const Size(400, 225));
    expect(size(VideoFit.stretch), box);
    expect(size(VideoFit.crop).width, closeTo(711.1, .1));
    expect(size(VideoFit.crop).height, 400);
    expect(size(VideoFit.fitWidth), const Size(400, 225));
    expect(size(VideoFit.fitHeight).width, closeTo(711.1, .1));
    expect(size(VideoFit.original), const Size(960, 540));
    expect(size(VideoFit.ratio4x3), const Size(400, 300));
    expect(size(VideoFit.ratio16x9), const Size(400, 225));
  });

  test('video fit sizes a 9:16 video on a tall phone screen', () {
    const box = Size(360, 800);
    const video = Size(1080, 1920);
    Size size(VideoFit fit) => fit.size(box, video, 3);
    expect(size(VideoFit.auto), const Size(360, 640));
    expect(size(VideoFit.crop), const Size(450, 800));
    expect(size(VideoFit.fitWidth), const Size(360, 640));
    expect(size(VideoFit.fitHeight), const Size(450, 800));
    expect(size(VideoFit.original), const Size(360, 640));
    expect(size(VideoFit.ratio4x3), const Size(360, 480));
    expect(size(VideoFit.ratio16x9), const Size(360, 640));
  });

  test('android player engine defaults to exoplayer and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    expect(
      PlaybackPreferences.fromJson(const {
        'androidEngine': 'unknown',
      }).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    const mpv = PlaybackPreferences(androidEngine: AndroidPlayerEngine.mpv);
    expect(
      PlaybackPreferences.fromJson(mpv.toJson()).androidEngine,
      AndroidPlayerEngine.mpv,
    );
  });

  test('volume boost defaults to false and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).volumeBoost,
      isFalse,
    );
    expect(
      const PlaybackPreferences().toJson(),
      isNot(contains('volumeBoost')),
    );
    const enabled = PlaybackPreferences(volumeBoost: true);
    expect(PlaybackPreferences.fromJson(enabled.toJson()).volumeBoost, isTrue);
  });

  test('volume clamp follows the boost cap', () {
    expect(volumeCap(boost: false), 100);
    expect(volumeCap(boost: true), volumeBoostMax);
    expect(clampVolume(150, boost: false), 100);
    expect(clampVolume(150, boost: true), 150);
    expect(clampVolume(260, boost: true), volumeBoostMax);
    expect(clampVolume(-5, boost: true), 0);
    expect(clampVolume(80, boost: false), 80);
  });

  test('listenMode defaults to false and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).listenMode,
      isFalse,
    );
    expect(const PlaybackPreferences().listenMode, isFalse);
    expect(
      const PlaybackPreferences().toJson(),
      isNot(contains('listenMode')),
    );
    const enabled = PlaybackPreferences(listenMode: true);
    expect(PlaybackPreferences.fromJson(enabled.toJson()).listenMode, isTrue);
    const disabled = PlaybackPreferences(listenMode: false);
    expect(
      PlaybackPreferences.fromJson(disabled.toJson()).listenMode,
      isFalse,
    );
  });

  test('legacy background switches no longer enable listenMode', () {
    // 旧版「后台播放/退出后继续播放」存档升级后默认关，
    // 必须由用户手动打开听书模式才续播。
    final migrated = PlaybackPreferences.fromJson(const {
      'speed': 1,
      'backgroundPlayback': true,
      'keepPlayingOnExit': true,
    });
    expect(migrated.listenMode, isFalse);
  });
}
