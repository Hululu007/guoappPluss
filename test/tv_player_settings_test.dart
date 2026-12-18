import 'package:duanju_app/ui/player/television_player_page.dart'
    show
        TvPlaybackSetting,
        TvPlaybackSettingRow,
        tvPlaybackSettingFocusIndex,
        tvPlaybackSettingMove,
        tvPlaybackSettingNearestEnabled,
        tvPlaybackSettingRows;
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<TvPlaybackSetting> settingsOf(List<TvPlaybackSettingRow> rows) => [
    for (final row in rows) row.setting,
  ];

  test('settings rows keep old bottom-bar order, all enabled when ready', () {
    final rows = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: true,
      local: false,
    );
    expect(settingsOf(rows), [
      TvPlaybackSetting.danmaku,
      TvPlaybackSetting.danmakuSettings,
      TvPlaybackSetting.skip,
      TvPlaybackSetting.speed,
      TvPlaybackSetting.quality,
      TvPlaybackSetting.fit,
      TvPlaybackSetting.volume,
      TvPlaybackSetting.sleep,
    ]);
    expect(rows.every((row) => row.enabled), isTrue);
  });

  test('conditional rows: danmaku settings and fit hide by source', () {
    final noDanmaku = tvPlaybackSettingRows(
      danmakuSupported: false,
      audio: false,
      ready: true,
      local: false,
    );
    expect(
      settingsOf(noDanmaku),
      isNot(contains(TvPlaybackSetting.danmakuSettings)),
    );
    // 无弹幕行仍启用：OK 给「当前站源没有弹幕」提示，不装死。
    expect(noDanmaku.first.setting, TvPlaybackSetting.danmaku);
    expect(noDanmaku.first.enabled, isTrue);

    final audio = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: true,
      ready: true,
      local: false,
    );
    expect(settingsOf(audio), isNot(contains(TvPlaybackSetting.fit)));
  });

  test('disabled rules: speed needs ready, quality needs ready non-local', () {
    final notReady = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: false,
      local: false,
    );
    bool enabledOf(List<TvPlaybackSettingRow> rows, TvPlaybackSetting s) =>
        rows.firstWhere((row) => row.setting == s).enabled;
    expect(enabledOf(notReady, TvPlaybackSetting.speed), isFalse);
    expect(enabledOf(notReady, TvPlaybackSetting.quality), isFalse);
    expect(enabledOf(notReady, TvPlaybackSetting.volume), isTrue);
    expect(enabledOf(notReady, TvPlaybackSetting.sleep), isTrue);

    final local = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: true,
      local: true,
    );
    expect(enabledOf(local, TvPlaybackSetting.speed), isTrue);
    expect(enabledOf(local, TvPlaybackSetting.quality), isFalse);
  });

  test('open focus lands on remembered row, clamps when gone or disabled', () {
    final rows = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: true,
      local: false,
    );
    expect(
      tvPlaybackSettingFocusIndex(rows, TvPlaybackSetting.quality),
      rows.indexWhere((row) => row.setting == TvPlaybackSetting.quality),
    );
    expect(tvPlaybackSettingFocusIndex(rows, null), 0);

    // 记忆行变不可见（切到无弹幕站源）：钳制首个启用行。
    final noDanmaku = tvPlaybackSettingRows(
      danmakuSupported: false,
      audio: true,
      ready: true,
      local: false,
    );
    expect(
      tvPlaybackSettingFocusIndex(noDanmaku, TvPlaybackSetting.danmakuSettings),
      0,
    );
    expect(tvPlaybackSettingFocusIndex(noDanmaku, TvPlaybackSetting.fit), 0);

    // 记忆行变禁用（未就绪的倍速）：钳制首个启用行。
    final notReady = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: false,
      local: false,
    );
    expect(tvPlaybackSettingFocusIndex(notReady, TvPlaybackSetting.speed), 0);
  });

  test('move clamps at ends and skips disabled rows', () {
    final rows = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: false,
      local: false,
    );
    int indexOf(TvPlaybackSetting setting) =>
        rows.indexWhere((row) => row.setting == setting);
    // 下移跳过禁用的倍速/清晰度落比例，上移同理回片头尾。
    expect(
      tvPlaybackSettingMove(rows, indexOf(TvPlaybackSetting.skip), 1),
      indexOf(TvPlaybackSetting.fit),
    );
    expect(
      tvPlaybackSettingMove(rows, indexOf(TvPlaybackSetting.fit), -1),
      indexOf(TvPlaybackSetting.skip),
    );
    // 首尾钳制原地。
    expect(tvPlaybackSettingMove(rows, 0, -1), 0);
    expect(tvPlaybackSettingMove(rows, rows.length - 1, 1), rows.length - 1);
  });

  test('focused row turning disabled moves to nearest enabled row', () {
    final rows = tvPlaybackSettingRows(
      danmakuSupported: true,
      audio: false,
      ready: false,
      local: false,
    );
    int indexOf(TvPlaybackSetting setting) =>
        rows.indexWhere((row) => row.setting == setting);
    // 倍速禁用：下方清晰度也禁用，落上方片头尾。
    expect(
      tvPlaybackSettingNearestEnabled(rows, indexOf(TvPlaybackSetting.speed)),
      indexOf(TvPlaybackSetting.skip),
    );
    // 清晰度禁用：落下方比例。
    expect(
      tvPlaybackSettingNearestEnabled(rows, indexOf(TvPlaybackSetting.quality)),
      indexOf(TvPlaybackSetting.fit),
    );
  });
}
