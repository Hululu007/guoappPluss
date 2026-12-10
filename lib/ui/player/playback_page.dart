import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../background_playback.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import 'audio_player_page.dart';
import 'landscape_player_page.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'player_page.dart';
import 'player_surface.dart' show PlaybackLoading;
import 'portrait_player_page.dart';
import 'television_player_page.dart';
import 'window_fullscreen.dart';

class PlaybackPage extends StatefulWidget {
  const PlaybackPage({
    super.key,
    required this.store,
    required this.handle,
    this.startFullscreen = false,
    this.returnHandleOnExit = false,
  });
  final LocalStore store;
  final PlaybackHandle handle;

  /// 手机宽视频入页即转横屏全屏，全屏返回直接退页，不落横屏小窗页。
  final bool startFullscreen;

  /// 退页时把句柄交还停靠（供详情悬浮窗取回，含暂停态），
  /// 不受 keepPlayingOnExit 限制。
  final bool returnHandleOnExit;

  @override
  State<PlaybackPage> createState() => _PlaybackPageState();
}

class _PlaybackPageState extends State<PlaybackPage> {
  // 从悬浮窗进全屏时入页即全屏（Pad/桌面/窗口形态同样生效，
  // 此前 startFullscreen 只被手机宽视频分支消费，其余落中间页
  // 还要再点一次全屏）。
  late final _padFullscreen = ValueNotifier(widget.startFullscreen);

  /// 宽高比未测出时的等待上限：超时落竖屏页，避免无尺寸流卡死。
  bool _aspectWaitExpired = false;
  Timer? _aspectTimer;
  bool _fullscreenApplied = false;
  bool _windowFullscreen = false;
  final _pageScope = FocusScopeNode(debugLabel: 'playbackPage');
  final _pip = PictureInPicture.instance;
  late bool _wideVideo = _measure();
  late bool _aspectKnown = _session.aspectKnown;
  late bool _audio = _session.audio;
  MediaQueryData? _media;
  bool _shown = false;
  bool _locked = false;
  bool _forceDispose = false;
  bool _televisionCached = false;
  BackgroundPlaybackController? _backgroundPlayback;
  Player? _bound;
  final _playbackStreams = <StreamSubscription<Object>>[];

  PlaybackSession get _session => widget.handle.session;

  bool _measure() =>
      _session.aspectKnown && _session.aspectRatio >= 1 && !_session.audio;

  bool get _television =>
      AppScope.formFactorOf(context) == FormFactor.television;

  @override
  void initState() {
    super.initState();
    // 进播放页即看画面：清掉听剧模式，否则听剧会话停靠后
    // 被取回永远是音频页、再也看不到画面。
    if (_session.listenOnly) _session.setListenOnly(false);
    _session.setDocked(false);
    _session.setForeground(
      playerVisible(WidgetsBinding.instance.lifecycleState),
    );
    _session.addListener(_changed);
    widget.store.addListener(_sync);
    _padFullscreen.addListener(_padFullscreenChanged);
    _pip.addListener(_pipChanged);
    _pip.onAction = _action;
    _pip.onDiagnostic = _recordPiPDiagnostic;
    if (Platform.isIOS) _pip.onSeek = _seekInPictureInPicture;
    _bind();
    if (!_session.aspectKnown && !_session.audio) {
      _aspectTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _aspectWaitExpired = true);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _backgroundPlayback = AppScope.of(context).backgroundPlayback;
    _televisionCached = _television;
    if (widget.startFullscreen &&
        !_fullscreenApplied &&
        (desktopPlatform ||
            AppScope.formFactorOf(context) != FormFactor.phone)) {
      _fullscreenApplied = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _padFullscreen.value) _applyPadFullscreen(true);
      });
    }
  }

  @override
  void didUpdateWidget(covariant PlaybackPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_sync);
      widget.store.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    widget.store.removeListener(_sync);
    _pip.removeListener(_pipChanged);
    if (_pip.onAction == _action) _pip.onAction = null;
    if (_pip.onDiagnostic == _recordPiPDiagnostic) _pip.onDiagnostic = null;
    if (_pip.onSeek == _seekInPictureInPicture) _pip.onSeek = null;
    _pip.clear();
    if (_pip.window) unawaited(_restore());
    _unbind();
    _aspectTimer?.cancel();
    _pageScope.dispose();
    if (_padFullscreen.value) _applyPadFullscreen(false);
    _padFullscreen.dispose();
    unawaited(AppDevice.resetBrightness());
    // returnHandleOnExit 时无条件交还停靠：不受 keepPlayingOnExit
    // 限制，暂停/报错态也交回；只保留显式关闭、电视、会话失效、
    // 资料锁定与无停靠控制器这几道安全闸。
    final canDock =
        !_forceDispose &&
        !_televisionCached &&
        _session.usable &&
        !widget.store.locked &&
        _backgroundPlayback != null &&
        (widget.returnHandleOnExit ||
            (_session.keepPlayingOnExit &&
                !_session.paused &&
                _session.error == null));
    if (canDock) {
      _backgroundPlayback!.dock(widget.handle, deferNotify: true);
    } else {
      widget.handle.dispose();
    }
    super.dispose();
  }

  void _changed() {
    _bind();
    _sync();
    final wide = _measure();
    final audio = _session.audio;
    final aspectKnown = _session.aspectKnown;
    if (wide != _wideVideo || audio != _audio || aspectKnown != _aspectKnown) {
      setState(() {
        _wideVideo = wide;
        _audio = audio;
        _aspectKnown = aspectKnown;
      });
    }
    if (_session.locked != _locked) {
      _locked = _session.locked;
      _holdOrientation(_locked);
    }
  }

  void _holdOrientation(bool locked) {
    if (desktopPlatform) return;
    if (!locked) {
      unawaited(AppDevice.releaseHeldOrientation());
      return;
    }
    final landscape =
        (_media ?? MediaQuery.of(context)).orientation == Orientation.landscape;
    unawaited(AppDevice.holdOrientation(landscape: landscape));
  }

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) return;
    _unbind();
    _bound = player;
    final stream = player.stream;
    for (final changes in <Stream<Object>>[
      stream.playing,
      if (Platform.isIOS) ...[
        stream.position,
        stream.duration,
        stream.buffering,
        stream.rate,
        stream.completed,
      ],
    ]) {
      _playbackStreams.add(changes.listen((_) => _sync()));
    }
  }

  void _unbind() {
    for (final subscription in _playbackStreams) {
      unawaited(subscription.cancel());
    }
    _playbackStreams.clear();
  }

  void _sync() {
    if (!mounted) return;
    final session = _session;
    final state = session.player.state;
    final playing = !session.paused && session.error == null;
    final autoEnter =
        playing &&
        state.playing &&
        !_television &&
        !session.audio &&
        widget.store.playbackPreferences.autoPictureInPicture;
    if (Platform.isIOS) {
      final opened = session.videoOpened;
      final hasVideo =
          !session.audio && (opened && session.aspectKnown || _pip.active);
      _pip.updateIOS(
        hasVideo
            ? (
                player: session.player,
                generation: session.videoGeneration,
                acceptingFrames: opened || session.openingVideo,
                opened: opened,
                failed: session.error != null,
                playing: playing,
                autoEnter: opened && autoEnter,
                continues:
                    !session.sleepAtEpisodeEnd &&
                    (session.hasNext || session.detail.nextSeason != null),
                position: opened ? state.position : Duration.zero,
                duration: opened ? state.duration : Duration.zero,
                rate:
                    opened &&
                        playing &&
                        state.playing &&
                        !state.buffering &&
                        !state.completed
                    ? state.rate
                    : 0.0,
              )
            : null,
      );
    } else {
      _pip.update(
        aspectRatio: session.aspectRatio,
        playing: state.playing,
        hasPrevious: session.hasPrevious,
        hasNext: session.hasNext,
        autoEnter: autoEnter,
      );
    }
    _pip.resize(session.aspectRatio);
  }

  void _recordPiPDiagnostic(String message) {
    if (_session.incognito) return;
    DiaryService.add('[PiP] $message');
    unawaited(
      _session.repository
          .recordVideoDiagnostic(
            'PiP $message',
            source: _session.detail.drama.source,
          )
          .catchError((Object _) {}),
    );
  }

  Future<Duration?> _seekInPictureInPicture(
    int generation,
    Duration offset,
  ) async {
    final session = _session;
    bool current() =>
        mounted &&
        _pip.systemWindowActive &&
        generation == session.videoGeneration &&
        session.videoOpened;

    if (!current()) return null;
    final player = session.player;
    final state = player.state;
    if (state.duration <= Duration.zero) return null;
    final target = Duration(
      microseconds: (state.position + offset).inMicroseconds.clamp(
        0,
        state.duration.inMicroseconds,
      ),
    );
    const tolerance = Duration(milliseconds: 600);
    bool reached(Duration position) => (position - target).abs() <= tolerance;

    if (target == state.position) return state.position;
    if (!await session.seekTo(target) || !current()) return null;
    if (!reached(player.state.position)) {
      final reachedTarget = Completer<void>();
      final subscription = player.stream.position.listen((position) {
        if (!reachedTarget.isCompleted && (!current() || reached(position))) {
          reachedTarget.complete();
        }
      });
      try {
        await reachedTarget.future.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        return null;
      } finally {
        await subscription.cancel();
      }
    }
    return current() ? player.state.position : null;
  }

  void _pipChanged() {
    if (!mounted) return;
    final shown = _pip.shown;
    if (shown && !_shown) _closeRoutesAbove();
    if (!shown && _shown) _pageScope.requestFocus();
    _shown = shown;
    if (!_television) {
      _session.setForeground(
        playerVisible(WidgetsBinding.instance.lifecycleState),
      );
    }
    _sync();
    setState(() {});
  }

  void _closeRoutesAbove() {
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) return;
    Navigator.of(context).popUntil((other) => other == route);
  }

  void _action(String action) {
    switch (action) {
      case 'play':
        if (_session.paused || !_session.player.state.playing) {
          _session.setPlaying(true);
        }
      case 'pause':
        if (!_session.paused || _session.player.state.playing) {
          _session.setPlaying(false);
        }
      case 'toggle':
        _session.togglePlayback();
      case 'previous':
        unawaited(_session.previous());
      case 'next':
        unawaited(_session.next());
      case 'exitMini':
        unawaited(_restore());
    }
  }

  Future<void> _enterMini() async {
    _closeRoutesAbove();
    _session.setLocked(false);
    await _pip.enter(_session.aspectRatio, frame: widget.store.miniWindow);
  }

  Future<void> _restore() async {
    final frame = await _pip.exit();
    if (frame != null) {
      unawaited(widget.store.setMiniWindow(frame).catchError((Object _) {}));
    }
  }

  Future<void> _close() async {
    _forceDispose = true;
    await _restore();
    if (mounted) Navigator.pop(context);
  }

  void _padFullscreenChanged() {
    _applyPadFullscreen(_padFullscreen.value);
    setState(() {});
  }

  void _applyPadFullscreen(bool full) {
    if (desktopPlatform) {
      unawaited(setWindowFullScreen(full));
      return;
    }
    unawaited(
      AppDevice.setPlayerOrientation(
        full ? PlayerOrientation.lockedLandscape : PlayerOrientation.auto,
      ),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = MediaQuery.of(context);
    final ios = Platform.isIOS;
    final shown = ios
        ? _pip.systemWindowActive
        : _pip.shown || _pip.leaving && live.size != _media?.size;
    if (!shown || _media == null) _media = live;
    return Stack(
      fit: StackFit.expand,
      children: [
        FocusScope(
          node: _pageScope,
          autofocus: true,
          descendantsAreFocusable: !ios || !shown,
          child: Offstage(
            offstage: shown,
            child: MediaQuery(
              data: _media!,
              child: Builder(
                builder: (context) => _page(context, videoVisible: !shown),
              ),
            ),
          ),
        ),
        if (ios && shown)
          Scaffold(
            body: Center(
              child: OutlinedButton(
                onPressed: () => unawaited(_enterMini()),
                child: Text(tr('返回播放器')),
              ),
            ),
          )
        else if (shown)
          _pip.window
              ? MiniWindowView(
                  handle: widget.handle,
                  onRestore: () => unawaited(_restore()),
                  onClose: () => unawaited(_close()),
                )
              : PictureInPictureView(handle: widget.handle),
      ],
    );
  }

  Widget _page(BuildContext context, {required bool videoVisible}) {
    final form = AppScope.formFactorOf(context);
    // 宽高比未明不先落竖屏页再跳横屏页（入页闪中间画面）：
    // 手机形态先黑屏加载，测出尺寸一次落对页；报错/音频/超时放行。
    if (form == FormFactor.phone &&
        !_audio &&
        !_session.aspectKnown &&
        _session.error == null &&
        !_aspectWaitExpired) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            PlaybackLoading(session: _session),
            Positioned(
              left: 8,
              top: MediaQuery.paddingOf(context).top + 8,
              child: IconButton(
                tooltip: tr('返回'),
                color: Colors.white,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => Navigator.maybePop(context),
              ),
            ),
          ],
        ),
      );
    }
    final mini = _pip.available && (!Platform.isIOS || !_audio)
        ? () => unawaited(_enterMini())
        : null;
    if (_audio && form != FormFactor.television) {
      return AudioPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onMiniWindow: mini,
      );
    }
    if (desktopPlatform) {
      final size = MediaQuery.sizeOf(context);
      return switch (form) {
        FormFactor.phone when _padFullscreen.value => _padPage(
          context,
          mini,
          videoVisible: videoVisible,
        ),
        FormFactor.phone
            when _wideVideo &&
                !widget.store.playbackPreferences.portraitStyleForWide =>
          LandscapePlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: () => _padFullscreen.value = true,
            startFullscreen: widget.startFullscreen,
            onMiniWindow: mini,
            videoVisible: videoVisible,
          ),
        FormFactor.phone => PortraitPlayerPage(
          store: widget.store,
          handle: widget.handle,
          onShortcutFullscreen: () => _padFullscreen.value = true,
          onMiniWindow: mini,
          videoVisible: videoVisible,
        ),
        FormFactor.pad => _padPage(context, mini, videoVisible: videoVisible),
        FormFactor.window
            when !_windowFullscreen &&
                (_padFullscreen.value || size.width <= size.height) =>
          _padPage(context, mini, videoVisible: videoVisible),
        FormFactor.window => PlayerPage(
          store: widget.store,
          handle: widget.handle,
          backExitsPage: widget.returnHandleOnExit,
          onWindowFullscreen: (value) => _windowFullscreen = value,
          onMiniWindow: mini,
          videoVisible: videoVisible,
        ),
        FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
      };
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return switch (form) {
      FormFactor.pad ||
      FormFactor.window => _padPage(context, mini, videoVisible: videoVisible),
      FormFactor.phone
          when _wideVideo &&
              (widget.startFullscreen ||
                  !(portraitStyle &&
                      MediaQuery.orientationOf(context) ==
                          Orientation.portrait)) =>
        LandscapePlayerPage(
          store: widget.store,
          handle: widget.handle,
          followSensor: !portraitStyle,
          startFullscreen: widget.startFullscreen,
          onMiniWindow: mini,
          videoVisible: videoVisible,
        ),
      FormFactor.phone => PortraitPlayerPage(
        store: widget.store,
        handle: widget.handle,
        onFullscreen: _wideVideo
            ? () => unawaited(
                AppDevice.setPlayerOrientation(PlayerOrientation.landscape),
              )
            : null,
        onMiniWindow: mini,
        videoVisible: videoVisible,
      ),
      FormFactor.television => TelevisionPlayerPage(handle: widget.handle),
    };
  }

  Widget _padPage(
    BuildContext context,
    VoidCallback? mini, {
    required bool videoVisible,
  }) {
    final size = MediaQuery.sizeOf(context);
    if (_padFullscreen.value || size.width > size.height) {
      return PlayerPage(
        store: widget.store,
        handle: widget.handle,
        backExitsPage: widget.returnHandleOnExit,
        padFullscreen: _padFullscreen,
        onMiniWindow: mini,
        videoVisible: videoVisible,
      );
    }
    final portraitStyle = widget.store.playbackPreferences.portraitStyleForWide;
    return _wideVideo && !portraitStyle
        ? LandscapePlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: () => _padFullscreen.value = true,
            onMiniWindow: mini,
            videoVisible: videoVisible,
          )
        : PortraitPlayerPage(
            store: widget.store,
            handle: widget.handle,
            onFullscreen: _wideVideo ? () => _padFullscreen.value = true : null,
            onShortcutFullscreen: desktopPlatform
                ? () => _padFullscreen.value = true
                : null,
            onMiniWindow: mini,
            videoVisible: videoVisible,
          );
  }
}
