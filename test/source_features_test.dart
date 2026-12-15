import 'package:duanju_app/ui/calendar/source_features.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('站源能力探测缓存 TTL', () {
    test('探测到真数据缓存 10 分钟', () {
      expect(
        probeTtlFor(failed: false, found: true),
        const Duration(minutes: 10),
      );
    });

    test('空成功只缓存 60 秒，瞬时空回不让入口消失 10 分钟', () {
      expect(
        probeTtlFor(failed: false, found: false),
        const Duration(seconds: 60),
      );
      // 默认 found=false 同口径。
      expect(probeTtlFor(failed: false), probeEmptyTtl);
    });

    test('探测失败只缓存 15 秒', () {
      expect(probeTtlFor(failed: true), const Duration(seconds: 15));
      expect(probeTtlFor(failed: true, found: true), probeFailureTtl);
    });
  });
}
