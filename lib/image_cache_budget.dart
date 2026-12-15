/// 图片缓存预算分档：封面解码缓存（Flutter imageCache）、
/// Dart 内存封面、Go 磁盘封面三层按设备总内存统一分档，
/// 低内存盒子收紧，避免三层叠加与播放缓冲/Python 解释器
/// 抢内存被 LMK 杀进程。未知内存时：电视形态按低档收紧，
/// 其余保持历史默认（高档），不误伤手机/桌面。
enum ImageCacheTier { low, medium, high, extra }

class ImageCacheBudget {
  const ImageCacheBudget({
    required this.tier,
    required this.decodeBytes,
    required this.decodeEntries,
    required this.memoryCoverBytes,
    required this.memoryCoverEntries,
    required this.diskCoverBytes,
    required this.diskCoverEntries,
  });

  final ImageCacheTier tier;

  /// Flutter 解码后图片缓存（imageCache.maximumSizeBytes/Size）。
  final int decodeBytes;
  final int decodeEntries;

  /// Dart 侧内存封面原始字节缓存。
  final int memoryCoverBytes;
  final int memoryCoverEntries;

  /// Go 侧磁盘封面缓存。
  final int diskCoverBytes;
  final int diskCoverEntries;

  static const _mib = 1 << 20;
  static const _gib = 1 << 30;

  /// ≤2GB（廉价盒子/低内存机）：三层全收紧。
  static const low = ImageCacheBudget(
    tier: ImageCacheTier.low,
    decodeBytes: 32 * _mib,
    decodeEntries: 300,
    memoryCoverBytes: 8 * _mib,
    memoryCoverEntries: 80,
    diskCoverBytes: 64 * _mib,
    diskCoverEntries: 600,
  );

  /// ≤4GB。
  static const medium = ImageCacheBudget(
    tier: ImageCacheTier.medium,
    decodeBytes: 64 * _mib,
    decodeEntries: 600,
    memoryCoverBytes: 16 * _mib,
    memoryCoverEntries: 128,
    diskCoverBytes: 128 * _mib,
    diskCoverEntries: 1200,
  );

  /// ≤8GB / 未知内存的手机桌面：历史默认档。
  static const high = ImageCacheBudget(
    tier: ImageCacheTier.high,
    decodeBytes: 128 * _mib,
    decodeEntries: 1000,
    memoryCoverBytes: 32 * _mib,
    memoryCoverEntries: 200,
    diskCoverBytes: 256 * _mib,
    diskCoverEntries: 2000,
  );

  /// >8GB：大内存手机/桌面放宽，封面命中更稳。
  static const extra = ImageCacheBudget(
    tier: ImageCacheTier.extra,
    decodeBytes: 192 * _mib,
    decodeEntries: 1500,
    memoryCoverBytes: 48 * _mib,
    memoryCoverEntries: 300,
    diskCoverBytes: 384 * _mib,
    diskCoverEntries: 3000,
  );

  /// [totalMemoryBytes] 设备总内存（0/负数=未知）；
  /// [lowMemoryDevice] 系统声明低内存设备（Android
  /// ActivityManager.isLowRamDevice）直接低档；
  /// [television] 电视形态且内存未知时按低档收紧（盒子
  /// 普遍低内存，探不到也不能按手机档放行）。
  factory ImageCacheBudget.forDevice({
    required int totalMemoryBytes,
    bool lowMemoryDevice = false,
    bool television = false,
  }) {
    if (lowMemoryDevice) return low;
    if (totalMemoryBytes <= 0) return television ? low : high;
    if (totalMemoryBytes <= 2 * _gib) return low;
    if (totalMemoryBytes <= 4 * _gib) return medium;
    if (totalMemoryBytes <= 8 * _gib) return high;
    return extra;
  }

  Map<String, Object?> toNativeJson() => {
    'coverDiskBytes': diskCoverBytes,
    'coverDiskEntries': diskCoverEntries,
    'coverMemoryBytes': memoryCoverBytes,
    'coverMemoryEntries': memoryCoverEntries,
  };
}
