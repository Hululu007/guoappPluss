import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/focus_ring.dart';
import '../../app_language.dart';
import '../../content_translation.dart';
import '../../drama_details.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../player/chip_reveal.dart';
import '../player/episode_order.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/translated_text.dart';
import 'poster_glow.dart';
import 'update_read_chip.dart';

const _background = V3.bgPrimary; // 暖黑氛围底
const _accent = Colors.white; // 焦点白描边
const _scoreColor = V3.rating;
const _inset = 48.0;
const _verticalInset = 28.0;
const _columnPad = 24.0; // 两栏靠竖线一侧的内边距
const _cellHeight = 46.0;
const _rowGap = 10.0;
const _columnGap = 8.0;
const _rowExtent = _cellHeight + _rowGap;
const _headerHeight = 34.0; // 右栏选集标题行
const _blockGap = 6.0; // 右栏各块间距
const _focusDuration = Duration(milliseconds: 150);
const _focusShadow = [
  BoxShadow(color: Color(0x80000000), blurRadius: 22, offset: Offset(0, 8)),
];
final _yearPattern = RegExp(r'^\d{4}');
final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

/// 左栏宽：屏宽 34%，钳制 250–360。
double tvDetailLeftWidth(double width) => (width * 0.34).clamp(250.0, 360.0);

/// 选集列数：按右栏内容宽算，钳制 6–10。
int tvDetailColumns(double rightWidth) =>
    ((rightWidth + _columnGap) / 68).floor().clamp(6, 10);

/// 网格完整可见行数（其下再渲染一行半透明预览）。
int tvDetailVisibleRows(double gridHeight) =>
    math.max(1, ((gridHeight + _rowGap) / _rowExtent).floor());

TextStyle _text(
  double size,
  double line,
  Color color, [
  FontWeight weight = FontWeight.w400,
]) => TextStyle(
  fontSize: size,
  height: line / size,
  color: color,
  fontWeight: weight,
);

(List<double>, List<Color>) _eased(Color color, List<(double, double)> keys) {
  const steps = 8;
  final stops = <double>[];
  final colors = <Color>[];
  for (var i = 0; i + 1 < keys.length; i++) {
    final (from, fromAlpha) = keys[i];
    final (to, toAlpha) = keys[i + 1];
    for (var step = 0; step < steps; step++) {
      final t = step / steps;
      stops.add(from + (to - from) * t);
      colors.add(
        color.withValues(
          alpha: fromAlpha + (toAlpha - fromAlpha) * t * t * (3 - 2 * t),
        ),
      );
    }
  }
  final (last, lastAlpha) = keys.last;
  stops.add(last);
  colors.add(color.withValues(alpha: lastAlpha));
  return (stops, colors);
}

enum _Column { left, right }

/// 左栏按钮稳定 id：剧评/更新已读等条件钮异步插入或消失时，
/// 焦点认 id 不认下标，同一焦点环不换标签（287 审计 P1）。
enum _ActionId { play, follow, update, other, reviews, more, description }

/// 右栏行序：选集标题行的排序开关在最上，其下季/线路/分组/网格。
enum _Row { order, seasons, lines, ranges, grid }

class TelevisionDetail extends StatefulWidget {
  const TelevisionDetail({
    super.key,
    required this.details,
    required this.store,
    required this.status,
    required this.onResume,
    required this.onEpisode,
    required this.onSeason,
    required this.onLine,
    required this.onDescription,
    this.onOtherFollows,
    this.onReviews,
    this.onDownload,
    this.onSwitchSource,
    this.onRelated,
  });
  final DramaDetails details;
  final LocalStore store;
  final Widget status;
  final VoidCallback? onResume;
  final ValueChanged<int> onEpisode;
  final ValueChanged<DramaSeason> onSeason;
  final ValueChanged<String> onLine;
  final VoidCallback onDescription;
  final VoidCallback? onOtherFollows;

  /// 剧评入口（仅有真实评论数据的站源传入，null 时不显示）。
  final VoidCallback? onReviews;

  /// 「更多功能」菜单项（六键可达）：下载选集 / 换源播放 /
  /// 相关作品，复用手机/PC 同一逻辑。null 时该项不出现
  /// （无下载能力或集数未就绪、相关预探无数据），三项全
  /// null 时左栏不显示「更多功能」钮，不留空白入口。
  final VoidCallback? onDownload;
  final VoidCallback? onSwitchSource;
  final VoidCallback? onRelated;

  @override
  State<TelevisionDetail> createState() => TelevisionDetailState();
}

class TelevisionDetailState extends State<TelevisionDetail> {
  final _focus = FocusNode();
  final _statusFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  final _seasonKeys = <GlobalKey>[];
  final _rangeKeys = <GlobalKey>[];
  final _lineKeys = <GlobalKey>[];
  _Column _column = _Column.left;
  _ActionId _actionId = _ActionId.play; // 左栏记忆钮（稳定 id）
  List<_ActionId> _lastActionIds = const [_ActionId.play];

  /// 用户已用方向键/点按导航过：集数到达、_entered、重试
  /// autofocus 等异步落焦只在未导航或焦点丢失时抢焦，
  /// 已移动的游标不被重置回播放钮（287 审计 P0）。
  bool _navigated = false;
  _Row _rightRow = _Row.grid; // 右栏记忆行，首次跨栏落网格当前集
  int? _season;
  int? _line;
  int _range = 0;
  int _top = 0;
  int? _cell;
  int _columns = 10;
  int _visibleRows = 2;
  Object? _located;
  bool _orderSeen = EpisodeOrder.reversed.value;
  Timer? _repeat;
  LogicalKeyboardKey? _held;
  int _repeatCount = 0;

  /// 长按重复步进时网格/横排动画缩短到步进间隔以内，
  /// 焦点格不跑出可见窗等动画追（287 审计 P1）。
  Duration get _motionDuration =>
      _repeatCount > 0 ? const Duration(milliseconds: 45) : _focusDuration;

  @visibleForTesting
  bool get debugOnLeftColumn => _column == _Column.left;
  @visibleForTesting
  int get debugActionIndex => _actionIndex;
  @visibleForTesting
  String get debugActionId => _actionId.name;
  @visibleForTesting
  bool get debugNavigated => _navigated;
  @visibleForTesting
  String get debugRightRow => _rightRow.name;
  @visibleForTesting
  int? get debugCellIndex => _cell;
  @visibleForTesting
  int get debugColumns => _columns;
  @visibleForTesting
  int get debugVisibleRows => _visibleRows;

  DramaDetails get _details => widget.details;
  List<Episode> get _episodes => _details.episodes;
  bool get _seasoned => _details.seasons.length > 1;
  bool get _lined => _details.playLines.length > 1;
  int get _lineIndex =>
      (_line ??
              math.max(
                0,
                _details.playLines.indexWhere(
                  (line) => line.id == _details.lineId,
                ),
              ))
          .clamp(0, math.max(0, _details.playLines.length - 1));
  bool get _ranged => _episodes.length > episodeGroupSize;

  int get _rangeSize => episodeGroupSize;

  int get _rangeCount => (_episodes.length / _rangeSize).ceil();
  int get _start => _range * _rangeSize;
  int get _end => math.min(_start + _rangeSize, _episodes.length);
  int get _rows => ((_end - _start) / _columns).ceil();
  int get _maxTop => math.max(0, _rows - _visibleRows);
  UpdateReadInfo get _updateInfo => updateReadInfo(
    widget.store,
    dramaId: _details.drama.id,
    seasonIds: [for (final season in _details.seasons) season.drama.id],
  );

  int get _actionCount => _actionItems.length;

  int get _actionIndex {
    final index = _actionItems.indexWhere((item) => item.$1 == _actionId);
    return index < 0 ? 0 : index;
  }

  /// 条件钮插入/消失后对账：焦点 id 还在就原样保留；消失时
  /// 按旧顺序落最近存活项（先向后、再向前），不按下标变身。
  void _reconcileAction() {
    final ids = [for (final item in _actionItems) item.$1];
    if (!ids.contains(_actionId)) {
      final at = _lastActionIds.indexOf(_actionId);
      _ActionId? fallback;
      for (var i = at + 1; i < _lastActionIds.length && fallback == null; i++) {
        if (ids.contains(_lastActionIds[i])) fallback = _lastActionIds[i];
      }
      for (var i = at - 1; i >= 0 && fallback == null; i--) {
        if (ids.contains(_lastActionIds[i])) fallback = _lastActionIds[i];
      }
      _actionId = fallback ?? ids.first;
    }
    _lastActionIds = ids;
  }

  int get _seasonIndex =>
      (_season ??
              math.max(
                0,
                _details.seasons.indexWhere(
                  (season) => season.drama.id == _details.drama.id,
                ),
              ))
          .clamp(0, math.max(0, _details.seasons.length - 1));

  List<_Row> get _availableRight => [
    if (_episodes.length > 1) _Row.order,
    if (_seasoned) _Row.seasons,
    if (_episodes.isNotEmpty && _lined) _Row.lines,
    if (_episodes.isNotEmpty && _ranged) _Row.ranges,
    if (_episodes.isNotEmpty) _Row.grid,
  ];

  bool get _reversed => EpisodeOrder.reversed.value;

  /// 绝对集下标在其组内的展示偏移（倒序时镜像）。
  int _offsetOf(int index) =>
      episodeOffsetOfIndex(_episodes.length, index, _reversed);

  /// 当前组内展示偏移对应的绝对集下标。
  int _indexAt(int offset) =>
      episodeIndexAtOffset(_episodes.length, _range, offset, _reversed);

  @override
  void initState() {
    super.initState();
    // 初始焦点无条件落左栏主体（播放钮）：加载期/下架无重试时
    // 也必须有可见焦点环，早按方向键不被吞（287 审计 P0）。
    // 调用方 focusPlay/focusEpisode 的 post-frame 回调注册更晚，
    // 会覆盖这里的默认落点；status 重试钮不再 autofocus 抢焦，
    // 左栏右键可达。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          (ModalRoute.of(context)?.isCurrent ?? true) &&
          !_focus.hasPrimaryFocus &&
          !_statusFocus.hasFocus) {
        _focus.requestFocus();
      }
    });
    // status 重试钮 autofocus 后刷新 PopScope 两段式返回判定。
    _statusFocus.addListener(_onStatusFocusChange);
    // 续播到远组时分组胶囊先滚入可见，不等第一次方向键。
    _reveal();
  }

  @override
  void didUpdateWidget(TelevisionDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 集数到达后焦点仲裁：用户未导航时收回主体默认落点；
    // 已导航且主体仍持焦时保留游标不抢；焦点丢失（status
    // 重试钮随集数到达卸载、掉回 scope）时收回主体且保留
    // 栏位/行记忆，换季瞬态恢复原行不瞬移左栏。
    if (oldWidget.details.episodes.isEmpty && _episodes.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) {
          return;
        }
        final primary = FocusManager.instance.primaryFocus;
        final lost = primary == null || primary is FocusScopeNode;
        if (!_focus.hasPrimaryFocus && (!_navigated || lost)) {
          _focus.requestFocus();
        }
      });
      _reveal();
    }
  }

  void _onStatusFocusChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _stopRepeat();
    _statusFocus.removeListener(_onStatusFocusChange);
    _focus.dispose();
    _statusFocus.dispose();
    super.dispose();
  }

  void focusPlay() => _move(() {
    _column = _Column.left;
    _actionId = _ActionId.play;
  });

  /// 异步就绪落焦（_entered/自动播放未播）：用户已导航且焦点
  /// 还在详情内（主体或 status 重试钮）时不抢，保留游标；
  /// 未导航或焦点丢失才落播放钮。
  void focusPlayIfIdle() {
    final primary = FocusManager.instance.primaryFocus;
    final lost = primary == null || primary is FocusScopeNode;
    if (_navigated && !lost) return;
    focusPlay();
  }

  /// 弹窗/弹层关闭后显式恢复详情游标焦点（不重置栏位/格）。
  void refocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _focus.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void focusEpisode(int index) {
    _locate();
    if (index < 0 || index >= _episodes.length) return;
    _move(() {
      _column = _Column.right;
      _rightRow = _Row.grid;
      _show(index);
      _cell = index;
    });
  }

  void _locate() {
    // 键含线路与首末集号：同集数换线（详情内切线/播放页换线
    // 返回）也要清游标跟随已选线路与续播集，不能只看集数
    // 长度留陈旧线路游标（287 审计 P1）。
    final key = (
      _details.drama.id,
      _details.lineId,
      _episodes.length,
      _episodes.firstOrNull?.number,
      _episodes.lastOrNull?.number,
    );
    if (key == _located) return;
    _located = key;
    _cell = null;
    _season = null;
    _line = null;
    if (_episodes.isNotEmpty) _show(_details.resumeIndex);
  }

  void _show(int index) {
    _range = index ~/ _rangeSize;
    _keep(index);
  }

  void _keep(int index) {
    final row = _offsetOf(index) ~/ _columns;
    _top =
        (row < _top
                ? row
                : row > _top + _visibleRows - 1
                ? row - _visibleRows + 1
                : _top)
            .clamp(0, _maxTop);
  }

  bool _visible(int index) {
    if (index < _start || index >= _end) return false;
    final row = _offsetOf(index) ~/ _columns;
    return row >= _top && row < _top + _visibleRows;
  }

  /// 集数变化后游标集失效（换季/换线集数变短）时补一个有效落点，
  /// 不动当前分组窗口；进网格时再按可见性精修（_enterGrid）。
  void _ensureCellValid() {
    if (_episodes.isEmpty) return;
    final cell = _cell;
    if (cell != null && cell >= 0 && cell < _episodes.length) return;
    _cell = _visible(_details.resumeIndex)
        ? _details.resumeIndex
        : _indexAt(math.min(_top * _columns, _end - _start - 1));
  }

  void _move(VoidCallback change) {
    setState(change);
    _focus.requestFocus();
    _reveal();
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
    _held = null;
    _repeatCount = 0;
  }

  /// 游标快照：长按步进无变化（到边缘）时停定时器空转。
  Object get _cursorSnapshot =>
      (_column, _actionId, _rightRow, _season, _line, _range, _cell, _top);

  KeyEventResult _onKey(KeyEvent event) {
    final key = event.logicalKey;
    // KeyUp 先处理：被弹窗遮盖/焦点已移走时松手也要清长按，
    // 否则 _held 残留、定时器在遮盖下空转（287 审计 P1）。
    if (event is KeyUpEvent) {
      if (key == _held) _stopRepeat();
      return KeyEventResult.ignored;
    }
    if (!_arrows.contains(key) ||
        !_focus.hasPrimaryFocus ||
        pageRouteCovered(context)) {
      if (pageRouteCovered(context)) _stopRepeat();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return key == _held ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    _stopRepeat();
    _navigated = true;
    final before = _cursorSnapshot;
    final (handled, refocus) = _step(key);
    if (!handled) return KeyEventResult.ignored;
    if (!refocus) {
      // 焦点已交给 status 重试钮，只刷新栏位视觉，不抢回；
      // 也不启动长按重复，否则定时器会在回左栏后又跨回来。
      setState(() {});
      return KeyEventResult.handled;
    }
    _move(() {});
    if (_cursorSnapshot == before) return KeyEventResult.handled;
    _held = key;
    _repeat = Timer(
      const Duration(milliseconds: 400),
      () => _accelerate(key, 0),
    );
    return KeyEventResult.handled;
  }

  void _accelerate(LogicalKeyboardKey key, int count) {
    if (!mounted ||
        !_focus.hasPrimaryFocus ||
        pageRouteCovered(context) ||
        _held != key) {
      _stopRepeat();
      return;
    }
    _repeatCount = count + 1;
    final before = _cursorSnapshot;
    final (handled, refocus) = _step(key);
    if (!handled) {
      _stopRepeat();
      return;
    }
    if (refocus) {
      _move(() {});
    } else {
      setState(() {});
      _stopRepeat();
      return;
    }
    if (_cursorSnapshot == before) {
      _stopRepeat();
      return;
    }
    _repeat = Timer(
      Duration(milliseconds: math.max(50, 150 - count * 10)),
      () => _accelerate(key, count + 1),
    );
  }

  /// 返回（是否处理， 是否把焦点收回主体）。跨到 status 重试钮时
  /// 焦点不在主体上，refocus 为 false。
  (bool, bool) _step(LogicalKeyboardKey key) {
    if (_column == _Column.left) {
      switch (key) {
        case LogicalKeyboardKey.arrowUp:
          _actionId = _actionItems[math.max(0, _actionIndex - 1)].$1;
        case LogicalKeyboardKey.arrowDown:
          _actionId =
              _actionItems[math.min(_actionCount - 1, _actionIndex + 1)].$1;
        case LogicalKeyboardKey.arrowRight:
          return _crossRight();
        default: // 左键在左栏停住
          break;
      }
      return (true, true);
    }
    switch (key) {
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
        return _rightVertical(key == LogicalKeyboardKey.arrowDown);
      case LogicalKeyboardKey.arrowLeft:
        _rightSide(-1);
      case LogicalKeyboardKey.arrowRight:
        _rightSide(1);
      default:
        break;
    }
    return (true, true);
  }

  /// 左栏右键跨栏：落右栏记忆行/格（首次网格当前集）；空集直达
  /// status 重试钮，无重试钮时落季行，再无则停在左栏。
  (bool, bool) _crossRight() {
    if (_episodes.isEmpty) {
      if (_focusStatus()) {
        _column = _Column.right;
        return (true, false);
      }
      if (_seasoned) {
        _column = _Column.right;
        _rightRow = _Row.seasons;
      }
      return (true, true);
    }
    _column = _Column.right;
    _enter(_availableRight.contains(_rightRow) ? _rightRow : _Row.grid);
    return (true, true);
  }

  (bool, bool) _rightVertical(bool down) {
    if (_rightRow == _Row.grid &&
        _episodes.isNotEmpty &&
        _gridStep(down ? _columns : -_columns)) {
      return (true, true);
    }
    final rows = _availableRight;
    final index = rows.indexOf(_rightRow);
    if (index < 0) {
      // 换季瞬态集数为空、记忆行暂不可用：上键去季行，下键去
      // status 重试钮；不按方向键时记忆原样保留。
      if (!down && rows.isNotEmpty) _enter(rows.last);
      if (down && _episodes.isEmpty && _focusStatus()) {
        return (true, false);
      }
      return (true, true);
    }
    final next = index + (down ? 1 : -1);
    if (next >= 0 && next < rows.length) {
      _enter(rows[next]);
    } else if (down && next >= rows.length && _episodes.isEmpty) {
      if (_focusStatus()) return (true, false);
    }
    return (true, true);
  }

  void _rightSide(int delta) {
    // 换季瞬态集数为空：除季行外右栏行暂不可用，左键回左栏。
    if (_episodes.isEmpty && _rightRow != _Row.seasons) {
      if (delta < 0) _column = _Column.left;
      return;
    }
    switch (_rightRow) {
      case _Row.order:
        // 排序行左键回左栏（与季/线路/分组左边缘同义），
        // 右键停住靠上下离开（287 审计 P1）。
        if (delta < 0) _column = _Column.left;
      case _Row.seasons:
        if (delta < 0 && _seasonIndex == 0) {
          _column = _Column.left;
        } else {
          _season = (_seasonIndex + delta).clamp(
            0,
            _details.seasons.length - 1,
          );
        }
      case _Row.lines:
        if (delta < 0 && _lineIndex == 0) {
          _column = _Column.left;
        } else {
          _line = (_lineIndex + delta).clamp(0, _details.playLines.length - 1);
        }
      case _Row.ranges:
        // 左右键按展示顺序走：倒序时右键去绝对组号更小的组；
        // 展示最左一组再左键回左栏。
        final position = episodeGroupDisplayPosition(
          _episodes.length,
          _range,
          _reversed,
        );
        if (delta < 0 && position == 0) {
          _column = _Column.left;
          break;
        }
        final range = (_range + (_reversed ? -delta : delta)).clamp(
          0,
          _rangeCount - 1,
        );
        if (range != _range) {
          _range = range;
          _top = 0;
          _syncCellToRange();
        }
      case _Row.grid:
        if (_episodes.isEmpty) {
          if (delta < 0) _column = _Column.left;
          break;
        }
        _enterGridIfStale();
        // 左右线性逐集跨行跨组往返对称（与播放器选集面板同
        // 口径）：行首左键回上一行末集、组首回上一组末集，
        // 只有展示首集左键回左栏。旧口径第 0 列一律踢回左栏，
        // ep21 左键到不了 ep20（Jordan 分组选集反馈）。
        final atDisplayFirst = _reversed
            ? _cell == _episodes.length - 1
            : _cell == 0;
        if (delta < 0 && atDisplayFirst) {
          _column = _Column.left;
          break;
        }
        final cell = (_cell! + (_reversed ? -delta : delta)).clamp(
          0,
          _episodes.length - 1,
        );
        final range = cell ~/ _rangeSize;
        if (range != _range) {
          _range = range;
          _top = delta > 0 ? 0 : _maxTop;
        }
        _cell = cell;
        _keep(cell);
    }
  }

  bool _gridStep(int delta) {
    _enterGridIfStale();
    // delta 是展示行距（±列数）：倒序时展示下一行是更小的集号，
    // 全部在展示偏移空间里走，最后映射回绝对下标。
    final offset = _offsetOf(_cell!);
    final row = offset ~/ _columns;
    final size = _end - _start;
    if (delta < 0) {
      // 组首行上键交回上一行（分组行）：287 跨上一组末行让
      // 分组行够不着（续播远组要连按穿过所有前组），且与
      // 播放器选集面板口径相反。下键组末跨组保留（网格
      // 下方无行），上键随时可逃回分组行选组。
      if (row == 0) return false;
      _cell = _indexAt(offset + delta);
    } else if (row + 1 < _rows) {
      _cell = _indexAt(math.min(offset + delta, size - 1));
    } else {
      // 展示顺序的下一组：倒序时是绝对组号减一。
      final next = _range + (_reversed ? -1 : 1);
      if (next < 0 || next >= _rangeCount) return true;
      final column = offset % _columns;
      _range = next;
      _top = 0;
      _cell = _indexAt(math.min(column, _end - _start - 1));
    }
    _keep(_cell!);
    return true;
  }

  void _enter(_Row row) {
    _rightRow = row;
    if (row == _Row.grid) _enterGrid();
  }

  void _enterGrid() {
    // 首落点认续播集（与播放钮同一集），不是已看完的当前集；
    // 无记录时 resumeIndex 为展示组首集方向的第 0 集。
    _cell = [_cell, _details.resumeIndex].firstWhere(
      (cell) => cell != null && _visible(cell),
      orElse: () => _indexAt(math.min(_top * _columns, _end - _start - 1)),
    );
    _keep(_cell!);
  }

  /// 分组行换组后同步选集游标：续播集在本组停续播集，
  /// 否则落组内展示首集（与播放器选集面板一致）。旧口径
  /// 不动 _cell，进网格落点随组而变无法预期。
  void _syncCellToRange() {
    final resume = _details.resumeIndex;
    _cell = resume >= _start && resume < _end ? resume : _indexAt(0);
    _keep(_cell!);
  }

  void _enterGridIfStale() {
    final cell = _cell;
    if (cell == null || cell < _start || cell >= _end) _enterGrid();
  }

  bool _focusStatus() {
    final node = _statusFocus.descendants
        .where((node) => node.canRequestFocus && !node.skipTraversal)
        .firstOrNull;
    if (node == null) return false;
    node.requestFocus();
    return true;
  }

  void _activate() {
    if (_column == _Column.left) {
      _actionItems[_actionIndex].$6();
      return;
    }
    switch (_rightRow) {
      case _Row.seasons:
        widget.onSeason(_details.seasons[_seasonIndex]);
      case _Row.lines:
        widget.onLine(_details.playLines[_lineIndex].id);
      case _Row.order:
        EpisodeOrder.toggle();
        // 展示顺序翻转后选中分组胶囊位置互换，滚回可见区；
        // 点按路径经 _move 已 reveal，遥控 OK 原先漏了。
        _reveal();
      case _Row.ranges:
        _move(() => _enter(_Row.grid));
      case _Row.grid:
        if (_episodes.isEmpty) return;
        _enterGridIfStale();
        widget.onEpisode(_cell!);
    }
  }

  void _tapAction(int index) {
    _navigated = true;
    _move(() {
      _column = _Column.left;
      _actionId = _actionItems[index].$1;
    });
    _activate();
  }

  void _tap(_Row row, int index) {
    _navigated = true;
    _move(() {
      _column = _Column.right;
      _rightRow = row;
      switch (row) {
        case _Row.seasons:
          _season = index;
        case _Row.lines:
          _line = index;
        case _Row.order:
          break;
        case _Row.ranges:
          _range = index;
          _top = 0;
          _syncCellToRange();
        case _Row.grid:
          _cell = index;
      }
    });
    _activate();
  }

  void _toggleFollow() => unawaited(
    widget.store.toggleFavorite(_details.drama).catchError((Object failure) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    }),
  );

  /// 「更多功能」菜单：下载选集 / 换源播放 / 相关作品收进一个
  /// 左栏钮（直排三钮在 960×540 全钮齐全时会溢出）。弹窗首项
  /// autofocus，上下方向 + OK（空格/回车同 OK 走 ActivateIntent）
  /// 可达，返回/ESC 关闭；关闭后还焦左栏「更多功能」触发钮
  /// （游标 _actionId 不动，refocus 只收回主体焦点）。选中先关
  /// 菜单再执行回调，回调同步压入的页面/弹窗成为当前路由时
  /// refocus 的 isCurrent 守卫不抢焦，其关闭还焦由调用方
  /// whenComplete(refocus) 负责。
  void _showMoreMenu() {
    final items = <(IconData, String, VoidCallback)>[
      if (widget.onDownload case final onDownload?)
        (Icons.download_rounded, tr('下载选集'), onDownload),
      if (widget.onSwitchSource case final onSwitchSource?)
        (Icons.swap_horiz_rounded, tr('换源播放'), onSwitchSource),
      if (widget.onRelated case final onRelated?)
        (Icons.grid_view_rounded, tr('相关作品'), onRelated),
    ];
    if (items.isEmpty) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                  child: Text(
                    tr('更多功能'),
                    style: Theme.of(dialogContext).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                for (final (index, (icon, label, action)) in items.indexed)
                  TileFocus(
                    builder: (focusNode) => ListTile(
                      focusNode: focusNode,
                      autofocus: index == 0,
                      leading: Icon(icon),
                      title: Text(label),
                      onTap: () {
                        Navigator.of(dialogContext).pop();
                        action();
                      },
                    ),
                  ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ).whenComplete(refocus),
    );
  }

  /// 横排（季/线路/分组）焦点 reveal：最小滚动、不居中、首末钳制。
  /// 纵向换行或行内小步移动时已可见的横排不动，不再整排跳到居中。
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    for (final key in [
      if (_seasoned) _key(_seasonKeys, _seasonIndex),
      if (_lined) _key(_lineKeys, _lineIndex),
      if (_ranged) _key(_rangeKeys, _range),
    ]) {
      revealChipMinimally(
        key.currentContext,
        margin: 16,
        duration: _motionDuration,
      );
    }
  });

  GlobalKey _key(List<GlobalKey> keys, int index) {
    while (keys.length <= index) {
      keys.add(GlobalKey());
    }
    return keys[index];
  }

  bool _focused(_Row row) =>
      _focus.hasPrimaryFocus && _column == _Column.right && _rightRow == row;

  bool _actionFocused(_ActionId id) =>
      _focus.hasPrimaryFocus && _column == _Column.left && _actionId == id;

  @override
  Widget build(BuildContext context) {
    _locate();
    if (_orderSeen != _reversed) {
      _orderSeen = _reversed;
      // 顺序翻转后焦点集的展示行变了，把它滚回可见行内。
      final focus = _cell ?? _details.currentIndex;
      if (focus != null && focus >= _start && focus < _end) _keep(focus);
    }
    // 集数非空时记忆行若已不存在（如线路变单条）回网格；集数瞬态
    // 为空时不重置，保留右栏记忆等集数回来恢复。
    if (_episodes.isNotEmpty && !_availableRight.contains(_rightRow)) {
      _rightRow = _Row.grid;
    }
    _reconcileAction();
    _ensureCellValid();
    return PopScope(
      // 两段式返回：在右栏或左栏非首项先回左栏播放钮，再按
      // 退出。未 ready（onResume 为空）同样两段，不直接退出
      // （287 审计 P1）。
      canPop:
          _column == _Column.left &&
          _actionId == _ActionId.play &&
          !_statusFocus.hasFocus,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) focusPlay();
      },
      child: Actions(
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
        },
        // 显式段：详情虚拟游标管方向键，几何回退不穿透。
        child: ExplicitFocusScope(
          child: Focus(
            focusNode: _focus,
            onFocusChange: (focused) {
              if (!focused) _stopRepeat();
              setState(() {});
            },
            onKeyEvent: (_, event) => _onKey(event),
            child: ColoredBox(
              color: _background,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = Size(
                    constraints.hasBoundedWidth
                        ? constraints.maxWidth
                        : MediaQuery.sizeOf(context).width,
                    constraints.hasBoundedHeight
                        ? constraints.maxHeight
                        : MediaQuery.sizeOf(context).height,
                  );
                  final leftWidth = tvDetailLeftWidth(size.width);
                  final rightWidth =
                      size.width - _inset * 2 - leftWidth - 1 - _columnPad;
                  _syncGridMetrics(
                    tvDetailColumns(rightWidth),
                    tvDetailVisibleRows(_gridHeight(size.height)),
                  );
                  return Stack(
                    children: [
                      ..._backdrop(size, leftWidth),
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: _inset,
                            vertical: _verticalInset,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                width: leftWidth,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    right: _columnPad,
                                  ),
                                  child: _leftColumn(
                                    size.height - _verticalInset * 2,
                                  ),
                                ),
                              ),
                              const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.transparent,
                                      V3.glassCardBorder,
                                      Colors.transparent,
                                    ],
                                    stops: [0, .5, 1],
                                  ),
                                ),
                                child: SizedBox(width: 1),
                              ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    left: _columnPad,
                                  ),
                                  child: _rightColumn(),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 列数/可见行数随右栏尺寸变化时更新，并把当前集保持在可见窗内。
  void _syncGridMetrics(int columns, int visibleRows) {
    if (columns == _columns && visibleRows == _visibleRows) return;
    _columns = columns;
    _visibleRows = visibleRows;
    final focus = _cell ?? _details.currentIndex;
    if (focus != null && focus >= _start && focus < _end) {
      _keep(focus);
    } else {
      _top = _top.clamp(0, _maxTop);
    }
  }

  /// 右栏网格可用高：与 _rightColumn 的块高/间距一一对应。
  double _gridHeight(double height) {
    var used = _headerHeight + _blockGap;
    if (_seasoned) used += V3.chipRowHeightTv + _blockGap;
    if (_episodes.isNotEmpty && _lined) {
      used += V3.chipRowHeightTv + _blockGap;
    }
    if (_episodes.isNotEmpty && _ranged) {
      used += V3.chipRowHeightTv + _blockGap;
    }
    return math.max(0, height - _verticalInset * 2 - used);
  }

  List<Widget> _backdrop(Size size, double leftWidth) {
    // 虚化海报收在左栏上方，渐变向右压暗保证右栏格子可读；
    // tvDetailBlur 仍直传 PosterGlow，肉眼有效。
    final divider = ((_inset + leftWidth) / size.width).clamp(0.0, 1.0);
    final (sideStops, sideColors) = _eased(_background, [
      (0, .32),
      (divider, .48),
      (math.min(1, divider + .22), .88),
      (1, .94),
    ]);
    return [
      Positioned(
        left: -60,
        top: -60,
        width: leftWidth + 180,
        height: 440,
        child: PosterGlow(
          drama: _details.drama,
          background: _background,
          blur: widget.store.tvDetailBlur,
        ),
      ),
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(stops: sideStops, colors: sideColors),
            ),
          ),
        ),
      ),
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, .55, 1],
                colors: [
                  _background.withValues(alpha: 0),
                  _background.withValues(alpha: 0),
                  _background.withValues(alpha: .45),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  /// 左栏尺寸决策：海报 96×144、钮高 46 间距 10 为常态；高度吃紧
  /// （960×540 且七钮齐全）时先逐级缩钮高，再缩海报，简介行数随
  /// 剩余高增减，保证不溢出。极端矮屏再隐藏标签行保操作钮。
  ({
    double posterWidth,
    double posterHeight,
    double titleSize,
    double buttonHeight,
    double buttonGap,
    bool showTags,
  })
  _leftMetrics(double height, bool translating, bool hasTags) {
    final description = _details.drama.description.isNotEmpty;
    for (final showTags in [hasTags, false]) {
      final fixed =
          (showTags ? 32.0 : 0.0) + // 标签行 26 + 间距 6
          34.0 + // 片源行 28 + 间距 6
          (description ? 8.0 : 0.0) + // 简介上间距
          10.0; // 操作钮上间距
      final budget = height - fixed;
      for (final buttonHeight in [46.0, 44.0, 42.0, 40.0, 38.0]) {
        final buttonGap = buttonHeight >= 46 ? 10.0 : 8.0;
        final actionsHeight =
            _actionCount * buttonHeight + (_actionCount - 1) * buttonGap;
        final headerBudget = budget - actionsHeight;
        final posterHeight = headerBudget.clamp(96.0, 144.0);
        final titleSize = posterHeight >= 136
            ? 30.0
            : posterHeight >= 118
            ? 27.0
            : 24.0;
        // 标题 2 行 + 译名 1 行（翻译中）+ 评分/meta 行 + 间距。
        final textHeight = titleSize * 2.4 + (translating ? 21.0 : 0.0) + 34.0;
        if (math.max(posterHeight, textHeight) <= headerBudget + 0.5) {
          return (
            posterWidth: posterHeight * 2 / 3,
            posterHeight: posterHeight,
            titleSize: titleSize,
            buttonHeight: buttonHeight,
            buttonGap: buttonGap,
            showTags: showTags,
          );
        }
      }
      if (!hasTags) break;
    }
    // 低于验收下限的极端矮屏：钮高 38、海报按剩余高缩，简介 0 行。
    final actionsHeight = _actionCount * 38.0 + (_actionCount - 1) * 8.0;
    final posterHeight = (height - 44 - actionsHeight).clamp(72.0, 144.0);
    return (
      posterWidth: posterHeight * 2 / 3,
      posterHeight: posterHeight,
      titleSize: 24.0,
      buttonHeight: 38.0,
      buttonGap: 8.0,
      showTags: false,
    );
  }

  Widget _leftColumn(double height) {
    final drama = _details.drama;
    final tags = drama.displayTags
        .where((tag) => tag != drama.category)
        .toList();
    return ValueListenableBuilder(
      valueListenable: contentTranslation.active,
      builder: (_, translating, _) {
        final metrics = _leftMetrics(height, translating, tags.isNotEmpty);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _leftHeader(metrics),
            if (metrics.showTags) ...[const SizedBox(height: 6), _tagRow(tags)],
            const SizedBox(height: 6),
            _sourceRow(),
            if (drama.description.isNotEmpty) const SizedBox(height: 8),
            Expanded(child: _description()),
            const SizedBox(height: 10),
            _actions(metrics),
          ],
        );
      },
    );
  }

  Widget _leftHeader(
    ({
      double posterWidth,
      double posterHeight,
      double titleSize,
      double buttonHeight,
      double buttonGap,
      bool showTags,
    })
    metrics,
  ) {
    final drama = _details.drama;
    final count = _episodes.isNotEmpty
        ? _episodes.length
        : drama.displayEpisodes;
    final year = _yearPattern.stringMatch(drama.onlineDate);
    // 参考图「2024 · 内地 · 都市 剧情」：数据层没有地区字段，
    // 用真实的年份 / 题材(category) / 状态集数，不硬造地区。
    final meta = [
      ?year,
      if (drama.category.isNotEmpty) drama.category,
      if (count > 0)
        episodeCountLabel(count, ongoing: drama.releaseStatus == 'ongoing'),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
      // 站源名只在下方「片源」胶囊显示，元信息行不再重复。
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(V3.radiusPoster),
            boxShadow: const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 30,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: SizedBox(
            width: metrics.posterWidth,
            height: metrics.posterHeight,
            child: DramaCover(
              drama: drama,
              radius: V3.radiusPoster,
              details: false,
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: _text(
                  metrics.titleSize,
                  metrics.titleSize * 1.2,
                  Colors.white,
                  FontWeight.w700,
                ).copyWith(letterSpacing: 0.6),
              ),
              TranslatedText(
                drama.title,
                maxLines: 1,
                style: _text(15, 21, V3.textSecondary),
              ),
              const SizedBox(height: 4),
              Row(
                spacing: 10,
                children: [
                  if (drama.score.isNotEmpty) _scoreBadge(drama.score),
                  if (meta.isNotEmpty)
                    Flexible(
                      child: Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _text(15, 21, V3.textTertiary),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tagRow(List<String> tags) => SizedBox(
    height: 26,
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      clipBehavior: Clip.hardEdge,
      children: [
        for (final tag in tags.take(12))
          DecoratedBox(
            decoration: BoxDecoration(
              color: V3.glassCard,
              border: Border.all(color: V3.glassCardBorder),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3),
              child: TranslatedText(
                tag,
                builder: (translation) => Text(
                  '$tag · $translation',
                  maxLines: 1,
                  style: _text(14, 19, V3.textSecondary),
                ),
                placeholder: Text(
                  tag,
                  maxLines: 1,
                  style: _text(14, 19, V3.textSecondary),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  /// 简介按可用高算行数，超长省略；全文走左栏简介钮弹窗，
  /// 不新增左栏滚动焦点段。翻译中首行原文、其余译文。
  Widget _description() {
    final description = _details.drama.description;
    if (description.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final lines = (constraints.maxHeight / 25).floor().clamp(0, 12);
        if (lines <= 0) return const SizedBox.shrink();
        final style = _text(16, 25, V3.textSecondary);
        return Align(
          alignment: Alignment.topLeft,
          child: TranslatedText(
            description,
            builder: (translation) => lines >= 2
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                      Text(
                        translation,
                        maxLines: lines - 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                    ],
                  )
                : Text(
                    description,
                    maxLines: lines,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
            placeholder: Text(
              description,
              maxLines: lines,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        );
      },
    );
  }

  Widget _scoreBadge(String score) => Semantics(
    label: tr('评分 {0}', [score]),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: V3.glassCard,
        border: Border.all(color: V3.glassCardBorder),
        borderRadius: const BorderRadius.all(Radius.circular(999)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            const Icon(Icons.star_rounded, size: 16, color: V3.rating),
            Text(score, style: _text(16, 22, Colors.white, FontWeight.w700)),
          ],
        ),
      ),
    ),
  );

  // 片源名展示（单选项无动作，不占遥控焦点）；多线路时右栏选集区
  // 有真实线路 chips 可切换。清晰度要进播放器拿到播放计划后才有，
  // 播放页选集面板底部已接真实清晰度，详情页不造假。
  Widget _sourceRow() => SizedBox(
    height: 28,
    child: Row(
      spacing: 12,
      children: [
        Text(tr('片源'), style: _text(15, 22, V3.textTertiary)),
        Flexible(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: V3.pillWhite,
              borderRadius: BorderRadius.all(Radius.circular(999)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                SourceSite.byId(_details.drama.source).name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _text(15, 20, V3.onPillWhite, FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  List<(_ActionId, IconData, String, FontWeight, bool, VoidCallback)>
  get _actionItems {
    final watch = _details.watch;
    final episode = _episodes.isEmpty
        ? null
        : _episodes[_details.resumeIndex].number;
    final play = episode == null
        ? tr('播放')
        : watch != null
        ? tr('继续播放 第 {0} 集', [episode])
        : tr('立即播放');
    final followed = widget.store.isFavorite(_details.drama.id);
    return [
      (
        _ActionId.play,
        Icons.play_arrow_rounded,
        play,
        FontWeight.w700,
        true,
        () {
          final onResume = widget.onResume;
          if (onResume != null) {
            onResume();
          } else if (_focusStatus()) {
            // 未 ready 时播放钮不是死钮：有重试钮就把焦点
            // 交过去，无重试（下架）停在左栏可见焦点环。
            setState(() => _column = _Column.right);
          }
        },
      ),
      (
        _ActionId.follow,
        followed ? Icons.check_rounded : Icons.add_rounded,
        followed ? tr('已追剧') : tr('加入追剧'),
        FontWeight.w500,
        false,
        _toggleFollow,
      ),
      if (_updateInfo.hasUpdates)
        (
          _ActionId.update,
          Icons.done_all_rounded,
          _updateInfo.label,
          FontWeight.w500,
          false,
          () => unawaited(
            widget.store
                .markUpdatesReadBatch(_updateInfo.ids)
                .catchError((Object _) {}),
          ),
        ),
      if (widget.onOtherFollows case final onOtherFollows?)
        (
          _ActionId.other,
          Icons.group_add_outlined,
          tr('为其他用户追剧'),
          FontWeight.w500,
          false,
          onOtherFollows,
        ),
      if (widget.onReviews case final onReviews?)
        (
          _ActionId.reviews,
          Icons.mode_comment_outlined,
          tr('剧评'),
          FontWeight.w500,
          false,
          onReviews,
        ),
      if (widget.onDownload != null ||
          widget.onSwitchSource != null ||
          widget.onRelated != null)
        (
          _ActionId.more,
          Icons.more_horiz_rounded,
          tr('更多功能'),
          FontWeight.w500,
          false,
          _showMoreMenu,
        ),
      if (_details.drama.description.isNotEmpty)
        (
          _ActionId.description,
          Icons.notes_rounded,
          tr('简介'),
          FontWeight.w500,
          false,
          widget.onDescription,
        ),
    ];
  }

  /// 操作钮竖排全宽钉左栏底：立即/继续播放→追剧→更新已读→
  /// 为其他用户追剧→剧评→更多功能→简介，条件项不出现时其余上移补位。
  Widget _actions(
    ({
      double posterWidth,
      double posterHeight,
      double titleSize,
      double buttonHeight,
      double buttonGap,
      bool showTags,
    })
    metrics,
  ) {
    final buttons = _actionItems;
    return Column(
      spacing: metrics.buttonGap,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, (id, icon, label, weight, primary, _))
            in buttons.indexed)
          Builder(
            builder: (context) {
              final focused = _actionFocused(id);
              final color = primary ? V3.onPillWhite : V3.textPrimary;
              return _Surface(
                focused: focused,
                scale: 1.06,
                expand: true,
                color: primary ? V3.pillWhite : V3.glassCard,
                focusBorder: primary ? V3.onPillWhite : Colors.white,
                radius: metrics.buttonHeight / 2,
                height: metrics.buttonHeight,
                padding: 16,
                onTap: () => _tapAction(index),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Icon(icon, size: 19, color: color),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _text(16, 22, color, weight),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _rightColumn() => Column(
    spacing: _blockGap,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _episodesHeader(),
      if (_seasoned) _seasonTabs(),
      if (_episodes.isEmpty)
        Expanded(child: _status())
      else ...[
        if (_lined) _lineTabs(),
        if (_ranged) _rangeTabs(),
        Expanded(child: _grid()),
      ],
    ],
  );

  /// 空集 status 占右栏网格位，左栏照常可用；重试钮左键回左栏，
  /// 上键回季行（无季行回左栏）。
  Widget _status() => Theme(
    data: Theme.of(context).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Theme.of(context).colorScheme.primary,
        brightness: Brightness.dark,
      ),
    ),
    child: Focus(
      focusNode: _statusFocus,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        _navigated = true;
        switch (event.logicalKey) {
          case LogicalKeyboardKey.arrowLeft:
            _move(() => _column = _Column.left);
          case LogicalKeyboardKey.arrowUp:
            if (_seasoned) {
              _move(() {
                _column = _Column.right;
                _enter(_Row.seasons);
              });
            } else {
              _move(() => _column = _Column.left);
            }
          default:
            return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      // 空集且游标在右栏（换季瞬态/记忆行）时给 status 区
      // 可见落点环，不丢记忆也不出现无环状态；焦点真在
      // 重试钮上时重试钮自带环，这里不叠。
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border:
              _column == _Column.right &&
                  _focus.hasPrimaryFocus &&
                  !_statusFocus.hasFocus
              ? Border.all(color: Colors.white, width: 2)
              : null,
        ),
        child: widget.status,
      ),
    ),
  );

  Widget _episodesHeader() {
    final count = _episodes.length;
    return SizedBox(
      height: _headerHeight,
      child: Row(
        spacing: 14,
        children: [
          Text(tr('选集'), style: _text(25, 28, Colors.white, FontWeight.w800)),
          if (count > 0)
            Text(
              episodeCountLabel(
                count,
                ongoing: _details.drama.releaseStatus == 'ongoing',
              ),
              style: _text(15, 22, V3.textTertiary),
            ),
          const Spacer(),
          if (count > 1)
            EpisodeOrderToggle(
              dark: true,
              focused: _focused(_Row.order),
              focusable: false,
              onTap: () => _tap(_Row.order, 0),
            ),
          if (count > _columns * _visibleRows)
            Flexible(
              child: Text(
                tr('方向键查看更多 ›'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _text(14, 20, V3.textTertiary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tabStrip({
    required double height,
    required double spacing,
    required List<Widget> children,
    double trail = 12,
  }) => ClipRect(
    clipper: const _BleedClip(),
    child: SizedBox(
      height: height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.only(right: trail),
        child: Row(spacing: spacing, children: children),
      ),
    ),
  );

  Widget _seasonTabs() {
    final focusedRow = _focused(_Row.seasons);
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        stops: [0, .86, 1],
        colors: [Colors.white, Colors.white, Colors.transparent],
      ).createShader(bounds),
      child: _tabStrip(
        height: V3.chipRowHeightTv,
        spacing: V3.chipGapTv,
        children: [
          for (final (index, season) in _details.seasons.indexed)
            Builder(
              key: _key(_seasonKeys, index),
              builder: (context) {
                final focused = focusedRow && _seasonIndex == index;
                final selected = season.drama.id == _details.drama.id;
                return _Surface(
                  focused: focused,
                  scale: 1.06,
                  color: selected ? V3.pillWhite : V3.glassCard,
                  focusBorder: selected ? V3.onPillWhite : Colors.white,
                  radius: 999,
                  height: V3.chipHeightTv,
                  padding: V3.chipPaddingHTv,
                  onTap: () => _tap(_Row.seasons, index),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 3,
                    children: [
                      Text(
                        season.label,
                        style: _text(
                          V3.fontChipTv,
                          18,
                          selected
                              ? V3.onPillWhite
                              : Colors.white.withValues(alpha: .75),
                          selected ? FontWeight.w600 : FontWeight.w600,
                        ),
                      ),
                      Container(
                        width: 16,
                        height: 3,
                        decoration: BoxDecoration(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _lineTabs() {
    final focusedRow = _focused(_Row.lines);
    return _tabStrip(
      height: V3.chipRowHeightTv,
      spacing: V3.chipGapTv,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Text(tr('线路'), style: _text(14, 34, V3.textTertiary)),
        ),
        for (final (index, line) in _details.playLines.indexed)
          Builder(
            key: _key(_lineKeys, index),
            builder: (context) {
              final focused = focusedRow && _lineIndex == index;
              final selected = line.id == _details.lineId;
              return _Surface(
                focused: focused,
                scale: 1.06,
                color: selected ? V3.pillWhite : V3.glassCard,
                focusBorder: selected ? V3.onPillWhite : Colors.white,
                radius: 999,
                height: V3.chipHeightTv,
                padding: V3.chipPaddingHTv,
                onTap: () => _tap(_Row.lines, index),
                child: Text(
                  line.name,
                  style: _text(
                    V3.fontChipTv,
                    18,
                    selected
                        ? V3.onPillWhite
                        : Colors.white.withValues(alpha: .75),
                    selected ? FontWeight.w600 : FontWeight.w600,
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _rangeTabs() {
    final focusedRow = _focused(_Row.ranges);
    final first = _indexAt(_top * _columns);
    final last = _indexAt(
      math.min((_top + _visibleRows) * _columns, _end - _start) - 1,
    );
    final hint = _text(12, 16, V3.textTertiary);
    Widget arrow(String glyph, bool active) => Opacity(
      opacity: active ? 1 : .25,
      child: Text(glyph, style: hint.copyWith(fontSize: 10)),
    );
    return Row(
      children: [
        Expanded(
          child: _tabStrip(
            height: V3.chipRowHeightTv,
            spacing: V3.chipGapTv,
            trail: 12,
            children: [
              for (var position = 0; position < _rangeCount; position++)
                Builder(
                  key: _key(
                    _rangeKeys,
                    episodeGroupAtDisplayPosition(
                      _episodes.length,
                      position,
                      _reversed,
                    ),
                  ),
                  builder: (context) {
                    final range = episodeGroupAtDisplayPosition(
                      _episodes.length,
                      position,
                      _reversed,
                    );
                    final focused = focusedRow && _range == range;
                    final selected = _range == range;
                    return _Surface(
                      focused: focused,
                      scale: 1.06,
                      color: selected ? V3.pillWhite : V3.glassCard,
                      focusBorder: selected ? V3.onPillWhite : Colors.white,
                      radius: 999,
                      height: V3.chipHeightTv,
                      padding: V3.chipPaddingHTv,
                      onTap: () => _tap(_Row.ranges, range),
                      child: Text(
                        episodeGroupLabelOrdered(_episodes, range, _reversed),
                        style: _text(
                          V3.fontChipTv,
                          18,
                          selected
                              ? V3.onPillWhite
                              : Colors.white.withValues(alpha: .75),
                          selected ? FontWeight.w600 : FontWeight.w600,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        Row(
          spacing: 4,
          children: [
            arrow('▲', _top > 0),
            Text(
              '${_episodes[first].number}-${_episodes[last].number}',
              style: hint,
            ),
            arrow('▼', _top < _maxTop),
          ],
        ),
      ],
    );
  }

  double _rowOpacity(double position) {
    if (position < 0) return (1 + position).clamp(0, 1);
    if (position <= _visibleRows - 1) return 1;
    if (position <= _visibleRows) {
      return 1 - .7 * (position - (_visibleRows - 1));
    }
    return (.3 * (_visibleRows + 1 - position)).clamp(0, 1);
  }

  Widget _grid() {
    final current = _details.currentIndex;
    final focusedRow = _focused(_Row.grid);
    return ClipRect(
      clipper: const _BleedClip(),
      child: TweenAnimationBuilder<double>(
        key: ValueKey((_details.drama.id, _range)),
        tween: Tween(end: _top.toDouble()),
        duration: _motionDuration,
        curve: Curves.easeOut,
        builder: (context, offset, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (
              var row = math.max(0, offset.floor() - 1);
              row < math.min(_rows, offset.ceil() + _visibleRows + 2);
              row++
            )
              Positioned(
                left: 0,
                right: 0,
                top: (row - offset) * _rowExtent,
                height: _cellHeight,
                child: Opacity(
                  opacity: _rowOpacity(row - offset),
                  child: Row(
                    spacing: _columnGap,
                    children: [
                      for (var column = 0; column < _columns; column++)
                        Expanded(
                          child: switch (row * _columns + column) {
                            final offset when offset < _end - _start =>
                              _EpisodeTile(
                                episode: _episodes[_indexAt(offset)],
                                focused:
                                    focusedRow && _cell == _indexAt(offset),
                                current: _indexAt(offset) == current,
                                watched:
                                    current != null &&
                                    _indexAt(offset) < current,
                                onTap: () => _tap(_Row.grid, _indexAt(offset)),
                              ),
                            _ => const SizedBox.shrink(),
                          },
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BleedClip extends CustomClipper<Rect> {
  const _BleedClip();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-12, -8, size.width + 12, size.height + 8);

  @override
  bool shouldReclip(_BleedClip oldClipper) => false;
}

class _Surface extends StatelessWidget {
  const _Surface({
    required this.focused,
    required this.scale,
    required this.color,
    required this.radius,
    required this.height,
    required this.onTap,
    required this.child,
    this.padding = 0,
    this.focusBorder,
    this.expand = false,
  });
  final bool focused;
  final double scale;
  final Color color;
  final Color? focusBorder;
  final double radius;
  final double height;
  final double padding;
  final bool expand;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedScale(
      scale: focused ? scale : 1,
      duration: _focusDuration,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(radius),
          border: focused
              ? Border.all(color: focusBorder ?? _accent, width: 2)
              : null,
          boxShadow: focused ? _focusShadow : null,
        ),
        child: SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Center(widthFactor: expand ? null : 1, child: child),
          ),
        ),
      ),
    ),
  );
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    required this.focused,
    required this.current,
    required this.watched,
    required this.onTap,
  });
  final Episode episode;
  final bool focused;
  final bool current;
  final bool watched;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Surface(
    focused: focused,
    scale: 1.1,
    color: current ? V3.pillWhite : V3.glassCard,
    focusBorder: current ? V3.onPillWhite : Colors.white,
    radius: 14,
    height: _cellHeight,
    onTap: onTap,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              if (current)
                const Icon(
                  Icons.play_arrow_rounded,
                  size: 18,
                  color: V3.onPillWhite,
                ),
              Text(
                '${episode.number}',
                style: _text(
                  17,
                  22,
                  current
                      ? V3.onPillWhite
                      : watched
                      ? V3.textTertiary
                      : V3.textPrimary,
                  current ? FontWeight.w600 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (episode.vip)
          Positioned(
            top: 4,
            left: 6,
            child: Text(
              'VIP',
              style: _text(9, 12, _scoreColor, FontWeight.w800),
            ),
          ),
      ],
    ),
  );
}
