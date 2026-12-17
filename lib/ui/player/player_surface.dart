import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../android_exo_player.dart';
import '../../app_language.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_recovery.dart';
import '../../playback_session.dart';
import '../../source_account.dart';
import '../app_scope.dart';
import '../settings/diagnostics_actions.dart';
import '../settings/source_account_view.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'custom_speed_slider.dart';
import 'danmaku_overlay.dart';
import 'episode_grid.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'playback_state_badge.dart';
import 'player_lock.dart';
import 'player_tap_gesture.dart';
import 'player_season_strip.dart';
import 'player_status.dart';
import 'player_video.dart';
import 'skip_settings.dart';
import 'swipe_controls.dart';

String formatClock(Duration value) {
  final seconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}

enum _Popup { quality, speed, fit, skip, sleep, volume }

class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.handle,
    required this.hint,
    this.touch = false,
    required this.fullscreen,
    required this.wide,
    required this.onFullscreen,
    this.onWide,
    this.onWheel,
    this.onPointerDown,
    this.onMiniWindow,
    this.episodesButton = true,
    required this.onSurface,
    required this.onSay,
    this.videoVisible = true,
  });
  final PlaybackHandle handle;
  final ValueListenable<String> hint;
  final bool touch;
  final bool fullscreen;
  final bool wide;
  final VoidCallback onFullscreen;
  final VoidCallback? onWide;
  final bool Function(PointerSignalEvent)? onWheel;
  final bool Function(PointerDownEvent)? onPointerDown;
  final VoidCallback? onMiniWindow;

  /// 外层已有常驻选集侧栏时关掉工具栏选集键，避免同屏两个选集入口。
  final bool episodesButton;
  final VoidCallback onSurface;
  final ValueChanged<String> onSay;
  final bool videoVisible;

  @override
  State<PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<PlayerSurface> {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _links = {for (final popup in _Popup.values) popup: LayerLink()};
  Timer? _hideTimer;
  Timer? _pointerTimer;
  Timer? _closeTimer;
  Timer? _tapTimer;
  Timer? _streakTimer;
  int? _primaryPointer;
  Offset? _primaryDown;
  int? _secondaryPointer;
  Offset? _secondaryDown;
  Offset? _lastDesktopTap;
  int _streak = 0;
  int _streakTaps = 0;
  bool _holding = false;
  bool _visible = true;
  bool _episodesOpen = false;
  bool _overBar = false;
  bool _pointer = false;
  _Popup? _popup;
  // 拖动只动指示器：局部刷新，不整面 setState（见竖屏同口径）。
  final _seekValue = ValueNotifier<double?>(null);
  double? _seekTarget;
  Timer? _seekTimer;
  Player? _bound;
  final _textWidthCache = <(String, bool, TextScaler), double>{};

  PlaybackSession get _session => widget.handle.session;

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue.value = null;
  }

  @override
  void initState() {
    super.initState();
    _session.addListener(_bind);
    _session.skipNotice.addListener(_onSkipNotice);
    _bind();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
  }

  @override
  void didUpdateWidget(PlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle.session, _session)) {
      oldWidget.handle.session.removeListener(_bind);
      oldWidget.handle.session.skipNotice.removeListener(_onSkipNotice);
      _session.addListener(_bind);
      _session.skipNotice.addListener(_onSkipNotice);
      _bind();
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
    }
  }

  void _onSkipNotice() {
    if (!mounted) return;
    final message = _session.takePendingSkipNotice();
    if (message != null) widget.onSay(message);
  }

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
          _refresh();
        }
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.volume]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) {
          _scheduleHide();
        } else if (_session.paused) {
          // 暂停呼出菜单且不自动藏（中心/底栏/空格/双击中间同路）。
          _visible = true;
        }
        _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _session.removeListener(_bind);
    _session.skipNotice.removeListener(_onSkipNotice);
    _hideTimer?.cancel();
    _pointerTimer?.cancel();
    _closeTimer?.cancel();
    _seekTimer?.cancel();
    _seekValue.dispose();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    if (_holding) _session.endBoost();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool get _controlsVisible =>
      !_session.locked &&
      (_visible ||
          _episodesOpen ||
          _session.paused ||
          _session.stalled ||
          !_session.ready);

  bool get _lockable => widget.touch && widget.fullscreen && !desktopPlatform;

  void _lock() {
    _pressEnd();
    _tapTimer?.cancel();
    _hideTimer?.cancel();
    if (_streak != 0) setState(_commitStreak);
    _close();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    widget.onSay(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    widget.onSay(tr('已解锁'));
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(Duration(milliseconds: widget.touch ? 3000 : 500), () {
      final state = _session.player.state;
      if (!mounted ||
          _overBar ||
          _episodesOpen ||
          _popup != null ||
          _seekValue.value != null ||
          !state.playing ||
          state.buffering ||
          _session.boosting) {
        return;
      }
      setState(() => _visible = false);
    });
  }

  void _movePointer() {
    if (!_pointer) setState(() => _pointer = true);
    _pointerTimer?.cancel();
    _pointerTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _pointer = false);
    });
  }

  void _show() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _open(_Popup popup) {
    _closeTimer?.cancel();
    if (_popup != popup) setState(() => _popup = popup);
    _show();
  }

  void _closeLater() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 200), _close);
  }

  void _close() {
    _closeTimer?.cancel();
    if (!mounted || _popup == null) return;
    setState(() => _popup = null);
    _scheduleHide();
  }

  int _tapSide(double x, double width) =>
      !widget.fullscreen || !_session.store.playbackPreferences.doubleTapSeek
      ? 0
      : x < width / 4
      ? -1
      : x > width * 3 / 4
      ? 1
      : 0;

  bool _streakIntercept(TapUpDetails details, double width) {
    if (_streak == 0) return false;
    final side = _tapSide(details.localPosition.dx, width);
    if (side == _streak.sign) {
      _streakTap(side);
    } else {
      setState(_commitStreak);
    }
    return true;
  }

  /// 双击既有分工：小屏进全屏；全屏中间暂停/继续、两侧快进退。
  void _doubleTap(TapUpDetails details, double width) {
    widget.onSurface();
    final side = _tapSide(details.localPosition.dx, width);
    if (!widget.fullscreen) {
      widget.onFullscreen();
    } else if (side == 0) {
      _session.togglePlayback();
    } else {
      _startStreak(side);
    }
  }

  /// PC 鼠标单击/平板触摸单击只显/隐菜单，画面不暂停
  /// （Jordan 2026-12-17 纠正定版）：第一下呼出菜单、再点
  /// 藏起，暂停/继续走中心按钮、底栏或空格。暂停/卡住/
  /// 未就绪/选集开着时菜单常显，单击不藏（恢复播放入口
  /// 不能消失）。选集/弹窗开时点外由遮罩关，不走这里。
  void _singleTap() {
    widget.onSurface();
    if (_visible &&
        !_session.paused &&
        !_session.stalled &&
        _session.ready &&
        !_episodesOpen &&
        _popup == null) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _wheel(PointerSignalEvent event) {
    if (_overBar || _popup != null) return;
    widget.onWheel?.call(event);
  }

  void _pointerDown(PointerDownEvent event) {
    if (_overBar || _popup != null) return;
    widget.onPointerDown?.call(event);
  }

  void _desktopPointerDown(PointerDownEvent event) {
    _pointerDown(event);
    if (event.buttons == kPrimaryMouseButton) {
      _primaryPointer = event.pointer;
      _primaryDown = event.position;
    } else if (event.buttons == kSecondaryMouseButton) {
      _secondaryPointer = event.pointer;
      _secondaryDown = event.position;
    }
  }

  void _desktopPointerMove(PointerMoveEvent event) {
    if (event.pointer == _primaryPointer &&
        _primaryDown != null &&
        (event.position - _primaryDown!).distance > kTouchSlop) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer &&
        _secondaryDown != null &&
        (event.position - _secondaryDown!).distance > kTouchSlop) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _desktopPointerUp(PointerUpEvent event) {
    if (event.pointer == _primaryPointer) {
      // 倍速等弹窗开着时点面板外只关弹窗，不暂停、不翻转显隐
      // （触摸面已有遮罩拦截，桌面此前会穿透到单击显/隐）。
      if (_popup != null) {
        _primaryPointer = null;
        _primaryDown = null;
        _tapTimer?.cancel();
        _lastDesktopTap = null;
        _close();
        return;
      }
      final down = _primaryDown;
      _primaryPointer = null;
      _primaryDown = null;
      if (down == null || (event.position - down).distance > kTouchSlop) {
        return;
      }
      if ((_tapTimer?.isActive ?? false) &&
          _lastDesktopTap != null &&
          (event.position - _lastDesktopTap!).distance <= kDoubleTapSlop) {
        _tapTimer!.cancel();
        _lastDesktopTap = null;
        widget.onFullscreen();
        return;
      }
      _lastDesktopTap = event.position;
      _tapTimer?.cancel();
      // PC 鼠标单击只显/隐菜单不暂停，双击进/出全屏不变；
      // 等双击窗口过完才触发，双击不先翻转菜单再翻回来。
      _tapTimer = Timer(kDoubleTapTimeout, () {
        _lastDesktopTap = null;
        if (!mounted) return;
        _singleTap();
      });
      return;
    }
    if (event.pointer == _secondaryPointer) {
      final down = _secondaryDown;
      _secondaryPointer = null;
      _secondaryDown = null;
      if (down == null ||
          widget.fullscreen ||
          (event.position - down).distance > kTouchSlop) {
        return;
      }
      widget.onWide?.call();
    }
  }

  void _desktopPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _primaryPointer) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _startStreak(int side) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    _streakTaps = 0;
    unawaited(HapticFeedback.selectionClick());
    _armStreak();
  }

  void _streakTap(int side) {
    _streakTaps++;
    if (_streakTaps.isEven) {
      _streak += side;
      unawaited(HapticFeedback.selectionClick());
    }
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(_commitStreak);
    });
    setState(() {});
  }

  void _commitStreak() {
    _streakTimer?.cancel();
    final steps = _streak;
    _streak = 0;
    final state = _session.player.state;
    if (steps == 0 || !_session.ready || state.duration <= Duration.zero) {
      return;
    }
    final target = (state.position.inMilliseconds + steps * 10000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _pressStart() {
    if (!_session.ready) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    _holding = true;
  }

  void _pressEnd() {
    if (!_holding) return;
    _holding = false;
    _session.endBoost();
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    _close();
    widget.onSurface();
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openDanmakuSettings() async {
    _close();
    _hideTimer?.cancel();
    _overBar = false;
    await showDanmakuSettingsDrawer(
      context,
      session: _session,
      onFailure: _saveFailed,
    );
    if (!mounted) return;
    widget.onSurface();
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final state = _session.player.state;
      final locked = _session.locked;
      final visible = _controlsVisible;
      final popup = visible ? _popup : null;
      return MouseRegion(
        onHover: (_) => _movePointer(),
        cursor: visible || _pointer
            ? MouseCursor.defer
            : SystemMouseCursors.none,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: PlayerVideo(
                key: ValueKey(_session.player),
                handle: widget.handle,
                player: _session.player,
                fit: _session.videoFit,
                visible: widget.videoVisible,
              ),
            ),
            DanmakuOverlay(
              controller: _session.danmaku,
              video: _session.videoSize,
              fit: _session.videoFit,
              style: _session.danmakuStyle,
            ),
            if (widget.touch)
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _wheel,
                onPointerDown: _pointerDown,
                child: SwipeControls(
                  session: _session,
                  enabled: widget.fullscreen && !locked,
                  levels: _session.store.playbackPreferences.swipeLevels,
                  episodes: _session.store.playbackPreferences.swipeEpisodes,
                  child: PlayerTapGestureDetector(
                    enabled: !locked,
                    isHolding: () => _holding,
                    onSingleTap: _singleTap,
                    onDoubleTap: _doubleTap,
                    onTapIntercept: _streakIntercept,
                    onLongPressStart: (_) => _pressStart(),
                    onLongPressEnd: (_) => _pressEnd(),
                    onLongPressCancel: _pressEnd,
                  ),
                ),
              )
            else
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _wheel,
                onPointerDown: _desktopPointerDown,
                onPointerMove: _desktopPointerMove,
                onPointerUp: _desktopPointerUp,
                onPointerCancel: _desktopPointerCancel,
              ),
            FadePresence(
              duration: Motion.medium,
              child: switch (_session.error) {
                final error? => PlaybackFailure(
                  session: _session,
                  error: error,
                ),
                null => null,
              },
            ),
            FadePresence(
              scaleFrom: .9,
              child: _streak != 0 ? _streakBadge() : null,
            ),
            RepaintBoundary(
              child: IgnorePointer(
                ignoring: !visible,
                child: ExcludeFocus(
                  excluding: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: state.playing
                        ? const Duration(milliseconds: 180)
                        : Duration.zero,
                    child: Listener(
                      onPointerDown: widget.touch
                          ? (_) => _scheduleHide()
                          : null,
                      child: _controls(context, visible),
                    ),
                  ),
                ),
              ),
            ),
            // 卡住/加载层在播控之上：换线路按钮可点可聚焦，
            // 不被手势层/中心播放钮吞掉。
            FadePresence(
              duration: Motion.medium,
              child: _session.ready && _session.stalled
                  ? Center(child: PlaybackStalled(session: _session))
                  : null,
            ),
            FadePresence(
              duration: Motion.medium,
              child: _session.loading
                  ? PlaybackLoading(session: _session)
                  : null,
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 80,
              child: MouseRegion(
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _overBar = true,
                onHover: (_) => _show(),
                onExit: (_) {
                  _overBar = false;
                  _scheduleHide();
                },
              ),
            ),
            if (_episodesOpen) ...[
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggleEpisodes,
                ),
              ),
              _episodesPanel(context),
            ],
            if (popup != null && widget.touch)
              GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close),
            if (popup != null)
              Positioned(
                left: 0,
                top: 0,
                child: CompositedTransformFollower(
                  link: _links[popup]!,
                  showWhenUnlinked: false,
                  targetAnchor: popup == _Popup.skip
                      ? Alignment.topRight
                      : Alignment.topCenter,
                  followerAnchor: popup == _Popup.skip
                      ? Alignment.bottomRight
                      : Alignment.bottomCenter,
                  offset: const Offset(0, -6),
                  child: MouseRegion(
                    onEnter: (_) => _closeTimer?.cancel(),
                    onExit: (_) => _closeLater(),
                    child: _PopupEnter(
                      key: ValueKey(popup),
                      child: _popupBody(context, popup),
                    ),
                  ),
                ),
              ),
            _hint(),
            if (_session.saveWarning case final warning?) _saveWarning(warning),
            PlayerLockOverlay(
              locked: locked,
              alignments: const [Alignment.centerLeft],
              padding: const EdgeInsets.only(left: 20, right: 20),
              onUnlock: _unlock,
              onBlocked: () => widget.onSay(tr('已锁定，点击锁图标解锁')),
            ),
          ],
        ),
      );
    },
  );

  Widget _streakBadge() {
    final forward = _streak > 0;
    return IgnorePointer(
      child: Align(
        alignment: Alignment(forward ? .75 : -.75, 0),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .5),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                forward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                size: 20,
                color: Colors.white,
              ),
              Text(
                tr('{0} {1} 秒', [
                  forward ? tr('快进') : tr('快退'),
                  _streak.abs() * 10,
                ]),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, bool visible) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: double.infinity,
              height: 200,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xC7000000)],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (visible && _session.ready && _popup == null && !_episodesOpen)
          Center(
            child: PlayerCenterPlayButton(
              key: const ValueKey('center-play'),
              paused: _session.paused,
              onPressed: () {
                widget.onSurface();
                _show();
                _session.togglePlayback();
              },
            ),
          ),
        if (_lockable)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: 6,
          right: 6,
          bottom: 52,
          height: 28,
          child: RepaintBoundary(
            child: PlaybackProgressBuilder(
              player: _session.player,
              active: visible,
              builder: (context) => ValueListenableBuilder<double?>(
                valueListenable: _seekValue,
                builder: (context, _, _) => _slider(context, colors),
              ),
            ),
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 10,
          height: 48,
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _toolbar(context, constraints.maxWidth, visible),
          ),
        ),
        if (widget.fullscreen) ...[
          const IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: double.infinity,
                height: 110,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xB3000000), Color(0x00000000)],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 12,
            right: 20,
            top: 8,
            height: 56,
            child: Row(
              children: [
                _icon(
                  Icons.arrow_back_rounded,
                  tr('退出全屏'),
                  widget.onFullscreen,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _session.detail.drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          shadows: [
                            Shadow(color: Color(0x66000000), blurRadius: 2),
                          ],
                        ),
                      ),
                      Text(
                        _session.episode.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .78),
                          fontSize: 12,
                          shadows: const [
                            Shadow(color: Color(0x66000000), blurRadius: 2),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (_session.preferences.showNetworkSpeed) ...[
                  NetworkSpeedText(
                    session: _session,
                    active: visible,
                    style: _statusStyle,
                  ),
                  const SizedBox(width: 12),
                ],
                if (_session.preferences.showClock)
                  ClockText(style: _statusStyle, active: visible),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _slider(BuildContext context, ColorScheme colors) {
    final state = _session.player.state;
    final duration = state.duration;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position =
        (_seekValue.value ?? state.position.inMilliseconds.toDouble()).clamp(
          0.0,
          max,
        );
    final skip = skipTrackFractions(_session.skipRange, duration);
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        trackShape: SkipProgressTrackShape(
          introFraction: skip.intro,
          outroFraction: skip.outro,
          markerColor: colors.primaryFixedDim.withValues(alpha: .72),
        ),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
            0.0,
            max,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: _session.ready && duration > Duration.zero
              ? (_) {
                  _hideTimer?.cancel();
                  _seekTimer?.cancel();
                  _seekTarget = null;
                }
              : null,
          onChanged: _session.ready && duration > Duration.zero
              ? (value) => _seekValue.value = value
              : null,
          onChangeEnd: (value) {
            if (_session.ready && duration > Duration.zero) {
              _seekTarget = value;
              _seekTimer?.cancel();
              _seekTimer = Timer(const Duration(seconds: 2), () {
                if (mounted) _endSeek();
              });
              unawaited(_session.seekTo(Duration(milliseconds: value.round())));
            } else {
              _endSeek();
            }
            widget.onSurface();
            _scheduleHide();
          },
        ),
      ),
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  static const _iconSlot = 48.0;

  static TextStyle _textButtonStyle(bool bold) => TextStyle(
    fontSize: 14,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
  );

  double _textWidth(String text, TextStyle style, {bool bold = false}) {
    final scaler = MediaQuery.textScalerOf(context);
    final key = (text, bold, scaler);
    final cached = _textWidthCache[key];
    if (cached != null) return cached;
    if (_textWidthCache.length > 64) _textWidthCache.clear();
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return _textWidthCache[key] = width;
  }

  double _textSlot(String text, {bool bold = false}) {
    final width = _textWidth(text, _textButtonStyle(bold), bold: bold) + 28;
    return width < 64 ? 64 : width;
  }

  Widget _toolbar(BuildContext context, double width, bool visible) {
    final colors = Theme.of(context).colorScheme;
    final state = _session.player.state;
    // 图标以播放意图为准：缓冲时内核 playing=false，
    // 不能把暂停键画成播放键。
    final playing = !_session.paused;
    final ready = _session.ready;
    final sleeping = _session.sleepAt != null || _session.sleepAtEpisodeEnd;
    final clockSample = state.duration.inSeconds >= 3600
        ? '0:00:00 / ${formatClock(state.duration)}'
        : '00:00 / ${formatClock(state.duration)}';
    final clockStyle = TextStyle(
      fontSize: 12,
      color: Colors.white.withValues(alpha: .86),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final speed = speedLabel(_session.speed);
    // 固定占位：上集/播放/下集 +（非全屏时）全屏键；全屏退出在顶栏返回键。
    var room =
        width -
        _iconSlot * (widget.fullscreen ? 3 : 4) -
        8 -
        _textWidth(clockSample, clockStyle);
    bool fits(double slot) {
      if (room < slot) {
        room = 0;
        return false;
      }
      room -= slot;
      return true;
    }

    final showEpisodes = widget.episodesButton && fits(_iconSlot);
    // 宽屏已开启时退出钮必须优先占位：窄窗下原先排在可选钮后面
    // 被挤掉，只剩右键/返回能退，用户以为卡在宽屏。触屏被右键
    // 带进宽屏时同理要给退出钮。
    final showWide =
        (!widget.touch || widget.wide) &&
        !widget.fullscreen &&
        widget.onWide != null &&
        fits(_iconSlot);
    final showSpeed = fits(_textSlot(speed, bold: true));
    final showQuality = fits(_textSlot(_session.qualityLabelWithInterpolation));
    final showDanmaku = _session.danmakuSupported && fits(_iconSlot + 4);
    final showVolume = !widget.touch && fits(_iconSlot);
    final showDanmakuSettings = showDanmaku && fits(_iconSlot);
    final showFit = !_session.audio && fits(_iconSlot);
    final showSkip = fits(_iconSlot);
    final showMiniWindow = widget.onMiniWindow != null && fits(_iconSlot);
    final showSleep = fits(_iconSlot);
    final showBackground =
        MediaControls.backgroundToggleSupported && fits(_iconSlot);
    final showCast = castSupported && fits(_iconSlot);
    return Row(
      children: [
        _icon(
          Icons.skip_previous_rounded,
          tr('上一集'),
          _session.hasPrevious ? () => unawaited(_session.previous()) : null,
        ),
        _icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          playing ? tr('暂停') : tr('播放'),
          ready ? _session.togglePlayback : null,
          size: 48,
          iconSize: 30,
          animated: true,
        ),
        _icon(
          Icons.skip_next_rounded,
          tr('下一集'),
          _session.hasNextOrSeason ? () => unawaited(_session.next()) : null,
        ),
        const SizedBox(width: 8),
        PlaybackProgressBuilder(
          player: _session.player,
          active: visible,
          listenBuffer: false,
          builder: (context) => ValueListenableBuilder<double?>(
            valueListenable: _seekValue,
            builder: (context, seekValue, _) {
              final current = _session.player.state;
              final position = seekValue != null
                  ? Duration(milliseconds: seekValue.round())
                  : current.position;
              return Text(
                '${formatClock(position)} / ${formatClock(current.duration)}',
                maxLines: 1,
                style: clockStyle,
              );
            },
          ),
        ),
        if (showDanmaku) ...[
          const SizedBox(width: 4),
          _icon(
            _session.danmakuEnabled
                ? Icons.subtitles_rounded
                : Icons.subtitles_off_rounded,
            _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
            () => _change(_session.toggleDanmaku),
            color: _session.danmakuEnabled ? colors.primary : null,
            animated: true,
          ),
          if (showDanmakuSettings)
            _icon(
              Icons.tune_rounded,
              tr('弹幕设置'),
              () => unawaited(_openDanmakuSettings()),
            ),
        ],
        const Spacer(),
        if (showEpisodes)
          _icon(Icons.grid_view_rounded, tr('选集'), _toggleEpisodes),
        if (showQuality)
          _popupTarget(
            _Popup.quality,
            _text(
              _session.qualityLabelWithInterpolation,
              tr('清晰度'),
              ready && !_session.local ? () => _open(_Popup.quality) : null,
            ),
          ),
        if (showSpeed)
          _popupTarget(
            _Popup.speed,
            _text(
              speed,
              tr('倍速'),
              ready ? () => _open(_Popup.speed) : null,
              bold: true,
            ),
          ),
        if (showFit)
          _popupTarget(
            _Popup.fit,
            _icon(
              Icons.aspect_ratio_rounded,
              tr('画面比例 · {0}', [_session.videoFit.label]),
              () => _open(_Popup.fit),
              color: _session.videoFit == VideoFit.auto ? null : colors.primary,
            ),
          ),
        if (showSkip)
          _popupTarget(
            _Popup.skip,
            _icon(
              Icons.double_arrow_rounded,
              tr('跳过片头片尾 · {0}', [skipRangeSummary(_session.skipRange)]),
              () => _open(_Popup.skip),
              color: _session.skipRange.enabled ? colors.primary : null,
            ),
          ),
        if (showSleep)
          _popupTarget(
            _Popup.sleep,
            _icon(
              sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
              sleepTimerLabel(_session),
              () => _open(_Popup.sleep),
              color: sleeping ? colors.primary : null,
              animated: true,
            ),
          ),
        if (showBackground)
          _icon(
            _session.listenMode
                ? Icons.headphones_rounded
                : Icons.headphones_outlined,
            // 听剧把听书模式顶成常开：禁用并说明，不做假开关
            // （与播放设置表一致）。
            _session.listenOnly
                ? tr('听剧中始终继续播放')
                : _session.listenMode
                ? tr('关闭听书模式')
                : tr('开启听书模式'),
            _session.listenOnly
                ? null
                : () => unawaited(
                    _change(() async {
                      final next = !_session.listenMode;
                      await _session.setListenMode(next);
                      widget.onSay(next ? tr('已开启听书模式') : tr('已关闭听书模式'));
                    }),
                  ),
            color: _session.listenMode ? colors.primary : null,
            animated: true,
          ),
        if (showVolume)
          _popupTarget(
            _Popup.volume,
            _icon(
              state.volume == 0
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              state.volume == 0 ? tr('取消静音') : tr('静音'),
              () => _session.toggleMute(),
              animated: true,
            ),
          ),
        if (showMiniWindow)
          _icon(
            Icons.picture_in_picture_alt_rounded,
            tr('画中画'),
            widget.onMiniWindow,
          ),
        if (showCast)
          _icon(Icons.cast_rounded, tr('投屏'), () {
            _close();
            unawaited(startCast(context, _session));
          }),
        if (showWide)
          _icon(
            Icons.width_wide_rounded,
            widget.wide ? tr('退出宽屏') : tr('宽屏'),
            widget.onWide,
            color: widget.wide ? colors.primary : null,
          ),
        if (!widget.fullscreen)
          _icon(
            Icons.fullscreen_rounded,
            tr('全屏'),
            widget.onFullscreen,
            animated: true,
          ),
      ],
    );
  }

  void _toggleEpisodes() {
    _close();
    setState(() => _episodesOpen = !_episodesOpen);
    if (_episodesOpen) {
      _hideTimer?.cancel();
      if (!_visible) setState(() => _visible = true);
    } else {
      widget.onSurface();
      _scheduleHide();
    }
  }

  /// 横屏/全屏选集侧栏：不用退回竖屏即可换集、换线。
  Widget _episodesPanel(BuildContext context) {
    final session = _session;
    final width = MediaQuery.sizeOf(context).width;
    return Positioned(
      top: 0,
      right: 0,
      bottom: 0,
      width: width < 420 ? width * .86 : 360,
      child: Material(
        color: const Color(0xF2141414),
        child: SafeArea(
          left: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('选集 · {0}', [
                          episodeCountLabel(
                            session.detail.episodes.length,
                            ongoing:
                                session.detail.drama.releaseStatus == 'ongoing',
                          ),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _toggleEpisodes,
                      icon: const Icon(Icons.close_rounded),
                      color: Colors.white,
                      tooltip: tr('关闭'),
                    ),
                  ],
                ),
              ),
              // directPlay 跳过详情页后，全屏/宽屏选集面板也要
              // 有全季入口，与手机竖/横屏一致。
              if (session.detail.seasons.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: PlayerSeasonStrip(
                    session: session,
                    onFailure: widget.onSay,
                  ),
                ),
              if (session.detail.playLines.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    children: [
                      for (final line in session.detail.playLines)
                        ChoiceChip(
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              Text(line.name),
                              if (lineMark(
                                    id: line.id,
                                    selectedId: session.store.playLineOf(
                                      session.detail.drama.id,
                                    ),
                                    playingId: session.ready
                                        ? session.detail.lineId
                                        : null,
                                  )
                                  case final mark
                                  when mark != PlaybackMark.none)
                                PlaybackMarkBadge(
                                  mark: mark,
                                  onLight: line.id == session.detail.lineId,
                                ),
                            ],
                          ),
                          selected: line.id == session.detail.lineId,
                          onSelected: (_) => session.switchLine(line.id),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: EpisodeGrid(
                  episodes: session.detail.episodes,
                  current: session.index,
                  selecting: false,
                  selected: const {},
                  touch: widget.touch,
                  onSelectionChanged: () {},
                  onPick: (index) {
                    _toggleEpisodes();
                    if (index != session.index) {
                      unawaited(session.play(index));
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _popupTarget(_Popup popup, Widget child) {
    final enabled = popup != _Popup.quality || !_session.local;
    return CompositedTransformTarget(
      link: _links[popup]!,
      child: MouseRegion(
        onEnter: enabled && _session.ready ? (_) => _open(popup) : null,
        onExit: (_) => _closeLater(),
        child: child,
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
    bool animated = false,
  }) {
    final button = IconButton(
      onPressed: onPressed,
      icon: animated
          ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
          : Icon(icon),
      iconSize: iconSize,
      color: color ?? Colors.white,
      disabledColor: Colors.white.withValues(alpha: .36),
      style: IconButton.styleFrom(
        fixedSize: Size.square(size),
        overlayColor: Colors.transparent,
      ),
    );
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      child: widget.touch
          ? button
          : _HoverScale(enabled: onPressed != null, child: button),
    );
  }

  Widget _text(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) {
    final button = TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        overlayColor: Colors.transparent,
        textStyle: _textButtonStyle(bold),
      ),
      child: Text(text),
    );
    return Semantics(
      label: label,
      button: true,
      child: widget.touch
          ? button
          : _HoverScale(enabled: onPressed != null, child: button),
    );
  }

  Widget _popupBody(BuildContext context, _Popup popup) {
    final body = switch (popup) {
      _Popup.volume => _volume(context),
      _Popup.speed => SizedBox(
        width: 260,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _options<double>(
              values: playbackSpeeds.reversed.toList(),
              selected: _session.speed,
              label: speedLabel,
              onSelected: (value) => _change(() => _session.setSpeed(value)),
            ),
            CustomSpeedSlider(
              speed: _session.speed,
              dark: true,
              onSelected: (speed) => _change(() => _session.setSpeed(speed)),
            ),
          ],
        ),
      ),
      _Popup.quality => _options<int>(
        values: [..._session.qualities, 0],
        selected: _session.quality,
        label: (value) => value == 0 ? tr('自动') : '${value}P',
        markOf: (value) => qualityMark(
          option: value,
          selected: _session.quality,
          actual: _session.actualQuality,
        ),
        onSelected: (value) => _change(() => _session.setQuality(value)),
      ),
      _Popup.fit => _options<VideoFit>(
        values: VideoFit.values,
        selected: _session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => _change(() => _session.setVideoFit(value)),
      ),
      _Popup.skip => () {
        final dark = playerTheme(context);
        final maxHeight = (MediaQuery.sizeOf(context).height - 120).clamp(
          180.0,
          440.0,
        );
        return Theme(
          data: dark,
          child: DefaultTextStyle.merge(
            style: TextStyle(color: dark.colorScheme.onSurface),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 316, maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    Row(
                      spacing: 6,
                      children: [
                        const Icon(
                          Icons.double_arrow_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        Expanded(
                          child: Text(
                            tr('跳过片头片尾'),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (_session.skipRange.enabled)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: dark.colorScheme.primary.withValues(
                                alpha: .2,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              tr('已开启'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: dark.colorScheme.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SkipSettingsPanel(
                      session: _session,
                      onFailure: _saveFailed,
                      overlay: true,
                      onFeedback: widget.onSay,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }(),
      _Popup.sleep => _options<SleepChoice>(
        values: sleepChoices,
        selected: sleepChoices.firstWhere(
          (choice) => choice.selected(_session),
        ),
        label: (value) => value.label,
        onSelected: (value) => _change(() async => value.apply(_session)),
      ),
    };
    return Material(
      color: const Color(0xE0141414),
      borderRadius: BorderRadius.circular(12),
      child: Padding(padding: const EdgeInsets.all(6), child: body),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
    PlaybackMark Function(T)? markOf,
  }) {
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in values)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.white.withValues(alpha: .14),
              onTap: () => onSelected(value),
              child: Container(
                height: 36,
                constraints: const BoxConstraints(minWidth: 72),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    Text(
                      label(value),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: value == selected
                            ? FontWeight.w600
                            : FontWeight.w600,
                        color: value == selected
                            ? colors.primary
                            : Colors.white,
                      ),
                    ),
                    if (markOf?.call(value) case final mark?
                        when mark != PlaybackMark.none)
                      PlaybackMarkBadge(mark: mark),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _volume(BuildContext context) {
    final volume = _session.player.state.volume.clamp(0.0, _session.volumeMax);
    return SizedBox(
      width: 44,
      height: 156,
      child: Column(
        children: [
          Text(
            volume > 100 ? '${volume.round()}%' : '${volume.round()}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: -1,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: Colors.white,
                  thumbColor: Colors.white,
                  inactiveTrackColor: Colors.white.withValues(alpha: .25),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: ContainedSlider(
                  slider: Slider(
                    value: volume,
                    max: _session.volumeMax,
                    semanticFormatterCallback: (value) =>
                        tr('音量 {0}%', [value.round()]),
                    onChanged: _session.setVolume,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint() => ValueListenableBuilder(
    valueListenable: widget.hint,
    builder: (context, hint, _) {
      final boosting = _session.boosting;
      final text = boosting ? tr('倍速播放中') : hint;
      return FadePresence(
        child: text.isEmpty
            ? null
            : IgnorePointer(
                child: Align(
                  alignment: const Alignment(0, -.5),
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    padding: boosting
                        ? const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          )
                        : const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(
                        alpha: boosting ? .6 : .72,
                      ),
                      borderRadius: BorderRadius.circular(boosting ? 10 : 12),
                    ),
                    child: Text(
                      text,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: boosting ? 13 : 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _saveWarning(String warning) => Positioned(
    top: 12,
    left: 12,
    right: 12,
    child: Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: const Color(0xE6322424),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  warning,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              TextButton(
                onPressed: _session.saveProgress,
                child: Text(tr('重试保存')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PlaybackProgressBuilder extends StatefulWidget {
  const PlaybackProgressBuilder({
    super.key,
    required this.player,
    required this.builder,
    this.active = true,
    this.listenBuffer = true,
    this.minInterval = Duration.zero,
  });
  final Player player;
  final WidgetBuilder builder;
  final bool active;
  final bool listenBuffer;
  final Duration minInterval;

  @override
  State<PlaybackProgressBuilder> createState() =>
      _PlaybackProgressBuilderState();
}

class _PlaybackProgressBuilderState extends State<PlaybackProgressBuilder> {
  final List<StreamSubscription<Duration>> _subscriptions = [];
  final Stopwatch _throttle = Stopwatch();
  AndroidExoPlayer? _highFreqTarget;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player) ||
        oldWidget.active != widget.active ||
        oldWidget.listenBuffer != widget.listenBuffer ||
        oldWidget.minInterval != widget.minInterval) {
      _listen();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _cancel();
    if (!widget.active) return;
    if (widget.minInterval < const Duration(seconds: 1)) {
      final platform = widget.player.platform;
      if (platform is AndroidExoPlayer) {
        _highFreqTarget = platform;
        platform.addProgressConsumer();
      }
    }
    final stream = widget.player.stream;
    final streams = [stream.position, if (widget.listenBuffer) stream.buffer];
    for (final changes in streams) {
      _subscriptions.add(changes.listen(_onProgress));
    }
  }

  void _onProgress(Duration _) {
    if (!mounted) return;
    final interval = widget.minInterval;
    if (interval > Duration.zero) {
      if (_throttle.isRunning && _throttle.elapsed < interval) return;
      _throttle
        ..reset()
        ..start();
    }
    setState(() {});
  }

  void _cancel() {
    final target = _highFreqTarget;
    if (target != null) {
      _highFreqTarget = null;
      target.removeProgressConsumer();
    }
    _throttle
      ..stop()
      ..reset();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// 缓冲/加载超过这个时长仍没好，就在画面上浮现「换线路」，
/// 不让用户对着转圈干等或去选集面板里翻线路。
const switchLineHintAfter = Duration(seconds: 8);

/// 下一条可换线路（按顺序轮转，跳过当前线与空集线路）；
/// 单线路返回 null，UI 不浮现按钮。
String? nextSwitchableLineId(PlaybackSession session) => nextUntriedLineId(
  session.detail.playLines,
  session.detail.lineId,
  {session.detail.lineId},
);

/// 换线路按钮的焦点标记：TV 播放页靠它识别「焦点在换线路
/// 按钮上」，确认键放行给按钮而不是呼出播控菜单。
const switchLineFocusLabel = 'switch-line-hint';

class _SwitchLineButton extends StatefulWidget {
  const _SwitchLineButton({required this.session});
  final PlaybackSession session;

  @override
  State<_SwitchLineButton> createState() => _SwitchLineButtonState();
}

class _SwitchLineButtonState extends State<_SwitchLineButton> {
  final _focus = FocusNode(debugLabel: switchLineFocusLabel);
  FocusNode? _previous;

  @override
  void initState() {
    super.initState();
    _previous = FocusManager.instance.primaryFocus;
  }

  @override
  void dispose() {
    final previous = _previous;
    final hadFocus = _focus.hasPrimaryFocus;
    _focus.dispose();
    super.dispose();
    // 浮钮消失后还焦原控件，不掉 scope 吞第一键。
    if (hadFocus && previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final primary = FocusManager.instance.primaryFocus;
        if ((primary == null || primary is FocusScopeNode) &&
            previous.context?.mounted == true &&
            previous.canRequestFocus &&
            !previous.skipTraversal) {
          previous.requestFocus();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final nextId = nextSwitchableLineId(session);
    if (nextId == null) return const SizedBox.shrink();
    final nextName = session.detail.playLines
        .where((line) => line.id == nextId)
        .firstOrNull
        ?.name;
    return FilledButton.tonalIcon(
      key: const ValueKey('switch-line-hint'),
      // 浮现即拿焦点：TV 遥控不用先呼出菜单再找，方向键/
      // 确认键直接可达；手机/PC 拿焦点无副作用。
      autofocus: true,
      focusNode: _focus,
      onPressed: () => session.switchLine(nextId),
      icon: const Icon(Icons.swap_horiz_rounded, size: 18),
      label: Text(
        nextName == null || nextName.isEmpty
            ? tr('换线路')
            : tr('换线路：{0}', [nextName]),
      ),
    );
  }
}

/// 播放中卡住（stalled）覆盖层：先只转圈，超阈浮现换线路。
/// 各播放面共用，按钮可点（不再 IgnorePointer 挡住）。
class PlaybackStalled extends StatefulWidget {
  const PlaybackStalled({super.key, required this.session});
  final PlaybackSession session;

  @override
  State<PlaybackStalled> createState() => _PlaybackStalledState();
}

class _PlaybackStalledState extends State<PlaybackStalled> {
  Timer? _timer;
  bool _showSwitch = false;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(PlaybackStalled oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) _arm();
  }

  void _arm() {
    _timer?.cancel();
    _showSwitch = false;
    _timer = Timer(switchLineHintAfter, () {
      if (mounted) setState(() => _showSwitch = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 16,
    children: [
      const IgnorePointer(child: CircularProgressIndicator()),
      if (_showSwitch) _SwitchLineButton(session: widget.session),
    ],
  );
}

class PlaybackLoading extends StatefulWidget {
  const PlaybackLoading({super.key, required this.session});
  final PlaybackSession session;

  @override
  State<PlaybackLoading> createState() => _PlaybackLoadingState();
}

class _PlaybackLoadingState extends State<PlaybackLoading> {
  Timer? _timer;
  bool _showSwitch = false;
  String _signature = '';

  String get _currentSignature =>
      '${widget.session.detail.lineId}|${widget.session.index}|'
      '${widget.session.loadingMessage}';

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(PlaybackLoading oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换线/换集/进入自动恢复后重新计时：新线路同样给足
    // 阈值时间，不一进来就催用户再换。
    if (_currentSignature != _signature) _arm();
  }

  void _arm() {
    _timer?.cancel();
    _showSwitch = false;
    _signature = _currentSignature;
    _timer = Timer(switchLineHintAfter, () {
      if (mounted) setState(() => _showSwitch = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      // 暗底只做视觉：不吞点击，下层返回/播控与手势层
      // 照常可达，只有换线路按钮自己接点击。
      IgnorePointer(
        child: ColoredBox(color: Colors.black.withValues(alpha: .78)),
      ),
      Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            const IgnorePointer(child: CircularProgressIndicator()),
            IgnorePointer(
              child: Text(
                widget.session.loadingMessage,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
            if (_showSwitch) ...[
              IgnorePointer(
                child: Text(
                  tr('加载较慢，可能是当前线路不稳定'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 13,
                  ),
                ),
              ),
              _SwitchLineButton(session: widget.session),
            ],
          ],
        ),
      ),
    ],
  );
}

class PlaybackFailure extends StatelessWidget {
  const PlaybackFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });
  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Colors.black.withValues(alpha: .9),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.play_disabled_rounded,
                size: 48,
                color: colors.primary,
              ),
              const SizedBox(height: 16),
              Text(
                tr('暂时无法播放'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .78),
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 9,
                alignment: WrapAlignment.center,
                children: [
                  if (session.loginRequired &&
                      sourceAccountAvailable(session.detail.drama.source))
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: () async {
                        if (await showSourceAccountLogin(
                              context,
                              source: session.detail.drama.source,
                            ) !=
                            null) {
                          await session.retry();
                        }
                      },
                      child: Text(tr('去登录')),
                    )
                  else
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: session.retry,
                      child: Text(
                        session.localFailure ? tr('重试本地播放') : tr('重试'),
                      ),
                    ),
                  if (!session.loginRequired && session.currentPosition > 0)
                    TextButton(
                      onPressed: session.retryFromStart,
                      child: Text(tr('从头播放')),
                    ),
                  if (session.localFailure)
                    TextButton(
                      onPressed: session.switchOnline,
                      child: Text(tr('改为在线播放')),
                    ),
                  // 报错浮层盖住全部播控：手动换线/换源入口
                  // 必须在这里给，否则失败模式关闭时文案说
                  // 可手动换、实际无处可点（directPlay 跳过
                  // 详情页后更没有详情页的换源入口）。
                  if (session.canSwitchSourceManually)
                    TextButton(
                      onPressed: () =>
                          unawaited(session.switchSourceManually()),
                      child: Text(tr('换源播放')),
                    ),
                  // 播放失败一键复制脱敏诊断，直接粘贴反馈，
                  // 不用退出去设置里翻诊断页。
                  TextButton.icon(
                    onPressed: () =>
                        copyDiagnosticsReport(context, session.store),
                    icon: const Icon(Icons.content_copy_rounded, size: 16),
                    label: Text(tr('复制诊断')),
                  ),
                ],
              ),
              if (!session.loginRequired &&
                  session.detail.playLines.length > 1) ...[
                const SizedBox(height: 16),
                Text(
                  tr('换线路'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final line in session.detail.playLines)
                        ChoiceChip(
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              Text(line.name),
                              if (lineMark(
                                    id: line.id,
                                    selectedId: session.store.playLineOf(
                                      session.detail.drama.id,
                                    ),
                                    playingId: session.ready
                                        ? session.detail.lineId
                                        : null,
                                  )
                                  case final mark
                                  when mark != PlaybackMark.none)
                                PlaybackMarkBadge(
                                  mark: mark,
                                  onLight: line.id == session.detail.lineId,
                                ),
                            ],
                          ),
                          selected: line.id == session.detail.lineId,
                          onSelected: (_) => session.switchLine(line.id),
                        ),
                    ],
                  ),
                ),
              ],
              if (session.detail.seasons.length > 1) ...[
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: PlayerSeasonStrip(
                    session: session,
                    onFailure: (message) =>
                        ScaffoldMessenger.of(context).showSnackBar(
                          diagnosticsSnackBar(context, session.store, message),
                        ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverScale extends StatefulWidget {
  const _HoverScale({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<_HoverScale> createState() => _HoverScaleState();
}

class _HoverScaleState extends State<_HoverScale> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: AnimatedScale(
      scale: _hovered && widget.enabled ? 1.15 : 1,
      duration: const Duration(milliseconds: 120),
      child: widget.child,
    ),
  );
}

class _PopupEnter extends StatelessWidget {
  const _PopupEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.short);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(
          scale: .9 + .1 * t,
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      ),
      child: child,
    );
  }
}
