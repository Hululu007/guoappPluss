import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../playback_session.dart';
import 'fade_presence.dart';
import 'player_surface.dart';

const _seekSpan = 120000;

/// 上下滑换集的防误触口径（默认关，设置 › 手势与操作）：
/// 先有死区，小幅抖动/误碰不算；之后按阻尼曲线累计，越滑阻力越大，
/// 原始位移约 110px 才达到触发线，且必须松手才切集，滑回去即取消。
const episodeSwipeDeadZone = 28.0;
const _episodeSwipeResistance = 90.0;
const _episodeSwipeTrigger = 54.0;

/// 阻尼后的有效位移：死区内为 0，之后渐近上限，不会线性冲过触发线。
double episodeSwipeDampedOffset(double rawOffset) {
  final travel = rawOffset.abs() - episodeSwipeDeadZone;
  if (travel <= 0) return 0;
  final damped =
      _episodeSwipeResistance *
      (1 - math.exp(-travel / _episodeSwipeResistance));
  return rawOffset < 0 ? -damped : damped;
}

/// 触发进度 0–1，给提示徽标画进度用。
double episodeSwipeProgress(double rawOffset) =>
    (episodeSwipeDampedOffset(rawOffset).abs() / _episodeSwipeTrigger).clamp(
      0.0,
      1.0,
    );

/// 松手时切几集：上滑（位移为负）下一集，下滑上一集，未达触发线不切。
int episodeSwipeStep(double rawOffset) {
  if (episodeSwipeDampedOffset(rawOffset).abs() < _episodeSwipeTrigger) {
    return 0;
  }
  return rawOffset < 0 ? 1 : -1;
}

enum VerticalSwipeAction { none, brightness, volume, episode }

/// 竖滑落点分工：换集与亮度/音量都开时，画面中间区换集、
/// 左右两侧调亮度/音量，互不抢手势；只开一个时整屏都是它。
VerticalSwipeAction verticalSwipeAction({
  required double startXFraction,
  required bool levels,
  required bool episodes,
}) {
  if (episodes && (!levels || (startXFraction > .32 && startXFraction < .68))) {
    return VerticalSwipeAction.episode;
  }
  if (!levels) return VerticalSwipeAction.none;
  return startXFraction < .5
      ? VerticalSwipeAction.brightness
      : VerticalSwipeAction.volume;
}

enum _Level { brightness, volume }

/// 横滑快进给系统边缘返回留的边（逻辑像素）：iOS 左缘返回手势
/// 区约 20，留 28 让快进拖动根本不进手势竞技场；Android 预测式
/// 返回左右缘都能滑，两边都留。边缘起滑归返回，稍靠里起滑归快进，
/// 不再靠竞技场抢赢决定这次滑动算什么。
const seekBackEdgeInset = 28.0;

/// 横滑快进是否从系统返回边缘起滑（是则快进不接管）。
bool seekStartsInBackEdge({
  required double startX,
  required double width,
  required TargetPlatform platform,
}) {
  if (startX < seekBackEdgeInset) return true;
  return platform == TargetPlatform.android &&
      width > 0 &&
      startX > width - seekBackEdgeInset;
}

/// 边缘起滑不参加竞技场的横拖识别器：[isPointerAllowed] 直接
/// 拒绝边缘指针，iOS 左缘返回 / Android 预测返回独占该次滑动。
@visibleForTesting
class SeekDragGestureRecognizer extends HorizontalDragGestureRecognizer {
  SeekDragGestureRecognizer({required this.isEdgeStart});

  final bool Function(Offset localPosition) isEdgeStart;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      !isEdgeStart(event.localPosition) && super.isPointerAllowed(event);
}

class SwipeControls extends StatefulWidget {
  const SwipeControls({
    super.key,
    required this.session,
    this.enabled = true,
    this.levels = false,
    this.episodes = false,
    required this.child,
  });
  final PlaybackSession session;
  final bool enabled;
  final bool levels;
  final bool episodes;
  final Widget child;

  @override
  State<SwipeControls> createState() => _SwipeControlsState();
}

class _SwipeControlsState extends State<SwipeControls> {
  int? _seekFrom;
  double _seekOffset = 0;
  _Level? _level;
  double? _value;
  double _pending = 0;
  bool _boostApplied = false;
  double? _episodeOffset;
  VerticalSwipeAction _verticalAction = VerticalSwipeAction.none;
  DateTime? _episodeSwitchedAt;

  /// 拖动中每帧只刷新指示徽标：移动事件 bump 此计数，
  /// 不再 setState 重跑整个 Stack/GestureDetector 子树构建。
  /// 起止/取消仍 setState（离散事件，且 didUpdateWidget 里
  /// 通知监听者会在 build 期触发子级 setState）。
  final _badgeRevision = ValueNotifier<int>(0);

  @override
  void dispose() {
    _badgeRevision.dispose();
    super.dispose();
  }

  PlaybackSession get _session => widget.session;

  @override
  void didUpdateWidget(SwipeControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _seekCancel();
      _levelEnd();
      _episodeCancel();
      return;
    }
    // 设置中途关掉对应手势，正在进行的那一路立即取消，不留半截状态。
    if (!widget.episodes) _episodeCancel();
    if (!widget.levels) _levelEnd();
  }

  int get _duration => _session.player.state.duration.inMilliseconds;

  int get _seekTarget => (_seekFrom! + _seekOffset).round().clamp(0, _duration);

  void _seekStart(DragStartDetails _) {
    if (!_session.ready || _duration <= 0) return;
    setState(() {
      _seekFrom = _session.player.state.position.inMilliseconds;
      _seekOffset = 0;
    });
  }

  void _seekUpdate(DragUpdateDetails details) {
    final from = _seekFrom;
    if (from == null) return;
    final span = math.min(_duration, _seekSpan);
    final offset = _seekOffset + details.delta.dx / context.size!.width * span;
    _seekOffset = offset.clamp(-from, _duration - from).toDouble();
    _badgeRevision.value++;
  }

  void _seekEnd(DragEndDetails _) {
    if (_seekFrom == null) return;
    final target = _seekTarget;
    setState(() => _seekFrom = null);
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _seekCancel() {
    if (_seekFrom != null) setState(() => _seekFrom = null);
  }

  Future<void> _levelStart(_Level level) async {
    setState(() {
      _level = level;
      _value = null;
      _pending = 0;
      _boostApplied = false;
    });
    // 音量增强开启且已在增强区时，手势值域为 0–2：0–1 是系统音量，
    // 1–2 是播放器增益（100%–200%），从当前增益接着滑。
    final playerVolume = _session.player.state.volume;
    if (level == _Level.volume && _session.volumeBoost && playerVolume > 100) {
      _boostApplied = true;
      _apply(1 + (playerVolume - 100) / 100 + _pending);
      return;
    }
    final value = await (level == _Level.brightness
        ? AppDevice.brightness()
        : AppDevice.volume());
    if (!mounted || _level != level || _value != null) return;
    if (value == null) return setState(() => _level = null);
    _apply(value + _pending);
  }

  void _levelUpdate(DragUpdateDetails details) {
    if (_level == null) return;
    final delta = -details.delta.dy / context.size!.height;
    if (_value case final value?) {
      _apply(value + delta);
    } else {
      _pending += delta;
    }
  }

  void _apply(double value) {
    final boost = _level == _Level.volume && _session.volumeBoost;
    final next = value.clamp(0.0, boost ? 2.0 : 1.0);
    _value = next;
    _badgeRevision.value++;
    if (_level == _Level.brightness) {
      unawaited(AppDevice.setBrightness(next));
    } else if (next <= 1) {
      unawaited(AppDevice.setVolume(next));
      if (_boostApplied) {
        _boostApplied = false;
        _session.setVolume(100);
      }
    } else {
      unawaited(AppDevice.setVolume(1));
      _boostApplied = true;
      _session.setVolume(100 + (next - 1) * 100);
    }
  }

  void _levelEnd() {
    if (_level != null) setState(() => _level = null);
  }

  int get _episodeStep => episodeSwipeStep(_episodeOffset ?? 0);

  void _verticalStart(DragStartDetails details) {
    final width = context.size?.width ?? 0;
    var action = verticalSwipeAction(
      startXFraction: width <= 0 ? .5 : details.localPosition.dx / width,
      levels: widget.levels,
      episodes: widget.episodes,
    );
    // 刚切完集的冷却期内不再接换集手势，连滑不会连跳两集。
    final switchedAt = _episodeSwitchedAt;
    if (action == VerticalSwipeAction.episode &&
        switchedAt != null &&
        DateTime.now().difference(switchedAt) <
            const Duration(milliseconds: 900)) {
      action = VerticalSwipeAction.none;
    }
    _verticalAction = action;
    switch (action) {
      case VerticalSwipeAction.episode:
        setState(() => _episodeOffset = 0);
      case VerticalSwipeAction.brightness:
        unawaited(_levelStart(_Level.brightness));
      case VerticalSwipeAction.volume:
        unawaited(_levelStart(_Level.volume));
      case VerticalSwipeAction.none:
        break;
    }
  }

  void _verticalUpdate(DragUpdateDetails details) {
    switch (_verticalAction) {
      case VerticalSwipeAction.episode:
        final offset = _episodeOffset;
        if (offset != null) {
          _episodeOffset = offset + details.delta.dy;
          _badgeRevision.value++;
        }
      case VerticalSwipeAction.brightness:
      case VerticalSwipeAction.volume:
        _levelUpdate(details);
      case VerticalSwipeAction.none:
        break;
    }
  }

  void _verticalEnd(DragEndDetails details) {
    final action = _verticalAction;
    _verticalAction = VerticalSwipeAction.none;
    switch (action) {
      case VerticalSwipeAction.episode:
        _episodeEnd(details);
      case VerticalSwipeAction.brightness:
      case VerticalSwipeAction.volume:
        _levelEnd();
      case VerticalSwipeAction.none:
        break;
    }
  }

  void _verticalCancel() {
    _verticalAction = VerticalSwipeAction.none;
    _levelEnd();
    _episodeCancel();
  }

  void _episodeEnd(DragEndDetails details) {
    final step = _episodeStep;
    _episodeCancel();
    if (step == 0) return;
    // 松手前反向甩回（想取消）不切集；只认滑够距离，不认快速轻甩。
    final velocity = details.velocity.pixelsPerSecond.dy;
    if ((step == 1 && velocity > 400) || (step == -1 && velocity < -400)) {
      return;
    }
    if (step == 1 ? !_session.hasNextOrSeason : !_session.hasPrevious) return;
    _episodeSwitchedAt = DateTime.now();
    unawaited(step == 1 ? _session.next() : _session.previous());
  }

  void _episodeCancel() {
    if (_episodeOffset != null) setState(() => _episodeOffset = null);
  }

  Widget? _episodeBadge() {
    final offset = _episodeOffset;
    if (offset == null) return null;
    final progress = episodeSwipeProgress(offset);
    if (progress <= 0) return null;
    final step = _episodeStep;
    final up = offset < 0;
    final label = step != 0
        ? (up
              ? _session.hasNext
                    ? tr('松手播放下一集')
                    : _session.hasNextOrSeason
                    ? tr('松手播放下一季')
                    : tr('已经是最后一集')
              : _session.hasPrevious
              ? tr('松手播放上一集')
              : tr('已经是第一集'))
        : up
        ? _session.hasNext
              ? tr('继续上滑播放下一集')
              : _session.hasNextOrSeason
              ? tr('继续上滑播放下一季')
              : tr('已经是最后一集')
        : _session.hasPrevious
        ? tr('继续下滑播放上一集')
        : tr('已经是第一集');
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(
              up
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              size: 22,
              color: Colors.white,
            ),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        SizedBox(
          width: 140,
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 4,
            borderRadius: BorderRadius.circular(2),
            color: Colors.white,
            backgroundColor: Colors.white.withValues(alpha: .25),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final seek =
        widget.enabled &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final vertical = seek && (widget.levels || widget.episodes);
    return Stack(
      fit: StackFit.expand,
      children: [
        RawGestureDetector(
          gestures: {
            if (seek)
              SeekDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    SeekDragGestureRecognizer
                  >(
                    () => SeekDragGestureRecognizer(
                      isEdgeStart: (position) => seekStartsInBackEdge(
                        startX: position.dx,
                        width: context.size?.width ?? 0,
                        platform: defaultTargetPlatform,
                      ),
                    ),
                    (recognizer) => recognizer
                      ..onStart = _seekStart
                      ..onUpdate = _seekUpdate
                      ..onEnd = _seekEnd
                      ..onCancel = _seekCancel,
                  ),
          },
          child: GestureDetector(
            onVerticalDragStart: vertical ? _verticalStart : null,
            onVerticalDragUpdate: vertical ? _verticalUpdate : null,
            onVerticalDragEnd: vertical ? _verticalEnd : null,
            onVerticalDragCancel: vertical ? _verticalCancel : null,
            child: widget.child,
          ),
        ),
        ValueListenableBuilder<int>(
          valueListenable: _badgeRevision,
          builder: (context, _, _) {
            final episodeBadge = _episodeBadge();
            final level = _level;
            final value = _value;
            return FadePresence(
              child: _seekFrom != null
                  ? _badge(_seekLabel())
                  : level != null && value != null
                  ? _badge(_levelBar(level, value))
                  : episodeBadge != null
                  ? _badge(episodeBadge)
                  : null,
            );
          },
        ),
      ],
    );
  }

  Widget _badge(Widget child) => IgnorePointer(
    child: Align(
      alignment: const Alignment(0, -.4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: child,
      ),
    ),
  );

  Widget _seekLabel() => Text.rich(
    TextSpan(
      text: formatClock(Duration(milliseconds: _seekTarget)),
      children: [
        TextSpan(
          text: ' / ${formatClock(_session.player.state.duration)}',
          style: TextStyle(color: Colors.white.withValues(alpha: .6)),
        ),
      ],
    ),
    style: const TextStyle(
      color: Colors.white,
      fontSize: 22,
      fontWeight: FontWeight.w700,
      fontFeatures: [FontFeature.tabularFigures()],
    ),
  );

  Widget _levelBar(_Level level, double value) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 10,
    children: [
      Icon(
        level == _Level.brightness
            ? Icons.brightness_6_rounded
            : value == 0
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        size: 22,
        color: Colors.white,
      ),
      SizedBox(
        width: 120,
        child: LinearProgressIndicator(
          value:
              value.clamp(0.0, 2.0) /
              (level == _Level.volume && _session.volumeBoost ? 2 : 1),
          minHeight: 4,
          borderRadius: BorderRadius.circular(2),
          color: Colors.white,
          backgroundColor: Colors.white.withValues(alpha: .25),
        ),
      ),
      if (level == _Level.volume)
        Text(
          value > 1
              ? tr('{0}% · 增强', [(100 + (value - 1) * 100).round()])
              : '${(value * 100).round()}%',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
    ],
  );
}
