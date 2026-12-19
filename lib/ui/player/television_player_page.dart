import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../drama_skip_range.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'chip_reveal.dart';
import 'danmaku_overlay.dart';
import 'danmaku_settings.dart';
import 'episode_order.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'playback_state_badge.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'skip_settings.dart';

/// 菜单初始焦点：当前值不在档位表（自定义倍速/音量）时
/// 落数值最近的档位下标。
int nearestMenuIndex(List<Object> values, num selected) {
  var best = 0;
  var bestDiff = double.infinity;
  for (final (index, value) in values.indexed) {
    if (value is! num) continue;
    final diff = (value - selected).abs().toDouble();
    if (diff < bestDiff) {
      bestDiff = diff;
      best = index;
    }
  }
  return best;
}

/// TV 播放设置卡的行（顺序同旧底栏次要项：弹幕开关、弹幕
/// 设置、片头尾、倍速、清晰度、比例、音量、定时）。主行只
/// 留上一集/播放暂停/下一集/选集/播放设置，次要项收进卡里。
enum TvPlaybackSetting {
  danmaku,
  danmakuSettings,
  skip,
  speed,
  quality,
  fit,
  volume,
  sleep,
}

class TvPlaybackSettingRow {
  const TvPlaybackSettingRow(this.setting, {required this.enabled});
  final TvPlaybackSetting setting;
  final bool enabled;
}

/// 设置行清单：弹幕设置仅站源支持弹幕时出现，比例仅非音频
/// 出现；倍速未就绪、清晰度未就绪/本地文件时禁用（同旧
/// 底栏口径）。弹幕行无弹幕时仍启用，OK 给提示不装死。
List<TvPlaybackSettingRow> tvPlaybackSettingRows({
  required bool danmakuSupported,
  required bool audio,
  required bool ready,
  required bool local,
}) => [
  const TvPlaybackSettingRow(TvPlaybackSetting.danmaku, enabled: true),
  if (danmakuSupported)
    const TvPlaybackSettingRow(
      TvPlaybackSetting.danmakuSettings,
      enabled: true,
    ),
  const TvPlaybackSettingRow(TvPlaybackSetting.skip, enabled: true),
  TvPlaybackSettingRow(TvPlaybackSetting.speed, enabled: ready),
  TvPlaybackSettingRow(TvPlaybackSetting.quality, enabled: ready && !local),
  if (!audio) const TvPlaybackSettingRow(TvPlaybackSetting.fit, enabled: true),
  const TvPlaybackSettingRow(TvPlaybackSetting.volume, enabled: true),
  const TvPlaybackSettingRow(TvPlaybackSetting.sleep, enabled: true),
];

/// 开卡落焦：记忆行仍可见且启用就落它，否则钳制到首个
/// 启用行（记忆行被条件隐藏/变禁用时不落空）。
int tvPlaybackSettingFocusIndex(
  List<TvPlaybackSettingRow> rows,
  TvPlaybackSetting? remembered,
) {
  final index = rows.indexWhere(
    (row) => row.setting == remembered && row.enabled,
  );
  if (index >= 0) return index;
  final first = rows.indexWhere((row) => row.enabled);
  return first < 0 ? 0 : first;
}

/// 卡内上下移动：钳制在首尾、跳过禁用行；无可达行时原地。
int tvPlaybackSettingMove(
  List<TvPlaybackSettingRow> rows,
  int from,
  int direction,
) {
  for (
    var index = from + direction;
    index >= 0 && index < rows.length;
    index += direction
  ) {
    if (rows[index].enabled) return index;
  }
  return from.clamp(0, rows.length - 1).toInt();
}

/// 聚焦行中途变禁用时移最近启用行（同距优先下方）。
int tvPlaybackSettingNearestEnabled(List<TvPlaybackSettingRow> rows, int from) {
  for (var distance = 1; distance < rows.length; distance++) {
    final down = from + distance;
    if (down < rows.length && rows[down].enabled) return down;
    final up = from - distance;
    if (up >= 0 && rows[up].enabled) return up;
  }
  return tvPlaybackSettingFocusIndex(rows, null);
}

enum _Menu { speed, quality, fit, skip, sleep, volume }

enum _SkipItem { intro, outro, clear }

final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

// TV 遥控只有确认/返回/上下左右：空格按确认键处理（部分
// 盒子 OK 发空格），不再无条件暂停——焦点在选集/设置钮或
// 菜单档位上按空格应激活该项，不是暂停（Jordan 定版）。
final _confirms = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
  LogicalKeyboardKey.space,
};

class TelevisionPlayerPage extends StatefulWidget {
  const TelevisionPlayerPage({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  State<TelevisionPlayerPage> createState() => _TelevisionPlayerPageState();
}

class _TelevisionPlayerPageState extends State<TelevisionPlayerPage>
    with WidgetsBindingObserver {
  final _surface = FocusNode(debugLabel: 'tv-player');
  final _bar = FocusNode(debugLabel: 'tv-player-bar');
  final _previous = FocusNode();
  final _play = FocusNode();
  final _next = FocusNode();
  final _danmaku = FocusNode();
  final _speed = FocusNode();
  final _quality = FocusNode();
  final _fit = FocusNode();
  final _skip = FocusNode();
  final _danmakuSettings = FocusNode();
  final _sleep = FocusNode();
  final _volume = FocusNode();
  final _episodesButton = FocusNode();
  final _settingsButton = FocusNode();
  final _panelFocus = FocusNode(debugLabel: 'tv-player-episodes');
  final _retry = FocusNode();
  final _options = <FocusNode>[];
  final _menuScroll = ScrollController();
  final _settingsScroll = ScrollController();
  StreamSubscription<bool>? _playing;
  Player? _bound;
  Timer? _hideTimer;
  Timer? _seekCommit;
  Timer? _seekDisplay;
  Timer? _noticeTimer;
  String _notice = '';
  bool _visible = true;
  bool _failed = false;
  _Menu? _menu;
  bool _panel = false;
  // 播放设置卡与子菜单两级：_menu 开时卡仍在（子菜单卡内
  // 渲染），关子菜单回卡还焦该行，可连调多项。
  bool _settings = false;
  int _settingsIndex = 0;
  TvPlaybackSetting? _settingsMemory;
  bool _danmakuDialog = false;
  int _panelZone = 0; // 0 选集网格 / 1 片源线路 / 2 正倒序 / 3 选集分组 / 4 其他季（清晰度只在播放设置卡）
  int _groupIndex = 0;
  final _groupKeys = <GlobalKey>[];
  int _groupChipRevealed = -1;
  int _seasonIndex = 0;
  final _seasonKeys = <GlobalKey>[];
  int _seasonChipRevealed = -1;
  bool _switchingSeason = false;
  int _lineIndex = 0;
  int _panelIndex = 0;
  int _panelTop = 0;
  int _panelRows = 5;
  // 拖动/连按只动进度指示：目标走 ValueNotifier 局部刷新，
  // _seekShown 显隐翻转才 setState，不再每帧整页重建。
  final _seekTarget = ValueNotifier<Duration?>(null);
  Duration _seekFrom = Duration.zero;
  int _seekOffset = 0;
  bool _seekShown = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _session.skipNotice.addListener(_onSkipNotice);
    EpisodeOrder.reversed.addListener(_orderChanged);
    FocusManager.instance.addListener(_onFocusLost);
    _changed();
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _play.requestFocus();
      _onSkipNotice();
    });
  }

  @override
  void didUpdateWidget(TelevisionPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle.session, _session)) {
      oldWidget.handle.session.removeListener(_changed);
      oldWidget.handle.session.skipNotice.removeListener(_onSkipNotice);
      _session.addListener(_changed);
      _session.skipNotice.addListener(_onSkipNotice);
      _changed();
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
    }
  }

  /// 焦点掉回 scope 时收回：菜单显着落播放钮，藏着落画面
  /// 主体——否则 _key 根本收不到菜单键/方向键，遥控失联。
  /// 弹窗/换线路钮等真实焦点变化不触发（primary 非 scope）。
  void _onFocusLost() {
    final node = FocusManager.instance.primaryFocus;
    if (node != null && node is! FocusScopeNode) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary is! FocusScopeNode) return;
      if (_menu != null) {
        _repairMenuFocus();
      } else if (_panel) {
        _panelFocus.requestFocus();
      } else if (_settings) {
        _repairSettingsFocus();
      } else if (_visible) {
        _repairRowFocus();
      } else if (!_visible && _session.error == null) {
        _surface.requestFocus();
      }
    });
  }

  void _onSkipNotice() {
    if (!mounted) return;
    final message = _session.takePendingSkipNotice();
    if (message != null) _sayNotice(message);
  }

  void _sayNotice(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = '');
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    _session.skipNotice.removeListener(_onSkipNotice);
    EpisodeOrder.reversed.removeListener(_orderChanged);
    FocusManager.instance.removeListener(_onFocusLost);
    unawaited(_playing?.cancel());
    _hideTimer?.cancel();
    _seekCommit?.cancel();
    _seekDisplay?.cancel();
    _seekTarget.dispose();
    _menuScroll.dispose();
    _settingsScroll.dispose();
    _noticeTimer?.cancel();
    for (final node in [
      _surface,
      _bar,
      _previous,
      _play,
      _next,
      _danmaku,
      _speed,
      _quality,
      _fit,
      _skip,
      _danmakuSettings,
      _sleep,
      _volume,
      _episodesButton,
      _settingsButton,
      _panelFocus,
      _retry,
      ..._options,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    final player = _session.player;
    if (!identical(player, _bound)) {
      _bound = player;
      unawaited(_playing?.cancel());
      _playing = player.stream.playing.listen((playing) {
        if (!mounted) return;
        if (playing) {
          _scheduleHide();
        } else if (_session.paused || !_session.hasNextOrSeason) {
          _reveal();
        }
        setState(() {});
      });
    }
    final failed = _session.error != null;
    if (failed == _failed) return;
    _failed = failed;
    // 报错清全部浮层状态（选集/设置卡/子菜单），焦点交重试钮。
    if (failed && (_panel || _settings || _menu != null)) {
      setState(() {
        _panel = false;
        _settings = false;
        _menu = null;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (failed) {
        _retry.requestFocus();
      } else {
        _reveal(force: true);
      }
    });
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted ||
          !_visible ||
          _menu != null ||
          _settings ||
          _panel ||
          !_session.player.state.playing ||
          _session.error != null) {
        return;
      }
      _hide();
    });
  }

  void _hide() {
    _hideTimer?.cancel();
    _surface.requestFocus();
    setState(() {
      _visible = false;
      _panel = false;
      _settings = false;
      _menu = null;
    });
  }

  void _reveal({bool force = false}) {
    if (_visible && !force) {
      // 菜单已显但焦点丢失（掉 scope/停画面）时菜单键/下键
      // 必须补落点：旧口径只续计时，方向键无处落、焦点
      // 不能动（Jordan 播放菜单键反馈）。
      _repairRowFocus();
      return _scheduleHide();
    }
    setState(() => _visible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible && _menu == null && !_settings && !_panel) {
        _play.requestFocus();
      }
    });
    _scheduleHide();
  }

  /// 主行焦点修复：菜单显着但焦点掉回 scope/画面时落播放
  /// 钮。换线路钮、弹窗等真实焦点不抢；设置卡/子菜单/
  /// 选集面板开着时各有自己的落点修复，不介入。
  void _repairRowFocus() {
    if (!mounted ||
        !_visible ||
        _menu != null ||
        _settings ||
        _panel ||
        _danmakuDialog ||
        _session.error != null) {
      return;
    }
    final node = FocusManager.instance.primaryFocus;
    if (node == null || node is FocusScopeNode || node == _surface) {
      _play.requestFocus();
    }
  }

  /// TV 暂停/继续统一入口（OK/媒体键/播放钮/双击）：暂停时
  /// 呼出菜单且不自动藏（缓冲中 playing 流不发事件，不能只靠
  /// 监听呼出）；继续时菜单已显则按计时自动藏，菜单藏着则
  /// 保持藏着不打扰画面。
  void _togglePause() {
    _session.togglePlayback();
    if (_session.paused) {
      _reveal();
    } else if (_visible) {
      _scheduleHide();
    }
  }

  /// 返回逐层：子菜单→设置卡（还焦该行）→底栏（还焦播放
  /// 设置钮）→隐藏菜单；选集面板同级先关面板。
  void _back() {
    if (_menu != null) {
      _closeMenu();
    } else if (_panel) {
      _closePanel();
    } else if (_settings) {
      _closeSettings();
    } else if (_visible) {
      _hide();
    }
  }

  /// TV 点按画面与各播放面同口径：只显/隐菜单不暂停；
  /// 暂停/报错/未就绪/卡住时菜单常显，点按不藏（与横屏/
  /// 竖屏/PC 一致，恢复播放入口不能消失）。
  void _tapSurface() {
    if (_menu != null) {
      _closeMenu();
    } else if (_panel) {
      _closePanel();
    } else if (_settings) {
      _closeSettings();
    } else if (_visible &&
        !_session.paused &&
        !_session.stalled &&
        _session.ready) {
      _hide();
    } else {
      _reveal();
    }
  }

  void _doubleTapSurface() {
    // 菜单/选集面板开着时点面板外只关面板，不暂停、不翻转显隐；
    // 无面板时双击暂停/继续（TV 面单击只显隐菜单，遥控 OK 暂停不走这里）。
    if (_menu != null) return _closeMenu();
    if (_panel) return _closePanel();
    if (_settings) return _closeSettings();
    _togglePause();
  }

  Duration? _seekFraction(double dx, double width) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero || width <= 0) return null;
    final fraction = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (duration.inMilliseconds * fraction).round());
  }

  void _previewSeekAt(double dx, double width) {
    final target = _seekFraction(dx, width);
    if (target == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    _seekTarget.value = target;
    if (!_seekShown) setState(() => _seekShown = true);
  }

  void _commitPointerSeek([Duration? target]) {
    final resolved = target ?? _seekTarget.value;
    if (resolved == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    _seekTarget.value = resolved;
    if (_seekShown) setState(() => _seekShown = false);
    unawaited(_session.seekTo(resolved));
    _seekDisplay = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _seekTarget.value = null;
    });
  }

  void _step(int seconds) {
    final state = _session.player.state;
    final duration = state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    if (!(_seekCommit?.isActive ?? false)) {
      _seekFrom = _seekTarget.value ?? state.position;
      _seekOffset = 0;
    }
    _seekOffset += seconds;
    final target = _seekFrom.inMilliseconds + _seekOffset * 1000;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _seekCommit = Timer(const Duration(milliseconds: 500), _commitSeek);
    _seekTarget.value = Duration(
      milliseconds: target.clamp(0, duration.inMilliseconds),
    );
    if (!_seekShown) setState(() => _seekShown = true);
    if (_visible) _scheduleHide();
  }

  void _commitSeek() {
    final target = _seekTarget.value;
    if (target == null) return;
    unawaited(_session.seekTo(target));
    _seekDisplay = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      _seekTarget.value = null;
      if (_seekShown) setState(() => _seekShown = false);
    });
  }

  void _episode(int direction) {
    if (direction < 0) {
      unawaited(_session.previous());
    } else {
      unawaited(_session.next());
    }
    _reveal();
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
    }
  }

  /// 主行 5 项：上一集/播放暂停/下一集/选集/播放设置。
  /// 次要项节点保留改作设置卡行节点（_enabled 口径不变）。
  List<FocusNode> get _row => [
    _previous,
    _play,
    _next,
    _episodesButton,
    _settingsButton,
  ];

  bool _enabled(FocusNode node) =>
      node == _previous && _session.hasPrevious ||
      node == _next && _session.hasNextOrSeason ||
      node == _speed && _session.ready ||
      node == _quality && _session.ready && !_session.local ||
      node == _play ||
      node == _fit ||
      node == _skip ||
      node == _danmaku ||
      node == _danmakuSettings ||
      node == _sleep ||
      node == _volume ||
      node == _settingsButton ||
      node == _episodesButton && _session.detail.episodes.isNotEmpty;

  void _moveInRow(FocusNode from, int direction) {
    final row = _row;
    for (
      var index = row.indexOf(from) + direction;
      index >= 0 && index < row.length;
      index += direction
    ) {
      if (_enabled(row[index])) {
        row[index].requestFocus();
        return;
      }
    }
  }

  List<Object> _values(_Menu menu) => switch (menu) {
    _Menu.speed => playbackSpeeds.reversed.toList(),
    _Menu.quality => [..._session.qualities, 0],
    _Menu.fit => VideoFit.values,
    _Menu.skip => [
      _SkipItem.intro,
      _SkipItem.outro,
      if (_session.skipRange.enabled) _SkipItem.clear,
    ],
    _Menu.sleep => const [0, -1, 15, 30, 60, 90],
    // 未开音量增强时不摆 150/200 假档（选了会被钳回 100）。
    _Menu.volume => [
      for (final value in const [0, 30, 50, 80, 100, 150, 200])
        if (value <= _session.volumeMax) value,
    ],
  };

  Object? _selected(_Menu menu) => switch (menu) {
    _Menu.speed => _session.speed,
    _Menu.quality => _session.quality,
    _Menu.fit => _session.videoFit,
    _Menu.skip => null,
    _Menu.sleep => _session.sleepAtEpisodeEnd ? -1 : _session.sleepMinutes,
    _Menu.volume => _session.player.state.volume.round(),
  };

  FocusNode _button(_Menu menu) => switch (menu) {
    _Menu.speed => _speed,
    _Menu.quality => _quality,
    _Menu.fit => _fit,
    _Menu.skip => _skip,
    _Menu.sleep => _sleep,
    _Menu.volume => _volume,
  };

  List<TvPlaybackSettingRow> get _settingRows => tvPlaybackSettingRows(
    danmakuSupported: _session.danmakuSupported,
    audio: _session.audio,
    ready: _session.ready,
    local: _session.local,
  );

  FocusNode _settingNode(TvPlaybackSetting setting) => switch (setting) {
    TvPlaybackSetting.danmaku => _danmaku,
    TvPlaybackSetting.danmakuSettings => _danmakuSettings,
    TvPlaybackSetting.skip => _skip,
    TvPlaybackSetting.speed => _speed,
    TvPlaybackSetting.quality => _quality,
    TvPlaybackSetting.fit => _fit,
    TvPlaybackSetting.volume => _volume,
    TvPlaybackSetting.sleep => _sleep,
  };

  void _focusSettingRow(int index) {
    final rows = _settingRows;
    if (rows.isEmpty) return;
    final target = index.clamp(0, rows.length - 1).toInt();
    _settingsIndex = target;
    _settingsMemory = rows[target].setting;
    final node = _settingNode(rows[target].setting);
    if (focusNodeAttached(node)) node.requestFocus();
  }

  /// 打开播放设置卡：落记忆行，记忆行不可见/禁用钳制首个
  /// 启用行（见 tvPlaybackSettingFocusIndex）。
  void _openSettings() {
    _hideTimer?.cancel();
    setState(() {
      _settings = true;
      _visible = true;
      _menu = null;
      _panel = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_settings || _menu != null) return;
      _focusSettingRow(
        tvPlaybackSettingFocusIndex(_settingRows, _settingsMemory),
      );
    });
  }

  /// 关设置卡回底栏：还焦播放设置钮并恢复自动藏计时。
  void _closeSettings() {
    if (!_settings && _menu == null) return;
    setState(() {
      _settings = false;
      _menu = null;
    });
    if (_visible && focusNodeAttached(_settingsButton)) {
      _settingsButton.requestFocus();
    }
    _scheduleHide();
  }

  /// 设置行激活（搬旧底栏 pill onPressed）：弹幕原地切换不
  /// 关卡，弹幕设置开现有 Dialog 还焦回行，其余开子菜单。
  void _pressSetting(TvPlaybackSetting setting) {
    final rows = _settingRows;
    final index = rows.indexWhere((row) => row.setting == setting);
    if (index >= 0) {
      _settingsIndex = index;
      _settingsMemory = setting;
    }
    switch (setting) {
      case TvPlaybackSetting.danmaku:
        if (_session.danmakuSupported) {
          unawaited(_change(_session.toggleDanmaku));
        } else {
          _sayNotice(tr('当前站源没有弹幕'));
        }
      case TvPlaybackSetting.danmakuSettings:
        _openDanmakuSettings();
      case TvPlaybackSetting.skip:
        _openMenu(_Menu.skip);
      case TvPlaybackSetting.speed:
        _openMenu(_Menu.speed);
      case TvPlaybackSetting.quality:
        _openMenu(_Menu.quality);
      case TvPlaybackSetting.fit:
        _openMenu(_Menu.fit);
      case TvPlaybackSetting.volume:
        _openMenu(_Menu.volume);
      case TvPlaybackSetting.sleep:
        _openMenu(_Menu.sleep);
    }
  }

  /// 设置卡开时焦点修复：聚焦行变禁用移最近启用行，焦点
  /// 掉到 scope/画面/主行时落回记忆行。Dialog 与换线路钮
  /// 的焦点不抢。
  void _repairSettingsFocus() {
    if (!mounted ||
        !_settings ||
        _menu != null ||
        _danmakuDialog ||
        !_visible ||
        _session.error != null) {
      return;
    }
    final rows = _settingRows;
    if (rows.isEmpty) return;
    final node = FocusManager.instance.primaryFocus;
    final focused = rows.indexWhere((row) => _settingNode(row.setting) == node);
    if (focused >= 0) {
      if (rows[focused].enabled) {
        _settingsIndex = focused;
      } else {
        _focusSettingRow(tvPlaybackSettingNearestEnabled(rows, focused));
      }
      return;
    }
    if (node != null &&
        node is! FocusScopeNode &&
        node != _surface &&
        node != _bar &&
        !_row.contains(node)) {
      return;
    }
    final last = _settingsIndex.clamp(0, rows.length - 1).toInt();
    final memory = rows.indexWhere((row) => row.setting == _settingsMemory);
    // 记忆行还在且启用落它；变禁用落其最近启用行；已消失
    // 落原位置行（启用时）或其最近启用行，不跳回首行。
    _focusSettingRow(
      memory >= 0 && rows[memory].enabled
          ? memory
          : memory >= 0
          ? tvPlaybackSettingNearestEnabled(rows, memory)
          : rows[last].enabled
          ? last
          : tvPlaybackSettingNearestEnabled(rows, last),
    );
  }

  void _openDanmakuSettings() {
    _hideTimer?.cancel();
    _danmakuDialog = true;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('弹幕设置')),
        content: SizedBox(
          width: 520,
          height: 420,
          child: DanmakuSettingsList(
            session: _session,
            onFailure: () => _sayNotice(tr('播放偏好未能保存，请重试')),
          ),
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(tr('关闭')),
            ),
          ),
        ],
      ),
    ).whenComplete(() {
      _danmakuDialog = false;
      if (mounted && _session.error == null) {
        // 还焦回设置卡的弹幕设置行（验 attached，卡已关不抢）。
        if (_settings && focusNodeAttached(_danmakuSettings)) {
          _danmakuSettings.requestFocus();
        }
        _scheduleHide();
      }
    });
  }

  /// 子菜单焦点修复：聚焦档位卸载/列表缩短掉 scope 时落回
  /// 当前档（与 _openMenu 落点同口径），方向键不失联。
  void _repairMenuFocus() {
    final menu = _menu;
    if (!mounted || menu == null || _danmakuDialog) return;
    final node = FocusManager.instance.primaryFocus;
    if (node != null && node is! FocusScopeNode && node != _surface) return;
    final values = _values(menu);
    if (values.isEmpty || _options.isEmpty) return;
    final selected = _selected(menu);
    var index = selected == null ? 0 : values.indexOf(selected);
    if (index < 0 && selected is num) {
      index = nearestMenuIndex(values, selected);
    }
    _options[(index < 0 ? 0 : index).clamp(0, _options.length - 1)]
        .requestFocus();
  }

  void _openMenu(_Menu menu) {
    final values = _values(menu);
    final needed = menu == _Menu.skip ? _SkipItem.values.length : values.length;
    while (_options.length < needed) {
      _options.add(FocusNode());
    }
    _hideTimer?.cancel();
    // 子菜单卡内渲染：不清 _settings，只清选集面板。
    setState(() {
      _menu = menu;
      _panel = false;
    });
    final selected = _selected(menu);
    var index = selected == null ? 0 : values.indexOf(selected);
    if (index < 0 && selected is num) {
      // 自定义倍速 1.03 / 音量 65 不在档位表：焦点落最近档，
      // 不能落第一档（倍速第一档 3×，误按确认直接跳 3 倍）。
      index = nearestMenuIndex(values, selected);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menu == menu) {
        // 上个菜单的滚动位置不带过来；落焦后 onFocusChange
        // 会把选中档滚入可见区。
        if (_menuScroll.hasClients) _menuScroll.jumpTo(0);
        _options[index < 0 ? 0 : index].requestFocus();
      }
    });
  }

  /// 只关子菜单回设置卡：行在子菜单期间未挂载，还焦须等
  /// 下一帧行重挂载后验 attached 再落（值已刷新，可连调）。
  void _closeMenu({bool refocus = true}) {
    final menu = _menu;
    if (menu == null) return;
    setState(() => _menu = null);
    if (refocus) {
      final node = _button(menu);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _settings && _menu == null && focusNodeAttached(node)) {
          node.requestFocus();
        }
      });
    }
    _scheduleHide();
  }

  void _pick(_Menu menu, Object value) {
    if (menu == _Menu.skip) {
      unawaited(_applySkipItem(value as _SkipItem));
      return;
    }
    _closeMenu();
    unawaited(
      _change(
        () => switch (menu) {
          _Menu.speed => _session.setSpeed(value as double),
          _Menu.quality => _session.setQuality(value as int),
          _Menu.fit => _session.setVideoFit(value as VideoFit),
          _Menu.skip => Future<void>.value(),
          _Menu.sleep => Future<void>.sync(
            () => _session.setSleepTimer(
              minutes: (value as int) > 0 ? value : 0,
              episodeEnd: value == -1,
            ),
          ),
          _Menu.volume => Future<void>.sync(
            () => _session.setVolume((value as int).toDouble()),
          ),
        },
      ),
    );
  }

  // 选集面板底部只放片源：多线路时接真实片源切换（detail.playLines +
  // session.switchLine），单线路只展示片源名。清晰度已在播放设置卡有带
  // 当前值的入口，面板内不重复。

  bool get _hasSeasons => _session.detail.seasons.length > 1;
  int get _currentSeasonIndex => math.max(
    0,
    _session.detail.seasons.indexWhere(
      (season) => season.drama.id == _session.detail.drama.id,
    ),
  );

  bool get _grouped => _session.detail.episodes.length > episodeGroupSize;
  int get _groupCount => episodeGroupCount(_session.detail.episodes.length);
  int get _groupStart => _grouped ? _groupIndex * episodeGroupSize : 0;
  int get _groupEnd =>
      math.min(_groupStart + episodeGroupSize, _session.detail.episodes.length);

  bool get _reversed => EpisodeOrder.reversed.value;

  int _offsetOf(int index) =>
      episodeOffsetOfIndex(_session.detail.episodes.length, index, _reversed);

  int _indexAt(int offset) => episodeIndexAtOffset(
    _session.detail.episodes.length,
    _groupIndex,
    offset,
    _reversed,
  );

  void _orderChanged() {
    if (!mounted || _session.detail.episodes.isEmpty) return;
    setState(() {
      _groupChipRevealed = -1;
      _panelIndex = _panelIndex.clamp(0, _session.detail.episodes.length - 1);
      // 焦点集展示行变了，把它滚回面板可见行内。
      final row = _offsetOf(_panelIndex) ~/ 2;
      _panelTop = (row - _panelRows ~/ 2)
          .clamp(
            0,
            math.max(0, ((_groupEnd - _groupStart) + 1) ~/ 2 - _panelRows),
          )
          .toInt();
    });
  }

  void _openPanel() {
    final episodes = _session.detail.episodes;
    if (episodes.isEmpty) return;
    _hideTimer?.cancel();
    _groupIndex = (_session.index ~/ episodeGroupSize).clamp(
      0,
      math.max(0, _groupCount - 1),
    );
    // 面板重开胶囊行滚动位置已重置，当前组重新滚入可见。
    _groupChipRevealed = -1;
    _seasonChipRevealed = -1;
    _seasonIndex = _currentSeasonIndex;
    final row = _offsetOf(_session.index) ~/ 2;
    final maxTop = math.max(
      0,
      ((_groupEnd - _groupStart) + 1) ~/ 2 - _panelRows,
    );
    setState(() {
      _panel = true;
      _visible = true;
      _menu = null;
      _settings = false;
      _panelZone = 0;
      _lineIndex = math.max(
        0,
        _session.detail.playLines.indexWhere(
          (line) => line.id == _session.detail.lineId,
        ),
      );
      _panelIndex = _session.index;
      _panelTop = (row - _panelRows ~/ 2).clamp(0, maxTop).toInt();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _panel) _panelFocus.requestFocus();
    });
  }

  /// 关闭面板并还焦：默认回「选集」按钮，选集播放后回播放键。
  void _closePanel({FocusNode? target}) {
    if (!_panel) return;
    setState(() => _panel = false);
    (target ?? _episodesButton).requestFocus();
    _scheduleHide();
  }

  void _pickEpisode(int index) {
    if (index != _session.index) unawaited(_session.play(index));
    _closePanel(target: _play);
  }

  bool get _hasLines => _session.detail.playLines.length > 1;

  void _pickLine(int index) {
    final lines = _session.detail.playLines;
    if (index < 0 || index >= lines.length) return;
    _session.switchLine(lines[index].id);
    setState(() {
      _lineIndex = index;
      _panelIndex = _session.index
          .clamp(0, _session.detail.episodes.length - 1)
          .toInt();
      _groupIndex = (_panelIndex ~/ episodeGroupSize).clamp(
        0,
        math.max(0, _groupCount - 1),
      );
      _panelTop = 0;
    });
  }

  /// 选集面板里切其他季：与手机/平板播放页同口径走
  /// session.playSeason（续播该季进度）。当前季确认回网格，
  /// 待上线季只提示不切；切换成功关面板回播放键直接播，
  /// 失败留面板提示，不把人扔回底栏。
  void _pickSeason(int index) {
    final seasons = _session.detail.seasons;
    if (index < 0 || index >= seasons.length || _switchingSeason) return;
    final season = seasons[index];
    if (season.drama.id == _session.detail.drama.id) {
      setState(() => _panelZone = 0);
      return;
    }
    if (season.upcoming) {
      _sayNotice(tr('{0} · 待上线', [season.label]));
      return;
    }
    _switchingSeason = true;
    unawaited(
      _session.playSeason(season).then((ok) {
        _switchingSeason = false;
        if (!mounted) return;
        if (ok) {
          _seasonIndex = _currentSeasonIndex;
          _closePanel(target: _play);
        } else if (_panel) {
          _sayNotice(tr('{0}切换失败，请稍后重试', [season.label]));
          _panelFocus.requestFocus();
        }
      }),
    );
  }

  void _selectGroup(int group) {
    final next = group.clamp(0, math.max(0, _groupCount - 1)).toInt();
    if (next == _groupIndex) return;
    _groupIndex = next;
    _panelTop = 0;
    // 落点：当前播放集在本组则停它，否则停本组第一集。
    _panelIndex = _session.index >= _groupStart && _session.index < _groupEnd
        ? _session.index
        : _indexAt(0);
  }

  KeyEventResult _panelKey(LogicalKeyboardKey key, bool down) {
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (down) _closePanel();
      return KeyEventResult.handled;
    }
    if (_confirms.contains(key)) {
      if (down) {
        switch (_panelZone) {
          case 2:
            // 单集没有正倒序切换钮（不渲染）：绝不能盲切顺序，
            // 焦点回选集网格。
            if (_session.detail.episodes.length > 1) {
              EpisodeOrder.toggle();
            } else {
              setState(() => _panelZone = 0);
            }
          case 3:
            setState(() => _panelZone = 0);
          case 4:
            _pickSeason(_seasonIndex);
          case 1:
            _pickLine(_lineIndex);
          default:
            _pickEpisode(_panelIndex);
        }
      }
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    final count = _session.detail.episodes.length;
    setState(() {
      // 不存在的区（单集的正倒序、未分组的分组行）不许停留：
      // 焦点会落在没渲染的控件上看不见。先归位到选集网格，
      // 再按本次方向键正常移动。
      if ((_panelZone == 2 && count <= 1) ||
          (_panelZone == 3 && !_grouped) ||
          (_panelZone == 4 && !_hasSeasons)) {
        _panelZone = 0;
      }
      if (_panelZone == 2) {
        if (key == LogicalKeyboardKey.arrowDown) {
          _panelZone = _hasSeasons ? 4 : (_grouped ? 3 : 0);
        }
        return;
      }
      if (_panelZone == 4) {
        switch (key) {
          case LogicalKeyboardKey.arrowLeft:
            _seasonIndex = math.max(0, _seasonIndex - 1);
          case LogicalKeyboardKey.arrowRight:
            _seasonIndex = math.min(
              _session.detail.seasons.length - 1,
              _seasonIndex + 1,
            );
          case LogicalKeyboardKey.arrowUp:
            if (count > 1) _panelZone = 2;
          case LogicalKeyboardKey.arrowDown:
            _panelZone = _grouped ? 3 : 0;
          default:
            break;
        }
        return;
      }
      if (_panelZone == 3) {
        switch (key) {
          case LogicalKeyboardKey.arrowLeft:
            _selectGroup(_groupIndex + (_reversed ? 1 : -1));
          case LogicalKeyboardKey.arrowRight:
            _selectGroup(_groupIndex + (_reversed ? -1 : 1));
          case LogicalKeyboardKey.arrowUp:
            _panelZone = _hasSeasons ? 4 : 2;
          case LogicalKeyboardKey.arrowDown:
            _panelZone = 0;
          default:
            break;
        }
        return;
      }
      if (_panelZone == 1) {
        switch (key) {
          case LogicalKeyboardKey.arrowLeft:
            _lineIndex = math.max(0, _lineIndex - 1);
          case LogicalKeyboardKey.arrowRight:
            _lineIndex = math.min(
              _session.detail.playLines.length - 1,
              _lineIndex + 1,
            );
          case LogicalKeyboardKey.arrowUp:
            _panelZone = 0;
          default:
            break;
        }
        return;
      }
      final offset = _offsetOf(_panelIndex);
      final size = _groupEnd - _groupStart;
      switch (key) {
        case LogicalKeyboardKey.arrowLeft:
          _panelIndex = (_panelIndex + (_reversed ? 1 : -1)).clamp(
            0,
            count - 1,
          );
        case LogicalKeyboardKey.arrowRight:
          _panelIndex = (_panelIndex + (_reversed ? -1 : 1)).clamp(
            0,
            count - 1,
          );
        case LogicalKeyboardKey.arrowUp:
          if (offset >= 2) {
            _panelIndex = _indexAt(offset - 2);
          } else if (_grouped) {
            _panelZone = 3;
          } else if (_hasSeasons) {
            _panelZone = 4;
          } else if (count > 1) {
            _panelZone = 2;
          }
        // 单集：上方没有正倒序区，焦点原地留在这一集上可见。
        case LogicalKeyboardKey.arrowDown:
          if (offset + 2 < size) {
            _panelIndex = _indexAt(offset + 2);
          } else if (offset ~/ 2 < (size - 1) ~/ 2) {
            _panelIndex = _indexAt(size - 1);
          } else if (_hasLines) {
            _panelZone = 1;
            _lineIndex = math.max(
              0,
              _session.detail.playLines.indexWhere(
                (line) => line.id == _session.detail.lineId,
              ),
            );
          }
        default:
          break;
      }
      _groupIndex = (_panelIndex ~/ episodeGroupSize).clamp(
        0,
        math.max(0, _groupCount - 1),
      );
      final row = _offsetOf(_panelIndex) ~/ 2;
      if (row < _panelTop) _panelTop = row;
      if (row >= _panelTop + _panelRows) {
        _panelTop = row - _panelRows + 1;
      }
    });
    return KeyEventResult.handled;
  }

  Future<void> _stepSkip({required bool intro, required int delta}) async {
    final range = _session.skipRange;
    final current = intro ? range.introSeconds : range.outroSeconds;
    final next = (current + delta).clamp(0, dramaSkipMaxSeconds);
    if (next == current) return;
    await _change(() async {
      if (intro) {
        await _session.setIntroSeconds(next);
        _sayNotice(
          next > 0 ? tr('已设片头 {0}', [formatSkipClock(next)]) : tr('已关闭跳过片头'),
        );
      } else {
        await _session.setOutroSeconds(next);
        _sayNotice(
          next > 0 ? tr('已设片尾 {0}', [formatSkipClock(next)]) : tr('已关闭跳过片尾'),
        );
      }
    });
  }

  Future<void> _applySkipItem(_SkipItem item) async {
    switch (item) {
      case _SkipItem.intro:
        final seconds = _session.captureIntroSeconds();
        await _change(() async {
          await _session.setIntroSeconds(seconds);
          _sayNotice(
            seconds > 0
                ? tr('已设片头 {0}', [formatSkipClock(seconds)])
                : tr('已关闭跳过片头'),
          );
        });
      case _SkipItem.outro:
        final seconds = _session.captureOutroSeconds();
        if (seconds == null) {
          _sayNotice(tr('暂未获取到视频时长'));
          return;
        }
        await _change(() async {
          await _session.setOutroSeconds(seconds);
          _sayNotice(
            seconds > 0
                ? tr('已设片尾 {0}', [formatSkipClock(seconds)])
                : tr('已关闭跳过片尾'),
          );
        });
      case _SkipItem.clear:
        _closeMenu();
        await _change(() async {
          await _session.clearSkipRange();
          _sayNotice(tr('已关闭跳过片头片尾'));
        });
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || _session.error != null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    // 焦点在浮现的「换线路」按钮上：确认键/空格放行给按钮
    // 本身激活，不呼出菜单/不暂停；方向键先呼出播控（焦点
    // 留在按钮），再按方向键才进播控行。
    if (_menu == null &&
        !_panel &&
        !_settings &&
        FocusManager.instance.primaryFocus?.debugLabel ==
            switchLineFocusLabel) {
      if (_confirms.contains(key)) {
        return KeyEventResult.ignored;
      }
      if (_arrows.contains(key)) {
        if (down) {
          if (!_visible) {
            setState(() => _visible = true);
            _scheduleHide();
          } else {
            _play.requestFocus();
          }
        }
        return KeyEventResult.handled;
      }
    }
    switch (key) {
      case LogicalKeyboardKey.mediaPlayPause:
        if (down) _togglePause();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaPlay || LogicalKeyboardKey.mediaPause:
        if (down && !_session.paused != (key == LogicalKeyboardKey.mediaPlay)) {
          _togglePause();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackNext:
        if (down) _episode(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (down) _episode(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaFastForward:
        _step(10);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaRewind:
        _step(-10);
        return KeyEventResult.handled;
    }
    // 菜单键呼出播控菜单（Jordan 2026-12-17 定版），不暂停；
    // 选集走底栏「选集」钮。子菜单/设置卡/选集面板开着时
    // 菜单键逐层先关它。
    if (key == LogicalKeyboardKey.contextMenu) {
      if (down) {
        if (_menu != null) {
          _closeMenu();
        } else if (_panel) {
          _closePanel();
        } else if (_settings) {
          _closeSettings();
        } else {
          _reveal();
        }
      }
      return KeyEventResult.handled;
    }
    if (_menu case final menu?) return _menuKey(menu, key, down);
    if (_panel) return _panelKey(key, down);
    if (_settings) return _settingsKey(key, down);
    final horizontal = key == LogicalKeyboardKey.arrowLeft
        ? -1
        : key == LogicalKeyboardKey.arrowRight
        ? 1
        : 0;
    if (!_visible) {
      if (horizontal != 0) {
        _step(horizontal * 10);
        return KeyEventResult.handled;
      }
      // 菜单藏着时 OK 暂停/继续（暂停同时呼出菜单）；
      // 下键/上键/菜单键只呼出菜单，画面不暂停。
      if (_confirms.contains(key)) {
        if (down) _togglePause();
        return KeyEventResult.handled;
      }
      if (_arrows.contains(key)) {
        if (down) _reveal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    _scheduleHide();
    final node = FocusManager.instance.primaryFocus;
    if (node == _bar) {
      if (horizontal != 0) {
        _step(horizontal * 10);
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _play.requestFocus();
      } else if (_confirms.contains(key)) {
        if (down) _togglePause();
      } else if (key != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (_confirms.contains(key)) {
      // 焦点在播控行上 OK 激活聚焦项（放行给按钮）；焦点丢在
      // 画面上时 OK 暂停/继续，不能是死键。
      if (node == null || !_row.contains(node)) {
        if (down) _togglePause();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    if (node != null && _row.contains(node)) {
      if (horizontal != 0) {
        _moveInRow(node, horizontal);
      } else if (key == LogicalKeyboardKey.arrowUp) {
        _bar.requestFocus();
      }
    } else {
      _play.requestFocus();
    }
    return KeyEventResult.handled;
  }

  /// 设置卡开时方向键全拦截：上下在可见启用行间钳制移动
  /// （跳禁用），左右吞键防 seek；OK 在行上放行激活，焦点
  /// 丢失时吞掉不落暂停分支。Esc/返回关卡回底栏。
  KeyEventResult _settingsKey(LogicalKeyboardKey key, bool down) {
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (down) _closeSettings();
      return KeyEventResult.handled;
    }
    final node = FocusManager.instance.primaryFocus;
    if (_confirms.contains(key)) {
      final onRow = _settingRows.any(
        (row) => row.enabled && _settingNode(row.setting) == node,
      );
      if (onRow || node?.debugLabel == switchLineFocusLabel) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.handled;
    }
    final rows = _settingRows;
    if (rows.isEmpty) return KeyEventResult.handled;
    final focused = rows.indexWhere((row) => _settingNode(row.setting) == node);
    final from = focused >= 0
        ? focused
        : _settingsIndex.clamp(0, rows.length - 1).toInt();
    _focusSettingRow(
      tvPlaybackSettingMove(
        rows,
        from,
        key == LogicalKeyboardKey.arrowUp ? -1 : 1,
      ),
    );
    return KeyEventResult.handled;
  }

  KeyEventResult _menuKey(_Menu menu, LogicalKeyboardKey key, bool down) {
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (down) _closeMenu();
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    // 倍速菜单左右键自定义倍速（0.01 微调，菜单不关，实时生效）。
    if (menu == _Menu.speed &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      final delta = key == LogicalKeyboardKey.arrowRight
          ? customSpeedStep
          : -customSpeedStep;
      final next = clampCustomSpeed(_session.speed + delta);
      unawaited(_change(() => _session.setSpeed(next)));
      // 焦点跟随到与新倍速最近的档位：微调跨过档位中点后
      // 焦点还停在旧档，误按确认会跳回旧档倍速。
      final values = _values(menu);
      if (values.isNotEmpty && _options.length >= values.length) {
        _options[nearestMenuIndex(values, next)].requestFocus();
      }
      return KeyEventResult.handled;
    }
    final values = _values(menu);
    final count = values.length;
    final index = _options.indexWhere((node) => node.hasPrimaryFocus);
    if (menu == _Menu.skip &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      if (index >= 0 && index < count) {
        final item = values[index] as _SkipItem;
        if (item == _SkipItem.intro || item == _SkipItem.outro) {
          unawaited(
            _stepSkip(
              intro: item == _SkipItem.intro,
              delta: key == LogicalKeyboardKey.arrowLeft ? -5 : 5,
            ),
          );
        }
      }
      return KeyEventResult.handled;
    }
    final step = key == LogicalKeyboardKey.arrowUp
        ? -1
        : key == LogicalKeyboardKey.arrowDown
        ? 1
        : 0;
    final target = index < 0 ? 0 : (index + step).clamp(0, count - 1).toInt();
    _options[target].requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final dark = playerTheme(context, television: true);
    return Theme(
      data: dark,
      child: ListenableBuilder(
        listenable: _session,
        builder: (context, _) {
          final failed = _session.error != null;
          return PopScope(
            canPop:
                failed || !_visible && _menu == null && !_settings && !_panel,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: Focus(
              focusNode: _surface,
              autofocus: true,
              onKeyEvent: _key,
              child: Scaffold(
                backgroundColor: Colors.black,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    PlayerVideo(
                      key: ValueKey(_session.player),
                      handle: widget.handle,
                      player: _session.player,
                      fit: _session.videoFit,
                    ),
                    DanmakuOverlay(
                      controller: _session.danmaku,
                      video: _session.videoSize,
                      fit: _session.videoFit,
                      style: _session.danmakuStyle,
                    ),
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: failed ? null : _tapSurface,
                        onDoubleTap: failed ? null : _doubleTapSurface,
                      ),
                    ),
                    FadePresence(
                      child: !_visible && _seekShown
                          ? const _Shade(top: false)
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown
                          ? ValueListenableBuilder<Duration?>(
                              valueListenable: _seekTarget,
                              builder: (context, _, _) => _bubble(),
                            )
                          : null,
                    ),
                    FadePresence(
                      child: _notice.isNotEmpty ? _noticeBubble() : null,
                    ),
                    if (!_visible && _seekShown)
                      _progress(bottom: 27, focusable: false),
                    ExcludeFocus(
                      excluding: !_visible || failed,
                      child: Visibility(
                        visible: _visible,
                        maintainState: true,
                        child: _controls(context),
                      ),
                    ),
                    // 加载/卡住层在播控之上：换线路按钮浮现即
                    // autofocus，遥控确认键直接可达（见 _key 守卫）。
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.loading
                          ? PlaybackLoading(session: _session)
                          : null,
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.ready && _session.stalled
                          ? Center(child: PlaybackStalled(session: _session))
                          : null,
                    ),
                    if (_panel && !failed) _episodePanel(),
                    if (_session.saveWarning case final warning?)
                      _saveWarning(warning),
                    if (_session.error case final error?)
                      PlaybackFailure(
                        session: _session,
                        error: error,
                        retryFocus: _retry,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _controls(BuildContext context) {
    // 图标以播放意图为准，缓冲时内核 playing=false 不误画播放键。
    final playing = !_session.paused;
    final menu = _menu;
    if (_settings && menu == null && !_danmakuDialog) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _repairSettingsFocus(),
      );
    }
    if (_visible && !_settings && menu == null && !_panel) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _repairRowFocus(),
      );
    }
    final preferences = _session.preferences;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Shade(top: true),
        const _Shade(top: false),
        Positioned(
          left: televisionInset,
          right: televisionInset,
          top: 27,
          child: Row(
            spacing: 24,
            children: [
              Expanded(
                child: Text(
                  '${_session.detail.drama.title} ${_session.episode.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    shadows: [Shadow(color: Color(0x66000000), blurRadius: 3)],
                  ),
                ),
              ),
              if (_visible &&
                  (preferences.showNetworkSpeed || preferences.showClock)) ...[
                Row(
                  spacing: 16,
                  children: [
                    if (preferences.showNetworkSpeed)
                      NetworkSpeedText(session: _session, style: _statusStyle),
                    if (preferences.showClock)
                      const ClockText(style: _statusStyle),
                  ],
                ),
              ],
            ],
          ),
        ),
        _progress(bottom: 142, focusable: true),
        // 主行单胶囊 5 项右对齐（播放设置钮在卡正下方）：
        // 上一集/播放暂停/下一集/选集/播放设置，次要项收
        // 进播放设置卡，不再横滚一排小胶囊。
        Positioned(
          left: televisionInset,
          right: televisionInset,
          bottom: 60,
          height: 66,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              _capsule([
                _round(
                  _previous,
                  Icons.skip_previous_rounded,
                  tr('上一集'),
                  () => _episode(-1),
                ),
                _round(
                  _play,
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  playing ? tr('暂停') : tr('播放'),
                  _togglePause,
                  strong: true,
                ),
                _round(
                  _next,
                  Icons.skip_next_rounded,
                  tr('下一集'),
                  () => _episode(1),
                ),
                _pill(
                  _episodesButton,
                  tr('选集'),
                  tr('选集'),
                  _openPanel,
                  icon: Icons.format_list_bulleted_rounded,
                ),
                _pill(
                  _settingsButton,
                  tr('播放设置'),
                  tr('播放设置'),
                  () => _settings ? _closeSettings() : _openSettings(),
                  icon: Icons.tune_rounded,
                ),
              ]),
            ],
          ),
        ),
        // 按键提示行：随菜单显隐，不建焦点、不进 Semantics。
        Positioned(
          left: televisionInset,
          right: televisionInset,
          bottom: 24,
          height: 24,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Text(
                tr('方向键移动 · OK 确认 · 菜单隐藏时 ←→ 快退/快进 10 秒 · 上/下键呼出菜单 · 返回上一级'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .65),
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  shadows: const [
                    Shadow(color: Color(0x99000000), blurRadius: 3),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_settings) _settingsCard(menu),
      ],
    );
  }

  /// 主行玻璃胶囊（上一集/播放暂停/下一集/选集/播放设置）。
  Widget _capsule(List<Widget> children) => V3Glass(
    radius: V3.radiusPill,
    color: V3.glass,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: children,
      ),
    ),
  );

  /// 播放设置卡（同树卡片非 Dialog）：右下主行上方，子菜单
  /// 在卡内渲染替换行列表，关子菜单回卡连调多项。
  Widget _settingsCard(_Menu? menu) {
    final size = MediaQuery.sizeOf(context);
    return Positioned(
      right: televisionInset,
      bottom: 138,
      width: math.min(420, size.width - televisionInset * 2),
      child: _MenuEnter(
        key: ValueKey<Object>(menu ?? 'settings'),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: V3.bgCard.withValues(alpha: .95),
            borderRadius: BorderRadius.circular(V3.radiusCard),
            border: Border.all(color: V3.glassCardBorder),
            boxShadow: const [
              BoxShadow(
                color: Color(0x80000000),
                blurRadius: 32,
                offset: Offset(0, 12),
              ),
            ],
          ),
          // 矮屏（540）卡限高滚动，落焦行 showOnScreen 入可见。
          constraints: BoxConstraints(
            maxHeight: math.max(160.0, size.height - 140),
          ),
          child: menu != null ? _menuBody(menu) : _settingsRows(),
        ),
      ),
    );
  }

  Widget _settingsRows() {
    final rows = _settingRows;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: Text(
            tr('播放设置'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            controller: _settingsScroll,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 2,
              children: [
                for (final (index, row) in rows.indexed)
                  _settingRow(index, row),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 设置行文案：左名称、右当前值；on 为开关开（值显绿）。
  (String, String, String, bool) _settingText(TvPlaybackSetting setting) =>
      switch (setting) {
        TvPlaybackSetting.danmaku => (
          tr('弹幕'),
          tr('弹幕开关'),
          !_session.danmakuSupported
              ? tr('无')
              : _session.danmakuEnabled
              ? tr('开')
              : tr('关'),
          _session.danmakuSupported && _session.danmakuEnabled,
        ),
        TvPlaybackSetting.danmakuSettings => (
          tr('弹幕设置'),
          tr('弹幕设置'),
          '',
          false,
        ),
        TvPlaybackSetting.skip => (
          tr('片头尾'),
          tr('跳过片头片尾'),
          _session.skipRange.enabled ? tr('开') : tr('关'),
          _session.skipRange.enabled,
        ),
        TvPlaybackSetting.speed => (
          tr('倍速'),
          tr('倍速'),
          speedLabel(_session.speed),
          false,
        ),
        TvPlaybackSetting.quality => (
          tr('清晰度'),
          tr('清晰度'),
          _session.qualityLabelWithInterpolation,
          false,
        ),
        TvPlaybackSetting.fit => (
          tr('比例'),
          tr('画面比例'),
          _session.videoFit.label,
          false,
        ),
        TvPlaybackSetting.volume => (
          tr('音量'),
          tr('音量'),
          '${_session.player.state.volume.round()}%',
          false,
        ),
        TvPlaybackSetting.sleep => (
          tr('定时'),
          tr('定时停止'),
          _session.sleepAtEpisodeEnd
              ? tr('播完本集')
              : _session.sleepMinutes > 0
              ? tr('{0} 分钟', [_session.sleepMinutes])
              : tr('关'),
          _session.sleepAtEpisodeEnd || _session.sleepMinutes > 0,
        ),
      };

  Widget _settingRow(int index, TvPlaybackSettingRow row) {
    final node = _settingNode(row.setting);
    final (name, label, value, on) = _settingText(row.setting);
    return ListenableBuilder(
      listenable: node,
      builder: (context, _) {
        final focused = row.enabled && node.hasPrimaryFocus;
        final ink = focused
            ? V3.onPillWhite
            : Colors.white.withValues(alpha: row.enabled ? .92 : .3);
        final valueInk = focused
            ? V3.onPillWhite
            : !row.enabled
            ? Colors.white.withValues(alpha: .3)
            : on
            ? V3.switchOn
            : Colors.white.withValues(alpha: .72);
        return Semantics(
          label: value.isEmpty ? label : '$label，$value',
          button: true,
          enabled: row.enabled,
          excludeSemantics: true,
          child: InkWell(
            focusNode: node,
            canRequestFocus: row.enabled,
            onTap: row.enabled ? () => _pressSetting(row.setting) : null,
            onFocusChange: (focused) {
              if (!focused) return;
              _settingsIndex = index;
              _settingsMemory = row.setting;
              // 矮屏卡滚动时落焦行必须入可见区，最小滚动。
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final box = node.context?.findRenderObject();
                if (box is RenderBox && box.hasSize) {
                  box.showOnScreen(rect: (Offset.zero & box.size).inflate(8));
                }
              });
            },
            borderRadius: BorderRadius.circular(10),
            focusColor: Colors.transparent,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            child: Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: focused ? V3.pillWhite : null,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (value.isNotEmpty)
                    Text(
                      value,
                      style: TextStyle(
                        color: valueInk,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: valueInk.withValues(alpha: .65),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 1.3,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  Widget _noticeBubble() => IgnorePointer(
    child: Align(
      alignment: const Alignment(0, -.45),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .68),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _notice,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _bubble() {
    final forward = _seekOffset >= 0;
    return Align(
      alignment: const Alignment(0, -.07),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              size: 24,
              color: Colors.white,
            ),
            Text(
              tr('{0} {1} 秒', [
                forward ? tr('快进') : tr('快退'),
                _seekOffset.abs(),
              ]),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progress({required double bottom, required bool focusable}) =>
      Positioned(
        left: televisionInset,
        right: televisionInset,
        bottom: bottom,
        height: 28,
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: !focusable || _visible,
          builder: (context) => ListenableBuilder(
            listenable: _bar,
            builder: (context, _) => ValueListenableBuilder<Duration?>(
              valueListenable: _seekTarget,
              builder: (context, _, _) => _progressRow(
                focused: focusable && _bar.hasPrimaryFocus,
                focusable: focusable,
              ),
            ),
          ),
        ),
      );

  Widget _progressRow({required bool focused, required bool focusable}) {
    final state = _session.player.state;
    final duration = state.duration;
    final total = duration.inMilliseconds;
    final position = _seekTarget.value ?? state.position;
    double fraction(Duration value) =>
        total > 0 ? (value.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    final played = fraction(position);
    final thickness = focused
        ? 8.0
        : _seekShown
        ? 6.0
        : 4.0;
    final knob = focused
        ? 20.0
        : _seekShown
        ? 14.0
        : 0.0;
    const clock = TextStyle(
      color: Colors.white,
      fontSize: 16,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final colors = Theme.of(context).colorScheme;
    final track = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final x = width * played;
        final skip = skipTrackFractions(_session.skipRange, duration);
        final marker = colors.primaryFixedDim.withValues(alpha: .72);
        final bar = Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .22),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: width * fraction(state.buffer),
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .38),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: x,
              height: thickness,
              decoration: BoxDecoration(
                color: V3.pillWhite,
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            if (skip.intro > 0)
              Positioned(
                left: 0,
                width: width * skip.intro,
                child: Container(
                  height: thickness,
                  decoration: BoxDecoration(
                    color: marker,
                    borderRadius: BorderRadius.circular(thickness / 2),
                  ),
                ),
              ),
            if (skip.outro > 0)
              Positioned(
                right: 0,
                width: width * skip.outro,
                child: Container(
                  height: thickness,
                  decoration: BoxDecoration(
                    color: marker,
                    borderRadius: BorderRadius.circular(thickness / 2),
                  ),
                ),
              ),
            if (knob > 0)
              Positioned(
                left: x - knob / 2,
                child: Container(
                  width: knob,
                  height: knob,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: focused
                        ? [
                            BoxShadow(
                              color: Colors.white.withValues(alpha: .45),
                              spreadRadius: 5,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
            if (focused)
              Positioned(
                left: x,
                bottom: 24,
                child: FractionalTranslation(
                  translation: const Offset(-.5, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x59000000),
                          blurRadius: 14,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      formatClock(position),
                      style: const TextStyle(
                        color: Color(0xFF111111),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        if (!focusable) return bar;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _commitPointerSeek(
            _seekFraction(details.localPosition.dx, width),
          ),
          onHorizontalDragStart: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragUpdate: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragEnd: (_) => _commitPointerSeek(),
          onHorizontalDragCancel: () {
            _seekTarget.value = null;
            if (_seekShown) setState(() => _seekShown = false);
          },
          child: bar,
        );
      },
    );
    return Row(
      spacing: 16,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(position),
            style: clock.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: focusable
              ? Semantics(
                  label: tr('播放进度'),
                  value: formatClock(position),
                  child: Focus(focusNode: _bar, skipTraversal: true, child: track),
                )
              : track,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(duration),
            textAlign: TextAlign.right,
            style: clock.copyWith(color: Colors.white.withValues(alpha: .72)),
          ),
        ),
      ],
    );
  }

  Widget _control(
    FocusNode node,
    String label,
    VoidCallback onPressed, {
    required ShapeBorder shape,
    required Widget Function(bool focused, bool enabled) builder,
  }) {
    final enabled = _enabled(node);
    return Semantics(
      label: label,
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      child: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final focused = enabled && node.hasPrimaryFocus;
          return AnimatedScale(
            scale: focused ? 1.08 : 1,
            duration: Motion.of(context, const Duration(milliseconds: 120)),
            curve: Motion.enter,
            child: InkWell(
              focusNode: node,
              canRequestFocus: enabled,
              onTap: enabled
                  ? () {
                      onPressed();
                      if (_menu == null && _visible) _scheduleHide();
                    }
                  : null,
              customBorder: shape,
              focusColor: Colors.transparent,
              hoverColor: Colors.transparent,
              highlightColor: Colors.transparent,
              splashColor: Colors.transparent,
              child: builder(focused, enabled),
            ),
          );
        },
      ),
    );
  }

  Decoration _look(bool focused, bool enabled, ShapeBorder shape, double rest) {
    return ShapeDecoration(
      shape: shape,
      color: focused
          ? V3.pillWhite
          : Colors.white.withValues(alpha: enabled ? rest : .06),
      shadows: focused
          ? const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 20,
                offset: Offset(0, 6),
              ),
            ]
          : null,
    );
  }

  Color _ink(bool focused, bool enabled, [Color? color]) {
    if (focused) return V3.onPillWhite;
    if (!enabled) return Colors.white.withValues(alpha: .3);
    return color ?? Colors.white;
  }

  Widget _round(
    FocusNode node,
    IconData icon,
    String label,
    VoidCallback onPressed, {
    bool strong = false,
  }) {
    const shape = CircleBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        width: 52,
        height: 52,
        decoration: _look(focused, enabled, shape, strong ? .22 : .14),
        child: ToggleIconSwitcher(
          child: Icon(
            icon,
            key: ValueKey(icon),
            size: strong ? 24 : 22,
            color: _ink(focused, enabled),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    FocusNode node,
    String text,
    String label,
    VoidCallback onPressed, {
    Color? color,
    IconData? icon,
  }) {
    const shape = StadiumBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: Alignment.center,
        decoration: _look(focused, enabled, shape, .14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            if (icon != null)
              Icon(icon, size: 19, color: _ink(focused, enabled, color)),
            Text(
              text,
              style: TextStyle(
                color: _ink(focused, enabled, color),
                fontSize: 17,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _menuBody(_Menu menu) {
    if (menu == _Menu.skip) return _skipMenuBody();
    final values = _values(menu);
    final selected = _selected(menu);
    String label(Object value) => switch (menu) {
      _Menu.speed => speedLabel(value as double),
      _Menu.quality => value == 0 ? tr('自动') : '${value}P',
      _Menu.fit => (value as VideoFit).label,
      _Menu.skip => '',
      _Menu.sleep => switch (value as int) {
        0 => tr('关闭'),
        -1 => tr('播完本集'),
        final minutes => tr('{0} 分钟', [minutes]),
      },
      _Menu.volume => '${value}%',
    };
    // 子菜单卡内渲染（外壳由播放设置卡提供）：档位多（清晰
    // 度/倍速）或矮屏时限高滚动，落焦档 onFocusChange 滚入
    // 可见区。限高为卡限高减卡内边距。
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: math.max(136.0, MediaQuery.sizeOf(context).height - 164),
      ),
      child: SingleChildScrollView(
        controller: _menuScroll,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 2,
          children: [
            for (final (index, value) in values.indexed)
              ListenableBuilder(
                listenable: _options[index],
                builder: (context, _) {
                  final focused = _options[index].hasPrimaryFocus;
                  final current = value == selected;
                  final mark = menu == _Menu.quality
                      ? qualityMark(
                          option: value as int,
                          selected: _session.quality,
                          actual: _session.actualQuality,
                        )
                      : PlaybackMark.none;
                  final color = focused
                      ? V3.onPillWhite
                      : current
                      ? V3.textPrimary
                      : Colors.white.withValues(alpha: .88);
                  return Semantics(
                    label: [
                      label(value),
                      if (playbackMarkLabel(mark).isNotEmpty)
                        playbackMarkLabel(mark),
                    ].join('，'),
                    selected: current,
                    button: true,
                    excludeSemantics: true,
                    child: InkWell(
                      focusNode: _options[index],
                      onTap: () => _pick(menu, value),
                      onFocusChange: (focused) {
                        if (!focused) return;
                        // 档位多时焦点档必须滚入菜单可见区，
                        // 最小滚动不居中，上下移动不整列跳。
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          final target = _options[index].context;
                          final box = target?.findRenderObject();
                          if (box is RenderBox && box.hasSize) {
                            box.showOnScreen(
                              rect: (Offset.zero & box.size).inflate(8),
                            );
                          }
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      focusColor: Colors.transparent,
                      hoverColor: Colors.transparent,
                      highlightColor: Colors.transparent,
                      splashColor: Colors.transparent,
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.fromLTRB(12, 0, 18, 0),
                        decoration: BoxDecoration(
                          color: focused ? V3.pillWhite : null,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          spacing: 8,
                          children: [
                            SizedBox(
                              width: 18,
                              child: current
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 18,
                                      color: color,
                                    )
                                  : null,
                            ),
                            Text(
                              label(value),
                              style: TextStyle(
                                color: color,
                                fontSize: 17,
                                fontWeight: current || focused
                                    ? FontWeight.w600
                                    : FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            if (mark != PlaybackMark.none)
                              PlaybackMarkBadge(mark: mark, onLight: focused),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (menu == _Menu.speed)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                child: Text(
                  tr('自定义 {0} · ←→ 调节', [speedLabel(_session.speed)]),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 14,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _episodePanel() {
    final episodes = _session.detail.episodes;
    final named = episodesNamed(episodes);
    final rows = ((_groupEnd - _groupStart) + 1) ~/ 2;
    const cellHeight = 46.0;
    const gap = 8.0;
    return Positioned(
      right: 32,
      top: 84,
      bottom: 158,
      width: 356,
      child: _MenuEnter(
        key: const ValueKey('episodes'),
        child: Focus(
          focusNode: _panelFocus,
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            decoration: BoxDecoration(
              color: V3.bgCard.withValues(alpha: .92),
              borderRadius: BorderRadius.circular(V3.radiusCard),
              border: Border.all(color: V3.glassCardBorder),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x80000000),
                  blurRadius: 32,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 10,
                  children: [
                    Text(
                      tr('选集'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (episodes.length > 1)
                      EpisodeOrderToggle(
                        dark: true,
                        focused: _panelZone == 2,
                        focusable: false,
                        onTap: () {
                          setState(() => _panelZone = 2);
                          _panelFocus.requestFocus();
                          EpisodeOrder.toggle();
                        },
                      ),
                    if (_panelTop > 0)
                      const Text(
                        '▲',
                        style: TextStyle(color: Colors.white54, fontSize: 10),
                      ),
                    Text(
                      episodeCountLabel(episodes.length),
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .65),
                        fontSize: 15,
                      ),
                    ),
                    if (_panelTop + _panelRows < rows)
                      const Text(
                        '▼',
                        style: TextStyle(color: Colors.white54, fontSize: 10),
                      ),
                  ],
                ),
                if (_hasSeasons) ...[
                  const SizedBox(height: 12),
                  _seasonChips(),
                ],
                if (_grouped) ...[
                  const SizedBox(height: 12),
                  _groupChips(episodes),
                ],
                const SizedBox(height: 14),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final visible = math.max(
                        1,
                        ((constraints.maxHeight + gap) / (cellHeight + gap))
                            .floor(),
                      );
                      _panelRows = visible;
                      var top = _panelTop
                          .clamp(0, math.max(0, rows - visible))
                          .toInt();
                      final focusRow = _offsetOf(_panelIndex) ~/ 2;
                      if (focusRow < top) top = focusRow;
                      if (focusRow >= top + visible) {
                        top = focusRow - visible + 1;
                      }
                      _panelTop = top;
                      return Column(
                        spacing: gap,
                        children: [
                          for (
                            var row = top;
                            row < math.min(rows, top + visible);
                            row++
                          )
                            Row(
                              spacing: 10,
                              children: [
                                for (var column = 0; column < 2; column++)
                                  Expanded(
                                    child:
                                        row * 2 + column <
                                            _groupEnd - _groupStart
                                        ? _episodeCell(
                                            _indexAt(row * 2 + column),
                                            named: named,
                                            height: cellHeight,
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                              ],
                            ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: Colors.white.withValues(alpha: .1)),
                const SizedBox(height: 12),
                Row(
                  spacing: 10,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(
                        tr('片源'),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .65),
                          fontSize: 15,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _hasLines
                          ? Wrap(
                              spacing: V3.chipGapTv,
                              runSpacing: V3.chipGapTv,
                              children: [
                                for (final (index, line)
                                    in _session.detail.playLines.indexed)
                                  _panelChip(
                                    line.name,
                                    selected: line.id == _session.detail.lineId,
                                    mark: lineMark(
                                      id: line.id,
                                      selectedId: _session.store.playLineOf(
                                        _session.detail.drama.id,
                                      ),
                                      playingId: _session.ready
                                          ? _session.detail.lineId
                                          : null,
                                    ),
                                    focused:
                                        _panelZone == 1 && _lineIndex == index,
                                    onTap: () {
                                      setState(() => _panelZone = 1);
                                      _panelFocus.requestFocus();
                                      _pickLine(index);
                                    },
                                  ),
                              ],
                            )
                          : Align(
                              alignment: Alignment.centerLeft,
                              child: _panelChip(
                                SourceSite.byId(
                                  _session.detail.drama.source,
                                ).name,
                                selected: true,
                                focused: false,
                              ),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  GlobalKey _seasonKey(int index) {
    while (_seasonKeys.length <= index) {
      _seasonKeys.add(GlobalKey());
    }
    return _seasonKeys[index];
  }

  /// 其他季胶囊行：TV 播放页此前没有选季入口（手机/平板
  /// 播放页都有季条），多季剧在 TV 上只能等自动连播跨季。
  /// 遥控上到此行左右选季、OK 切换直接播，下回分组/网格；
  /// 点按同样切换。选中季自动滚入可见区。
  Widget _seasonChips() {
    final seasons = _session.detail.seasons;
    if (_seasonChipRevealed != _seasonIndex) {
      _seasonChipRevealed = _seasonIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          revealChipMinimally(_seasonKey(_seasonIndex).currentContext);
        }
      });
    }
    return SizedBox(
      height: V3.chipRowHeightTv,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: V3.chipGapTv,
          children: [
            for (final (index, season) in seasons.indexed)
              KeyedSubtree(
                key: _seasonKey(index),
                child: _panelChip(
                  season.upcoming
                      ? tr('{0} · 待上线', [season.label])
                      : season.label,
                  selected: season.drama.id == _session.detail.drama.id,
                  focused: _panelZone == 4 && _seasonIndex == index,
                  onTap: () {
                    setState(() {
                      _panelZone = 4;
                      _seasonIndex = index;
                    });
                    _panelFocus.requestFocus();
                    _pickSeason(index);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  GlobalKey _groupKey(int group) {
    while (_groupKeys.length <= group) {
      _groupKeys.add(GlobalKey());
    }
    return _groupKeys[group];
  }

  /// 选集分组胶囊行（1-20 / 21-40…）：遥控上到此行左右切组，
  /// 确认/下回网格；点按同样切换。选中组自动滚入可见区。
  ///
  /// 全构建而非懒加载：当前集在远组时屏外胶囊也有 context，
  /// reveal 才能滚回来；reveal 最小滚动、不居中、首末钳制，
  /// 左右切组时胶囊行不整排跳动。
  Widget _groupChips(List<Episode> episodes) {
    if (_groupChipRevealed != _groupIndex) {
      _groupChipRevealed = _groupIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          revealChipMinimally(_groupKey(_groupIndex).currentContext);
        }
      });
    }
    return SizedBox(
      height: V3.chipRowHeightTv,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: V3.chipGapTv,
          children: [
            for (var position = 0; position < _groupCount; position++)
              Builder(
                builder: (context) {
                  final group = episodeGroupAtDisplayPosition(
                    episodes.length,
                    position,
                    _reversed,
                  );
                  return KeyedSubtree(
                    key: _groupKey(group),
                    child: _panelChip(
                      episodeGroupLabelOrdered(episodes, group, _reversed),
                      selected: group == _groupIndex,
                      focused: _panelZone == 3 && _groupIndex == group,
                      onTap: () {
                        setState(() {
                          _panelZone = 3;
                          _selectGroup(group);
                        });
                        _panelFocus.requestFocus();
                      },
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  /// 片源/分组胶囊：选中白底黑字，未选玻璃胶囊，焦点放大+描边。
  Widget _panelChip(
    String text, {
    required bool selected,
    required bool focused,
    VoidCallback? onTap,
    PlaybackMark mark = PlaybackMark.none,
  }) => GestureDetector(
    onTap: onTap,
    child: AnimatedScale(
      scale: focused ? V3.focusScale : 1,
      duration: V3.short,
      curve: V3.ease,
      child: Container(
        height: V3.chipHeightTv,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: V3.chipPaddingHTv),
        decoration: BoxDecoration(
          color: selected ? V3.pillWhite : V3.glassCard,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: focused
                ? selected
                      ? V3.onPillWhite
                      : Colors.white
                : selected
                ? Colors.transparent
                : V3.glassCardBorder,
            width: focused ? V3.focusStroke : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Text(
              text,
              style: TextStyle(
                fontSize: V3.fontChipTv,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w600,
                color: selected ? V3.onPillWhite : V3.textPrimary,
              ),
            ),
            if (mark != PlaybackMark.none)
              PlaybackMarkBadge(mark: mark, onLight: selected),
          ],
        ),
      ),
    ),
  );

  Widget _episodeCell(
    int index, {
    required bool named,
    required double height,
  }) {
    final episode = _session.detail.episodes[index];
    final current = index == _session.index;
    // 区失效时（单集停在正倒序区等）按网格显示焦点，
    // 不能出现面板开着却哪儿都没焦点的状态。
    final zone =
        (_panelZone == 2 && _session.detail.episodes.length <= 1) ||
            (_panelZone == 3 && !_grouped) ||
            (_panelZone == 4 && !_hasSeasons)
        ? 0
        : _panelZone;
    final focused = zone == 0 && _panelIndex == index;
    final watched = index < _session.index;
    return Semantics(
      label: episode.label,
      selected: current,
      button: true,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => _pickEpisode(index),
        child: AnimatedScale(
          scale: focused ? 1.04 : 1,
          duration: Motion.of(context, const Duration(milliseconds: 120)),
          curve: Motion.enter,
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: current ? V3.pillWhite : V3.glassCard,
              borderRadius: BorderRadius.circular(14),
              border: focused
                  ? Border.all(
                      color: current ? V3.onPillWhite : Colors.white,
                      width: 2,
                    )
                  : current
                  ? null
                  : Border.all(color: V3.glassCardBorder),
              boxShadow: focused
                  ? const [
                      BoxShadow(
                        color: Color(0x73000000),
                        blurRadius: 18,
                        offset: Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 5,
              children: [
                if (current)
                  const Icon(
                    Icons.play_arrow_rounded,
                    size: 18,
                    color: V3.onPillWhite,
                  ),
                Flexible(
                  child: Text(
                    named ? episode.label : '${episode.number}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: current
                          ? V3.onPillWhite
                          : watched
                          ? Colors.white.withValues(alpha: .45)
                          : Colors.white.withValues(alpha: .88),
                      fontSize: named ? 15 : 17,
                      fontWeight: current || focused
                          ? FontWeight.w600
                          : FontWeight.w600,
                    ),
                  ),
                ),
                if (episode.vip)
                  const Text(
                    'VIP',
                    style: TextStyle(
                      color: V3.rating,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _skipMenuBody() {
    final colors = Theme.of(context).colorScheme;
    final items = _values(_Menu.skip).cast<_SkipItem>();
    return PlaybackProgressBuilder(
      player: _session.player,
      listenBuffer: false,
      minInterval: const Duration(milliseconds: 500),
      builder: (context) {
        final range = _session.skipRange;
        final state = _session.player.state;
        final duration = state.duration;
        final currentIntro = _session.captureIntroSeconds();
        final currentOutro = _session.captureOutroSeconds();
        final trigger = outroTriggerSeconds(
          introSeconds: range.introSeconds,
          outroSeconds: range.outroSeconds,
          durationSeconds: duration.inSeconds,
        );
        // 卡内渲染：卡宽 420 减内边距正好旧宽 396，不再自带外壳。
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  Row(
                    children: [
                      Text(
                        tr('跳过片头片尾'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        tr('仅对当前剧集生效'),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .56),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  SkipTimelineBar(
                    range: range,
                    position: state.position,
                    duration: duration,
                  ),
                ],
              ),
            ),
            for (final (index, item) in items.indexed)
              ListenableBuilder(
                listenable: _options[index],
                builder: (context, _) {
                  final focused = _options[index].hasPrimaryFocus;
                  final ink = focused
                      ? Colors.black
                      : Colors.white.withValues(alpha: .92);
                  final subInk = focused
                      ? Colors.black.withValues(alpha: .7)
                      : Colors.white.withValues(alpha: .56);
                  if (item == _SkipItem.clear) {
                    return Semantics(
                      label: tr('重置全部'),
                      button: true,
                      excludeSemantics: true,
                      child: InkWell(
                        focusNode: _options[index],
                        onTap: () => _pick(_Menu.skip, item),
                        borderRadius: BorderRadius.circular(10),
                        focusColor: Colors.transparent,
                        hoverColor: Colors.transparent,
                        highlightColor: Colors.transparent,
                        splashColor: Colors.transparent,
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: focused
                                ? Colors.white
                                : Colors.white.withValues(alpha: .06),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            spacing: 6,
                            children: [
                              Icon(
                                Icons.restart_alt_rounded,
                                size: 18,
                                color: ink,
                              ),
                              Text(
                                tr('重置全部'),
                                style: TextStyle(
                                  color: ink,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                  final isIntro = item == _SkipItem.intro;
                  final seconds = isIntro
                      ? range.introSeconds
                      : range.outroSeconds;
                  final active = seconds > 0;
                  final title = isIntro ? tr('跳过片头') : tr('跳过片尾');
                  final subtitle = isIntro
                      ? tr('确认设为 {0} · 左右微调', [formatSkipClock(currentIntro)])
                      : currentOutro == null
                      ? tr('左右微调')
                      : trigger != null
                      ? tr('确认设为 {0} · 播至 {1}', [
                          formatSkipClock(currentOutro),
                          formatSkipClock(trigger),
                        ])
                      : tr('确认设为 {0} · 左右微调', [formatSkipClock(currentOutro)]);
                  final accent = isIntro ? colors.primary : colors.tertiary;
                  final valueColor = focused
                      ? Colors.black
                      : active
                      ? accent
                      : Colors.white.withValues(alpha: .56);
                  return Semantics(
                    label:
                        '$title ${active ? formatSkipClock(seconds) : tr('关闭')}',
                    button: true,
                    excludeSemantics: true,
                    child: InkWell(
                      focusNode: _options[index],
                      onTap: () => _pick(_Menu.skip, item),
                      borderRadius: BorderRadius.circular(10),
                      focusColor: Colors.transparent,
                      hoverColor: Colors.transparent,
                      highlightColor: Colors.transparent,
                      splashColor: Colors.transparent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: focused
                              ? Colors.white
                              : Colors.white.withValues(alpha: .06),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          spacing: 10,
                          children: [
                            Icon(
                              isIntro
                                  ? Icons.first_page_rounded
                                  : Icons.last_page_rounded,
                              size: 22,
                              color: focused
                                  ? Colors.black
                                  : active
                                  ? accent
                                  : Colors.white.withValues(alpha: .6),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 2,
                                children: [
                                  Text(
                                    title,
                                    style: TextStyle(
                                      color: ink,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: subInk,
                                      fontSize: 12,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 2,
                              children: [
                                Icon(
                                  Icons.chevron_left_rounded,
                                  size: 18,
                                  color: seconds > 0
                                      ? valueColor
                                      : valueColor.withValues(alpha: .28),
                                ),
                                Text(
                                  active ? formatSkipClock(seconds) : tr('关闭'),
                                  style: TextStyle(
                                    color: valueColor,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: seconds < dramaSkipMaxSeconds
                                      ? valueColor
                                      : valueColor.withValues(alpha: .28),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }

  Widget _saveWarning(String warning) => Positioned(
    top: 27,
    left: televisionInset,
    right: televisionInset,
    child: Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xE6322424),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          warning,
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
    ),
  );
}

class _Shade extends StatelessWidget {
  const _Shade({required this.top});
  final bool top;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
      child: SizedBox(
        width: double.infinity,
        height: top ? 130 : 220,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: top
                  ? const [Color(0xA6000000), Color(0x00000000)]
                  : const [Color(0x00000000), Color(0xB3000000)],
            ),
          ),
        ),
      ),
    ),
  );
}

class _MenuEnter extends StatelessWidget {
  const _MenuEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(24 * (1 - t), 0),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
