import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
const _columns = 10;
const _cellHeight = 46.0;
const _rowGap = 10.0;
const _columnGap = 8.0;
const _rowExtent = _cellHeight + _rowGap;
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

enum _Row { actions, seasons, order, lines, ranges, grid }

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

  @override
  State<TelevisionDetail> createState() => TelevisionDetailState();
}

class TelevisionDetailState extends State<TelevisionDetail> {
  final _focus = FocusNode();
  final _statusFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  final _seasonKeys = <GlobalKey>[];
  final _rangeKeys = <GlobalKey>[];
  final _lineKeys = <GlobalKey>[];
  _Row _row = _Row.actions;
  int _action = 0;
  int? _season;
  int? _line;
  int _range = 0;
  int _top = 0;
  int? _cell;
  Object? _located;
  bool _orderSeen = EpisodeOrder.reversed.value;
  Timer? _repeat;
  LogicalKeyboardKey? _held;

  DramaDetails get _details => widget.details;
  List<Episode> get _episodes => _details.episodes;
  bool get _seasoned => _details.seasons.length > 1;
  bool get _lined => _details.playLines.length > 1;
  int get _lineIndex =>
      _line ??
      math.max(
        0,
        _details.playLines.indexWhere((line) => line.id == _details.lineId),
      );
  bool get _ranged => _episodes.length > episodeGroupSize;

  int get _rangeSize => episodeGroupSize;

  int get _rangeCount => (_episodes.length / _rangeSize).ceil();
  int get _start => _range * _rangeSize;
  int get _end => math.min(_start + _rangeSize, _episodes.length);
  int get _rows => ((_end - _start) / _columns).ceil();
  int get _maxTop => math.max(0, _rows - 2);
  UpdateReadInfo get _updateInfo => updateReadInfo(
    widget.store,
    dramaId: _details.drama.id,
    seasonIds: [for (final season in _details.seasons) season.drama.id],
  );

  int get _actionCount =>
      2 +
      (_updateInfo.hasUpdates ? 1 : 0) +
      (widget.onOtherFollows == null ? 0 : 1) +
      (_details.drama.description.isEmpty ? 0 : 1);

  int get _seasonIndex =>
      _season ??
      math.max(
        0,
        _details.seasons.indexWhere(
          (season) => season.drama.id == _details.drama.id,
        ),
      );

  List<_Row> get _available => [
    _Row.actions,
    if (_seasoned) _Row.seasons,
    if (_episodes.length > 1) _Row.order,
    if (_lined) _Row.lines,
    if (_ranged) _Row.ranges,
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
    // 初始焦点落在「立即播放」；调用方 focusPlay/focusEpisode 的
    // post-frame 回调注册更晚，会覆盖这里的默认落点。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _episodes.isNotEmpty && !_focus.hasPrimaryFocus) {
        _focus.requestFocus();
      }
    });
    // 续播到远组时分组胶囊先滚入可见，不等第一次方向键。
    _reveal();
  }

  @override
  void didUpdateWidget(TelevisionDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 加载中焦点在 status 区（重试等），集数到达后把焦点收回详情主体，
    // 否则 status 卸载后方向键无人接收。
    if (oldWidget.details.episodes.isEmpty && _episodes.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_focus.hasPrimaryFocus) _focus.requestFocus();
      });
      _reveal();
    }
  }

  @override
  void dispose() {
    _stopRepeat();
    _focus.dispose();
    _statusFocus.dispose();
    super.dispose();
  }

  void focusPlay() => _move(() {
    _row = _Row.actions;
    _action = 0;
  });

  void focusEpisode(int index) {
    _locate();
    if (index < 0 || index >= _episodes.length) return;
    _move(() {
      _row = _Row.grid;
      _show(index);
      _cell = index;
    });
  }

  void _locate() {
    final key = (_details.drama.id, _episodes.length);
    if (key == _located) return;
    _located = key;
    _cell = null;
    _season = null;
    _show(_details.currentIndex ?? 0);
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
                : row > _top + 1
                ? row - 1
                : _top)
            .clamp(0, _maxTop);
  }

  bool _visible(int index) {
    if (index < _start || index >= _end) return false;
    final row = _offsetOf(index) ~/ _columns;
    return row == _top || row == _top + 1;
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
  }

  KeyEventResult _onKey(KeyEvent event) {
    final key = event.logicalKey;
    if (!_arrows.contains(key) || !_focus.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (key == _held) _stopRepeat();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return key == _held ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    _stopRepeat();
    if (!_step(key)) return KeyEventResult.ignored;
    _held = key;
    _repeat = Timer(
      const Duration(milliseconds: 400),
      () => _accelerate(key, 0),
    );
    return KeyEventResult.handled;
  }

  void _accelerate(LogicalKeyboardKey key, int count) {
    if (!mounted || !_focus.hasPrimaryFocus || !_step(key)) {
      _stopRepeat();
      return;
    }
    _repeat = Timer(
      Duration(milliseconds: math.max(50, 150 - count * 10)),
      () => _accelerate(key, count + 1),
    );
  }

  bool _step(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final down = key == LogicalKeyboardKey.arrowDown;
      if (_row != _Row.grid || !_gridStep(down ? _columns : -_columns)) {
        final rows = _available;
        final next = rows.indexOf(_row) + (down ? 1 : -1);
        if (next >= rows.length) {
          if (_episodes.isEmpty) {
            _statusFocus.descendants
                .where((node) => node.canRequestFocus && !node.skipTraversal)
                .firstOrNull
                ?.requestFocus();
          }
          return true;
        }
        if (next < 0) return true;
        _enter(rows[next]);
      }
    } else {
      _sideStep(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
    }
    _move(() {});
    return true;
  }

  bool _gridStep(int delta) {
    // delta 是展示行距（±列数）：倒序时展示下一行是更小的集号，
    // 全部在展示偏移空间里走，最后映射回绝对下标。
    final offset = _offsetOf(_cell!);
    final row = offset ~/ _columns;
    final size = _end - _start;
    if (delta < 0) {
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

  void _sideStep(int delta) {
    switch (_row) {
      case _Row.actions:
        _action = (_action + delta).clamp(0, _actionCount - 1);
      case _Row.seasons:
        _season = (_seasonIndex + delta).clamp(0, _details.seasons.length - 1);
      case _Row.lines:
        _line = (_lineIndex + delta).clamp(0, _details.playLines.length - 1);
      case _Row.order:
        break;
      case _Row.ranges:
        // 左右键按展示顺序走：倒序时右键去绝对组号更小的组。
        final range = (_range + (_reversed ? -delta : delta)).clamp(
          0,
          _rangeCount - 1,
        );
        if (range != _range) {
          _range = range;
          _top = 0;
        }
      case _Row.grid:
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

  void _enter(_Row row) {
    _row = row;
    if (row != _Row.grid) return;
    final current = _details.currentIndex;
    _cell = [_cell, current].firstWhere(
      (cell) => cell != null && _visible(cell),
      orElse: () => _indexAt(_top * _columns),
    );
  }

  void _activate() {
    switch (_row) {
      case _Row.actions:
        _actionItems[_action].$6();
      case _Row.seasons:
        widget.onSeason(_details.seasons[_seasonIndex]);
      case _Row.lines:
        widget.onLine(_details.playLines[_lineIndex].id);
      case _Row.order:
        EpisodeOrder.toggle();
      case _Row.ranges:
        _move(() => _enter(_Row.grid));
      case _Row.grid:
        widget.onEpisode(_cell!);
    }
  }

  void _tap(_Row row, int index) {
    _move(() {
      _row = row;
      switch (row) {
        case _Row.actions:
          _action = index;
        case _Row.seasons:
          _season = index;
        case _Row.lines:
          _line = index;
        case _Row.order:
          break;
        case _Row.ranges:
          _range = index;
          _top = 0;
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
        duration: _focusDuration,
      );
    }
  });

  GlobalKey _key(List<GlobalKey> keys, int index) {
    while (keys.length <= index) {
      keys.add(GlobalKey());
    }
    return keys[index];
  }

  bool _focused(_Row row) => _focus.hasPrimaryFocus && _row == row;

  @override
  Widget build(BuildContext context) {
    _locate();
    if (_orderSeen != _reversed) {
      _orderSeen = _reversed;
      // 顺序翻转后焦点集的展示行变了，把它滚回可见两行内。
      final focus = _cell ?? _details.currentIndex;
      if (focus != null && focus >= _start && focus < _end) _keep(focus);
    }
    if (!_available.contains(_row)) _row = _Row.actions;
    _action = _action.clamp(0, _actionCount - 1);
    return PopScope(
      canPop: widget.onResume == null || (_row == _Row.actions && _action == 0),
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
        child: Focus(
          focusNode: _focus,
          onFocusChange: (focused) {
            if (!focused) _stopRepeat();
            setState(() {});
          },
          onKeyEvent: (_, event) => _onKey(event),
          child: ColoredBox(
            color: _background,
            child: Stack(
              children: [
                ..._backdrop(),
                Positioned.fill(
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(top: 28),
                    child: _content(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _backdrop() {
    final (sideStops, sideColors) = _eased(_background, const [
      (0, 1),
      (.3, 1),
      (.62, .72),
      (1, .5),
    ]);
    final (bottomStops, bottomColors) = _eased(_background, const [
      (0, 1),
      (.55, 1),
      (1, 0),
    ]);
    return [
      Positioned(
        right: -40,
        top: -40,
        width: 640,
        height: 460,
        child: PosterGlow(drama: _details.drama, background: _background),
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
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 300,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                stops: bottomStops,
                colors: bottomColors,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _content() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: _inset),
        child: ValueListenableBuilder(
          valueListenable: contentTranslation.active,
          builder: (_, translating, _) =>
              SizedBox(height: translating ? 304 : 248, child: _header()),
        ),
      ),
      if (_seasoned)
        Padding(padding: const EdgeInsets.only(top: 16), child: _seasonTabs()),
      if (_episodes.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 24, _inset, 0),
          child: SizedBox(
            height: 220,
            child: Theme(
              data: Theme.of(context).copyWith(
                colorScheme: ColorScheme.fromSeed(
                  seedColor: Theme.of(context).colorScheme.primary,
                  brightness: Brightness.dark,
                ),
              ),
              child: Focus(
                focusNode: _statusFocus,
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent ||
                      event.logicalKey != LogicalKeyboardKey.arrowUp) {
                    return KeyEventResult.ignored;
                  }
                  _move(() => _row = _available.last);
                  return KeyEventResult.handled;
                },
                child: widget.status,
              ),
            ),
          ),
        )
      else ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 14, _inset, 0),
          child: _episodesHeader(),
        ),
        if (_lined)
          Padding(padding: const EdgeInsets.only(top: 6), child: _lineTabs()),
        if (_ranged)
          Padding(padding: const EdgeInsets.only(top: 6), child: _rangeTabs()),
        Padding(
          padding: const EdgeInsets.fromLTRB(_inset, 8, _inset, 0),
          child: _grid(),
        ),
      ],
    ],
  );

  Widget _episodesHeader() {
    final count = _episodes.length;
    return Row(
      spacing: 14,
      children: [
        Text(tr('选集'), style: _text(25, 28, Colors.white, FontWeight.w800)),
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
        if (count > _columns * 2)
          Text(tr('方向键查看更多 ›'), style: _text(14, 20, V3.textTertiary)),
      ],
    );
  }

  Widget _header() {
    final drama = _details.drama;
    final count = _episodes.isNotEmpty
        ? _episodes.length
        : drama.displayEpisodes;
    final year = _yearPattern.stringMatch(drama.onlineDate);
    // 参考图「2024 · 内地 · 都市 剧情」：数据层没有地区字段，
    // 用真实的年份 / 题材(category) / 状态集数，不硬造地区。
    final meta = [
      if (year != null) year,
      if (drama.category.isNotEmpty) drama.category,
      if (count > 0)
        episodeCountLabel(count, ongoing: drama.releaseStatus == 'ongoing'),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
      // 站源名只在下方「片源」胶囊显示，元信息行不再重复。
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 26,
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: DecoratedBox(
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
              width: 144,
              height: 216,
              child: DramaCover(
                drama: drama,
                radius: V3.radiusPoster,
                details: false,
              ),
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: 14,
                children: [
                  Flexible(
                    child: Text(
                      drama.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _text(
                        38,
                        44,
                        Colors.white,
                        FontWeight.w700,
                      ).copyWith(letterSpacing: 0.6),
                    ),
                  ),
                  if (drama.score.isNotEmpty) _scoreBadge(drama.score),
                ],
              ),
              TranslatedText(
                drama.title,
                maxLines: 1,
                style: _text(17, 24, V3.textSecondary),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _text(17, 24, V3.textTertiary),
                ),
              ],
              if (drama.displayTags.any((tag) => tag != drama.category)) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 28,
                  child: Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    clipBehavior: Clip.hardEdge,
                    children: [
                      for (final tag
                          in drama.displayTags
                              .where((tag) => tag != drama.category)
                              .take(12))
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: V3.glassCard,
                            border: Border.all(color: V3.glassCardBorder),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            child: TranslatedText(
                              tag,
                              builder: (translation) => Text(
                                '$tag · $translation',
                                style: _text(15, 20, V3.textSecondary),
                              ),
                              placeholder: Text(
                                tag,
                                style: _text(15, 20, V3.textSecondary),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 660),
                  child: TranslatedText(
                    drama.description,
                    builder: (translation) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          drama.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _text(17, 25, V3.textSecondary),
                        ),
                        Text(
                          translation,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _text(17, 25, V3.textSecondary),
                        ),
                      ],
                    ),
                    placeholder: Text(
                      drama.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _text(17, 25, V3.textSecondary),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              _sourceRow(),
              const Spacer(),
              _actions(),
            ],
          ),
        ),
      ],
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

  // 片源名展示（单选项无动作，不占遥控焦点）；多线路时下方选集区
  // 有真实线路 chips 可切换。清晰度要进播放器拿到播放计划后才有，
  // 播放页选集面板底部已接真实清晰度，详情页不造假。
  Widget _sourceRow() => Row(
    spacing: 12,
    children: [
      Text(tr('片源'), style: _text(15, 22, V3.textTertiary)),
      DecoratedBox(
        decoration: const BoxDecoration(
          color: V3.pillWhite,
          borderRadius: BorderRadius.all(Radius.circular(999)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
          child: Text(
            SourceSite.byId(_details.drama.source).name,
            style: _text(15, 20, V3.onPillWhite, FontWeight.w700),
          ),
        ),
      ),
    ],
  );

  List<(IconData, String, FontWeight, double, bool, VoidCallback)>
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
        Icons.play_arrow_rounded,
        play,
        FontWeight.w700,
        26.0,
        true,
        () => widget.onResume?.call(),
      ),
      (
        followed ? Icons.check_rounded : Icons.add_rounded,
        followed ? tr('已追剧') : tr('加入追剧'),
        FontWeight.w500,
        22.0,
        false,
        _toggleFollow,
      ),
      if (_updateInfo.hasUpdates)
        (
          Icons.done_all_rounded,
          _updateInfo.label,
          FontWeight.w500,
          20.0,
          false,
          () => unawaited(
            widget.store
                .markUpdatesReadBatch(_updateInfo.ids)
                .catchError((Object _) {}),
          ),
        ),
      if (widget.onOtherFollows case final onOtherFollows?)
        (
          Icons.group_add_outlined,
          tr('为其他用户追剧'),
          FontWeight.w500,
          20.0,
          false,
          onOtherFollows,
        ),
      if (widget.onReviews case final onReviews?)
        (
          Icons.mode_comment_outlined,
          tr('剧评'),
          FontWeight.w500,
          20.0,
          false,
          onReviews,
        ),
      if (_details.drama.description.isNotEmpty)
        (
          Icons.notes_rounded,
          tr('简介'),
          FontWeight.w500,
          20.0,
          false,
          widget.onDescription,
        ),
    ];
  }

  Widget _actions() {
    final buttons = _actionItems;
    return Row(
      spacing: 12,
      children: [
        for (final (index, (icon, label, weight, padding, primary, _))
            in buttons.indexed)
          Builder(
            builder: (context) {
              final focused = _focused(_Row.actions) && _action == index;
              final color = primary ? V3.onPillWhite : V3.textPrimary;
              return _Surface(
                focused: focused,
                scale: 1.06,
                color: primary ? V3.pillWhite : V3.glassCard,
                focusBorder: primary ? V3.onPillWhite : Colors.white,
                radius: 23,
                height: 46,
                padding: padding,
                onTap: () => _tap(_Row.actions, index),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Icon(icon, size: 19, color: color),
                    Text(label, style: _text(16, 22, color, weight)),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _tabStrip({
    required double height,
    required double lead,
    required double spacing,
    required List<Widget> children,
    double trail = _inset,
  }) => ClipRect(
    clipper: const _BleedClip(),
    child: SizedBox(
      height: height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.only(left: lead, right: trail),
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
        lead: _inset - 12,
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
      lead: _inset - 10,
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
      math.min((_top + 2) * _columns, _end - _start) - 1,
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
            lead: _inset - 10,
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
        Padding(
          padding: const EdgeInsets.only(right: _inset),
          child: Row(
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
        ),
      ],
    );
  }

  double _rowOpacity(double position) {
    if (position < 0) return (1 + position).clamp(0, 1);
    if (position <= 1) return 1;
    if (position <= 2) return 1 - .7 * (position - 1);
    return (.3 * (3 - position)).clamp(0, 1);
  }

  Widget _grid() {
    final current = _details.currentIndex;
    final focusedRow = _focused(_Row.grid);
    return SizedBox(
      height: _cellHeight * 3 + _rowGap * 2,
      child: TweenAnimationBuilder<double>(
        key: ValueKey((_details.drama.id, _range)),
        tween: Tween(end: _top.toDouble()),
        duration: _focusDuration,
        curve: Curves.easeOut,
        builder: (context, offset, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (
              var row = math.max(0, offset.floor() - 1);
              row < math.min(_rows, offset.ceil() + 4);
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
                                onTap: () =>
                                    _tap(_Row.grid, _indexAt(offset)),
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
      Rect.fromLTRB(0, -40, size.width, size.height + 40);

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
  });
  final bool focused;
  final double scale;
  final Color color;
  final Color? focusBorder;
  final double radius;
  final double height;
  final double padding;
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
            child: Center(widthFactor: 1, child: child),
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
