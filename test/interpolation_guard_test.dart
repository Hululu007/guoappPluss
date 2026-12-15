import 'package:duanju_app/interpolation_guard.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('InterpolationDropGuard', () {
    test('连续两窗口掉帧超阈值才降级，单窗口尖峰不误杀', () {
      final guard = InterpolationDropGuard();
      expect(guard.sample(positionSeconds: 0, droppedTotal: 0), isFalse);
      // 第一窗口 5 秒丢 50 帧（10/秒）只记坏窗口。
      expect(guard.sample(positionSeconds: 5, droppedTotal: 50), isFalse);
      expect(guard.badWindows, 1);
      // 第二窗口恢复正常，坏窗口清零。
      expect(guard.sample(positionSeconds: 10, droppedTotal: 55), isFalse);
      expect(guard.badWindows, 0);
      // 连续两窗口严重掉帧才降级。
      expect(guard.sample(positionSeconds: 15, droppedTotal: 105), isFalse);
      expect(guard.sample(positionSeconds: 20, droppedTotal: 160), isTrue);
    });

    test('窗口未满不判定，寻址/切集重置基线', () {
      final guard = InterpolationDropGuard();
      guard.sample(positionSeconds: 100, droppedTotal: 0);
      expect(guard.sample(positionSeconds: 102, droppedTotal: 100), isFalse);
      // 位置回退（寻址/切集）重置，不把跳变算成掉帧。
      expect(guard.sample(positionSeconds: 5, droppedTotal: 100), isFalse);
      expect(guard.badWindows, 0);
      expect(guard.sample(positionSeconds: 10, droppedTotal: 105), isFalse);
      // 掉帧计数回退（换播放器）同样重置。
      expect(guard.sample(positionSeconds: 15, droppedTotal: 0), isFalse);
      expect(guard.badWindows, 0);
    });

    test('阈值边缘：恰等于阈值不算严重', () {
      final guard = InterpolationDropGuard();
      guard.sample(positionSeconds: 0, droppedTotal: 0);
      // 5 秒丢 30 帧 = 6/秒，等于阈值不降级。
      expect(guard.sample(positionSeconds: 5, droppedTotal: 30), isFalse);
      expect(guard.sample(positionSeconds: 10, droppedTotal: 60), isFalse);
      expect(guard.badWindows, 0);
    });
  });
  group('mpv 参数复位', () {
    test('补帧/画质增强关闭表与开启表同键集且为默认值', () {
      expect(
        interpolationResetMpvProperties.keys.toSet(),
        interpolationMpvProperties.keys.toSet(),
      );
      expect(interpolationResetMpvProperties['interpolation'], 'no');
      expect(interpolationResetMpvProperties['video-sync'], 'audio');
      expect(interpolationResetMpvProperties['tscale'], 'oversample');
      expect(interpolationResetMpvProperties['display-fps-override'], '0');
      expect(
        qualityEnhanceResetMpvProperties.keys.toSet(),
        qualityEnhanceMpvProperties.keys.toSet(),
      );
      expect(qualityEnhanceResetMpvProperties['scale'], 'bilinear');
      expect(qualityEnhanceResetMpvProperties['cscale'], 'bilinear');
      expect(qualityEnhanceResetMpvProperties['dscale'], 'bilinear');
      expect(qualityEnhanceResetMpvProperties['sigmoid-upscaling'], 'no');
      expect(qualityEnhanceResetMpvProperties['deband'], 'no');
      expect(qualityEnhanceResetMpvProperties['deband-iterations'], '1');
      expect(qualityEnhanceResetMpvProperties['sharpen'], '0');
    });
  });
}
