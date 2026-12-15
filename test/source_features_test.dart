import 'package:duanju_app/ui/calendar/source_features.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('探测失败短缓存可重试，真无数据长缓存', () {
    expect(probeTtlFor(failed: true), const Duration(seconds: 15));
    expect(probeTtlFor(failed: false), const Duration(minutes: 10));
    expect(
      probeTtlFor(failed: true) < probeTtlFor(failed: false),
      isTrue,
    );
  });
}
