import 'package:duanju_app/image_cache_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const gib = 1 << 30;

  test('按总内存分档，低内存盒子三层收紧', () {
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 1 * gib).tier,
      ImageCacheTier.low,
    );
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 2 * gib).tier,
      ImageCacheTier.low,
    );
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 3 * gib).tier,
      ImageCacheTier.medium,
    );
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 8 * gib).tier,
      ImageCacheTier.high,
    );
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 12 * gib).tier,
      ImageCacheTier.extra,
    );
    // 低档三层都比历史高档小。
    expect(
      ImageCacheBudget.low.decodeBytes,
      lessThan(ImageCacheBudget.high.decodeBytes),
    );
    expect(
      ImageCacheBudget.low.memoryCoverBytes,
      lessThan(ImageCacheBudget.high.memoryCoverBytes),
    );
    expect(
      ImageCacheBudget.low.diskCoverBytes,
      lessThan(ImageCacheBudget.high.diskCoverBytes),
    );
  });

  test('未知内存：电视收紧、其余保持历史高档；低内存声明直接低档', () {
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 0, television: true).tier,
      ImageCacheTier.low,
    );
    expect(
      ImageCacheBudget.forDevice(totalMemoryBytes: 0).tier,
      ImageCacheTier.high,
    );
    expect(
      ImageCacheBudget.forDevice(
        totalMemoryBytes: 16 * gib,
        lowMemoryDevice: true,
      ).tier,
      ImageCacheTier.low,
    );
  });

  test('下发原生预算字段齐全', () {
    final json = ImageCacheBudget.low.toNativeJson();
    expect(json['coverDiskBytes'], ImageCacheBudget.low.diskCoverBytes);
    expect(json['coverDiskEntries'], ImageCacheBudget.low.diskCoverEntries);
    expect(json['coverMemoryBytes'], ImageCacheBudget.low.memoryCoverBytes);
    expect(json['coverMemoryEntries'], ImageCacheBudget.low.memoryCoverEntries);
  });
}
