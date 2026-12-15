/// 60 帧补帧实际状态：只对 mpv 内核成立。ExoPlayer/未知
/// 内核一律 [unavailable]，UI 不显徽标、不误报补帧中。
enum InterpolationState {
  /// 未开启补帧开关。
  off,

  /// 已开启但当前内核不支持（ExoPlayer）或尚未就绪确认。
  unavailable,

  /// mpv 已确认 interpolation=yes 在播。
  active,

  /// 掉帧严重已自动降级（本会话内关补帧，下次进播放重试）。
  degraded,
}

/// 掉帧降级判定：以 mpv 累计掉帧数（frame-drop-count +
/// decoder-frame-drop-count）采样。连续两个窗口掉帧率都
/// 超阈值才降级，单次尖峰（切集/寻址/缓冲恢复）不误杀；
/// 采样间隔异常、掉帧数回退（换集/重开）自动重置基线。
class InterpolationDropGuard {
  InterpolationDropGuard({
    this.windowSeconds = 5,
    this.dropRateThreshold = 6,
    this.windowsToDegrade = 2,
  });

  /// 单个判定窗口最短秒数（播放位置推进计，非墙钟，
  /// 暂停/缓冲不计入）。
  final double windowSeconds;

  /// 掉帧率阈值（帧/秒）：60 帧目标下持续丢 >6 帧/秒
  /// 即明显卡顿，补帧收益已被性能不足抵消。
  final double dropRateThreshold;

  /// 连续超阈值窗口数。
  final int windowsToDegrade;

  double? _basePosition;
  int? _baseDropped;
  int _badWindows = 0;

  int get badWindows => _badWindows;

  void reset() {
    _basePosition = null;
    _baseDropped = null;
    _badWindows = 0;
  }

  /// 喂一次采样：[positionSeconds] 当前播放位置，
  /// [droppedTotal] mpv 累计掉帧。返回 true 表示应降级。
  /// 位置回退/大跳（寻址、切集）与掉帧数回退只重置基线。
  bool sample({required double positionSeconds, required int droppedTotal}) {
    final basePosition = _basePosition;
    final baseDropped = _baseDropped;
    if (basePosition == null || baseDropped == null) {
      _basePosition = positionSeconds;
      _baseDropped = droppedTotal;
      return false;
    }
    final elapsed = positionSeconds - basePosition;
    final dropped = droppedTotal - baseDropped;
    if (elapsed < 0 || elapsed > windowSeconds * 4 || dropped < 0) {
      _basePosition = positionSeconds;
      _baseDropped = droppedTotal;
      _badWindows = 0;
      return false;
    }
    if (elapsed < windowSeconds) return false;
    _basePosition = positionSeconds;
    _baseDropped = droppedTotal;
    if (dropped / elapsed > dropRateThreshold) {
      _badWindows++;
    } else {
      _badWindows = 0;
    }
    return _badWindows >= windowsToDegrade;
  }
}
