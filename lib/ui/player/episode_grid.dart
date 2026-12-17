import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import 'chip_reveal.dart';
import 'episode_order.dart';

const _cellHeight = 48.0;
const _cellGap = 8.0;
const _listTop = 14.0;

class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.current,
    required this.selecting,
    required this.selected,
    required this.onSelectionChanged,
    required this.onPick,
    this.touch = false,
    this.header,
    this.downloaded = const {},
    this.downloading = const {},
    this.minCellWidth,
    this.inset = 16,
    this.cellHeight = _cellHeight,
    this.cellGap = _cellGap,
  });
  final List<Episode> episodes;
  final int current;
  final bool selecting;
  final Set<int> selected;
  final VoidCallback onSelectionChanged;
  final ValueChanged<int> onPick;
  final bool touch;
  final Widget? header;
  final Set<int> downloaded;
  final Set<int> downloading;
  final double? minCellWidth;
  final double inset;

  /// 下载选集页格子更矮、间距更大（参考图 4 列白格）；播放面板用默认。
  final double cellHeight;
  final double cellGap;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  int _dragAnchor = 0;
  Set<int> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _gridWidth = 0;
  double _gridHeight = 0;
  int _columns = 5;
  int _revealed = -1;
  int _group = 0;
  int _chipRevealed = -1;
  double? _swipeStartX;
  double _swipeDx = 0;
  final _chipKeys = <GlobalKey>[];
  bool _reversed = EpisodeOrder.reversed.value;

  List<Episode> get _episodes => widget.episodes;

  /// 选集分组（1-20、21-40…）：超过一组才显示分段胶囊，
  /// 网格只渲染当前组；选中/下载/当前集仍用全量绝对下标。
  bool get _grouped => _episodes.length > episodeGroupSize;
  int get _groupCount => episodeGroupCount(_episodes.length);
  int get _start => _grouped ? _group * episodeGroupSize : 0;
  int get _visibleCount => _grouped
      ? min(episodeGroupSize, _episodes.length - _start)
      : _episodes.length;
  Set<int> get _selected => widget.selected;
  bool _locked(int index) =>
      widget.downloaded.contains(index) || widget.downloading.contains(index);

  @override
  void initState() {
    super.initState();
    _group = _groupOf(widget.current);
  }

  int _groupOf(int index) => _groupCount == 0
      ? 0
      : (index ~/ episodeGroupSize).clamp(0, _groupCount - 1);

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.selecting) _dragEnd();
    _group = _group.clamp(0, max(0, _groupCount - 1));
    // 换剧/换线集数变了，胶囊行位置作废，重新把当前组滚入可见。
    if (widget.episodes.length != oldWidget.episodes.length) {
      _chipRevealed = -1;
    }
    // 当前集变化（自动下一集/换线/定位）时分组跟随；
    // 用户手动切组不改 current，不会被拽回去。
    if (widget.current != oldWidget.current) {
      _group = _groupOf(widget.current);
      _revealed = -1;
    }
  }

  void _selectGroup(int group) {
    if (group == _group) return;
    _dragEnd();
    setState(() => _group = group);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  /// 播放选集面板横滑切组：左滑去展示顺序的下一组、右滑回上一组
  /// （倒序时展示顺序镜像，方向感与胶囊排列一致），首末组钳制不回绕。
  /// 上下滚集数走纵向滚动竞技场、与横滑天然不冲突；胶囊行自身的
  /// 横滑由内层滚动优先认领，不切组。边缘起始的横滑留给系统
  /// 边缘返回/关面板，不触发切组。
  void _swipeStart(DragStartDetails details) {
    _swipeStartX = details.localPosition.dx;
    _swipeDx = 0;
  }

  void _swipeUpdate(DragUpdateDetails details) => _swipeDx += details.delta.dx;

  void _swipeEnd(DragEndDetails details) {
    final startX = _swipeStartX;
    final dx = _swipeDx;
    _swipeStartX = null;
    _swipeDx = 0;
    if (startX == null || !_grouped) return;
    const edge = 24.0;
    if (startX < edge || startX > _gridWidth - edge) return;
    final velocity = details.primaryVelocity ?? 0;
    final forward = dx <= -48 || (dx < 0 && velocity <= -350)
        ? 1
        : dx >= 48 || (dx > 0 && velocity >= 350)
        ? -1
        : 0;
    if (forward == 0) return;
    final position =
        episodeGroupDisplayPosition(_episodes.length, _group, _reversed) +
        forward;
    if (position < 0 || position >= _groupCount) return;
    _selectGroup(
      episodeGroupAtDisplayPosition(_episodes.length, position, _reversed),
    );
  }

  void _swipeCancel() {
    _swipeStartX = null;
    _swipeDx = 0;
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top => _listTop + (_headerKey.currentContext?.size?.height ?? 0);
  double get _gap => widget.cellGap;
  double get _height => widget.cellHeight;
  double get _rowExtent => _height + _gap;

  double get _cellWidth =>
      (_gridWidth - widget.inset * 2 - _gap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cellWidth + _gap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cellWidth ||
            y % _rowExtent > _height)) {
      return null;
    }
    final rows = (_visibleCount / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final offset = row * _columns + column;
    if (offset < _visibleCount) {
      return episodeIndexAtOffset(_episodes.length, _group, offset, _reversed);
    }
    return exact
        ? null
        : episodeIndexAtOffset(
            _episodes.length,
            _group,
            _visibleCount - 1,
            _reversed,
          );
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    final first = index < _dragAnchor ? index : _dragAnchor;
    final last = index < _dragAnchor ? _dragAnchor : index;
    final range = [
      for (var item = first; item <= last; item++)
        if (!_locked(item)) item,
    ];
    _selected
      ..clear()
      ..addAll(_dragBase);
    adds ? _selected.addAll(range) : _selected.removeAll(range);
    widget.onSelectionChanged();
  }

  void _toggle(int index) {
    if (_locked(index)) return;
    if (!_selected.remove(index)) _selected.add(index);
    widget.onSelectionChanged();
  }

  void _dragStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    _dragAdds = !_selected.contains(index);
    _dragAnchor = index;
    _dragBase = Set.of(_selected);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null) _mark(index);
    if (_edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _gridHeight - zone
        ? y - (_gridHeight - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_scroll.hasClients || widget.current < 0) return;
    if (widget.current < _start || widget.current >= _start + _visibleCount) {
      return;
    }
    final local = episodeOffsetOfIndex(
      _episodes.length,
      widget.current,
      _reversed,
    );
    final top = _top + local ~/ _columns * _rowExtent;
    final position = _scroll.position;
    final view = position.viewportDimension;
    if (top >= position.pixels && top + _height <= position.pixels + view) {
      return;
    }
    final target = (top - (view - _height) / 3).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (animate) {
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: EpisodeOrder.reversed,
    builder: (context, reversed, _) {
      if (reversed != _reversed) {
        _reversed = reversed;
        _dragEnd();
        _chipRevealed = -1;
        // 顺序翻转后当前集位置变了，重新定位到当前集所在行。
        _revealed = -1;
      }
      return _build(context);
    },
  );

  Widget _build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _gridWidth = constraints.maxWidth;
      _gridHeight = constraints.maxHeight;
      final named = episodesNamed(_episodes);
      final available = _gridWidth - widget.inset * 2;
      _columns = switch (widget.minCellWidth) {
        null when named => 1,
        null => 5,
        final minimum => max(
          1,
          ((available + _gap) / ((named ? 280.0 : minimum) + _gap)).floor(),
        ),
      };
      if (_revealed != widget.current) {
        final animate = _revealed >= 0;
        _revealed = widget.current;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _reveal(animate: animate),
        );
      }
      final selecting = widget.selecting;
      final rows = SliverFixedExtentList(
        itemExtent: _rowExtent,
        delegate: SliverChildBuilderDelegate(
          childCount: (_visibleCount / _columns).ceil(),
          (context, row) => Padding(
            padding: EdgeInsets.only(bottom: _gap),
            child: Material(
              type: MaterialType.transparency,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _gap,
                children: [
                  for (
                    var local = row * _columns;
                    local < (row + 1) * _columns;
                    local++
                  )
                    Expanded(
                      child: local < _visibleCount
                          ? Builder(
                              builder: (context) {
                                final index = episodeIndexAtOffset(
                                  _episodes.length,
                                  _group,
                                  local,
                                  _reversed,
                                );
                                return _EpisodeCell(
                                  episode: _episodes[index],
                                  named: named,
                                  current: index == widget.current,
                                  watched: index < widget.current,
                                  selected: selecting
                                      ? _selected.contains(index)
                                      : null,
                                  marker: widget.downloaded.contains(index)
                                      ? Icons.check_rounded
                                      : widget.downloading.contains(index)
                                      ? Icons.arrow_downward_rounded
                                      : null,
                                  onPressed: _locked(index)
                                      ? null
                                      : !selecting
                                      ? () => widget.onPick(index)
                                      : widget.touch
                                      ? () => _toggle(index)
                                      : null,
                                );
                              },
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          if (widget.header != null || _grouped || _episodes.length > 1)
            SliverToBoxAdapter(
              child: KeyedSubtree(
                key: _headerKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ?widget.header,
                    if (_grouped)
                      Row(
                        children: [
                          Expanded(child: _groupChips(context)),
                          if (_episodes.length > 1)
                            Padding(
                              padding: EdgeInsets.only(right: widget.inset),
                              child: const EpisodeOrderToggle(),
                            ),
                        ],
                      )
                    else if (_episodes.length > 1)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          widget.inset,
                          8,
                          widget.inset,
                          0,
                        ),
                        child: const Align(
                          alignment: Alignment.centerRight,
                          child: EpisodeOrderToggle(),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _listTop,
              widget.inset,
              8,
            ),
            sliver: rows,
          ),
        ],
      );
      if (selecting && widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: (details) => _dragStart(details.localPosition),
          onHorizontalDragUpdate: (details) => _dragMove(details.localPosition),
          onHorizontalDragEnd: (_) => _dragEnd(),
          onHorizontalDragCancel: _dragEnd,
          child: list,
        );
      }
      if (selecting) {
        return Listener(
          onPointerDown: (event) => _dragStart(event.localPosition),
          onPointerMove: (event) => _dragMove(event.localPosition),
          onPointerUp: (_) => _dragEnd(),
          onPointerCancel: (_) => _dragEnd(),
          child: list,
        );
      }
      // 非多选且有分组才认领横滑切组；单组不装 recognizer，
      // 边缘返回与面板手势原样透传。
      if (!_grouped) return list;
      return GestureDetector(
        // down 行为让 start 位置是落指点，边缘起始判断才准。
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: _swipeStart,
        onHorizontalDragUpdate: _swipeUpdate,
        onHorizontalDragEnd: _swipeEnd,
        onHorizontalDragCancel: _swipeCancel,
        child: list,
      );
    },
  );

  GlobalKey _chipKey(int group) {
    while (_chipKeys.length <= group) {
      _chipKeys.add(GlobalKey());
    }
    return _chipKeys[group];
  }

  /// 分段胶囊行：1-20 / 21-40 …，选中白底黑字（深色）/ 主色容器（浅色），
  /// 横滑切换，当前组自动滚入可见区。遥控/键盘可聚焦确认。
  ///
  /// 全构建而非懒加载：续播到远组时屏外胶囊也有 context，
  /// reveal 才能把当前组滚回来（懒加载时远组未构建、滚不回）；
  /// reveal 只滚最小距离、不居中，点按相邻胶囊不跳动。
  Widget _groupChips(BuildContext context) {
    if (_chipRevealed != _group) {
      _chipRevealed = _group;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) revealChipMinimally(_chipKey(_group).currentContext);
      });
    }
    return SizedBox(
      height: 44,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(widget.inset, 8, widget.inset, 0),
        child: Row(
          spacing: 8,
          children: [
            for (var position = 0; position < _groupCount; position++)
              _groupChip(context, position),
          ],
        ),
      ),
    );
  }

  Widget _groupChip(BuildContext context, int position) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final group = episodeGroupAtDisplayPosition(
      _episodes.length,
      position,
      _reversed,
    );
    final selected = group == _group;
    final label = episodeGroupLabelOrdered(_episodes, group, _reversed);
    final radius = BorderRadius.circular(999);
    return SizedBox(
      height: 36,
      child: FocusRing(
        radius: 999,
        child: Semantics(
          button: true,
          selected: selected,
          label: '${tr('选集分段')} $label',
          excludeSemantics: true,
          child: Material(
            key: _chipKey(group),
            color: selected
                ? dark
                      ? V3.pillWhite
                      : colors.primaryContainer
                : dark
                ? V3.glassCard
                : colors.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(
                color: dark && !selected
                    ? V3.glassCardBorder
                    : Colors.transparent,
              ),
            ),
            child: InkWell(
              borderRadius: radius,
              onTap: () => _selectGroup(group),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? dark
                                ? V3.onPillWhite
                                : colors.onPrimaryContainer
                          : dark
                          ? V3.textSecondary
                          : colors.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
  });
  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    // 深色（播放/下载面板）：当前集与下载已选为白格黑字，其余玻璃格。
    final highlighted = dark && (current || selected == true);
    final foreground = highlighted
        ? V3.onPillWhite
        : current
        ? colors.onPrimaryContainer
        : watched || marker != null
        ? dark
              ? V3.textTertiary
              : colors.onSurfaceVariant
        : dark
        ? V3.textPrimary
        : colors.onSurface;
    final radius = BorderRadius.circular(14);
    final style = TextStyle(
      fontSize: 15,
      fontWeight: current || selected == true
          ? FontWeight.w600
          : FontWeight.w600,
      color: foreground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final background = highlighted
        ? V3.pillWhite
        : current
        ? colors.primaryContainer
        : dark
        ? V3.glassCard
        : marker != null
        ? colors.surfaceContainer
        : colors.surfaceContainerLowest;
    final Widget body;
    if (!named && !current && marker == null && !episode.vip) {
      body = Center(child: Text('${episode.number}', style: style));
    } else {
      final label = Padding(
        padding: named
            ? EdgeInsets.fromLTRB(
                marker == null ? 14 : 24,
                0,
                episode.vip ? 34 : 14,
                0,
              )
            : EdgeInsets.zero,
        child: Row(
          mainAxisAlignment: named
              ? MainAxisAlignment.start
              : MainAxisAlignment.center,
          spacing: 4,
          children: [
            if (current)
              Icon(Icons.equalizer_rounded, size: 14, color: foreground),
            if (named)
              Expanded(
                child: Text(
                  episode.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              )
            else
              // 当前集带均衡器图标时三位数在窄格里会溢出（真机大字体
              // 同样）：允许等比缩字，格宽够时不缩。
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('${episode.number}', style: style),
                ),
              ),
          ],
        ),
      );
      body = marker == null && !episode.vip
          ? label
          : Stack(
              fit: StackFit.expand,
              children: [
                label,
                if (marker case final marker?)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(marker, size: 13, color: foreground),
                  ),
                if (episode.vip)
                  const Positioned(
                    right: 0,
                    top: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: vipGold,
                        borderRadius: BorderRadius.only(
                          topRight: Radius.circular(12),
                          bottomLeft: Radius.circular(6),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          'VIP',
                          style: TextStyle(
                            fontSize: 9,
                            height: 12 / 9,
                            fontWeight: FontWeight.w800,
                            color: onVipGold,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
    }
    return Semantics(
      button: true,
      selected: selected ?? current,
      label: [
        named ? episode.label : tr('第 {0} 集', [episode.number]),
        if (episode.vip) 'VIP',
        if (marker != null)
          marker == Icons.check_rounded ? tr('已下载') : tr('下载中'),
      ].join(tr('，')),
      excludeSemantics: true,
      child: FocusRing(
        radius: 14,
        child: Ink(
          decoration: BoxDecoration(
            color: background,
            borderRadius: radius,
            border: selected == true
                ? Border.all(
                    color: dark ? Colors.white : Colors.black,
                    width: 2,
                  )
                : dark && !highlighted
                ? Border.all(color: V3.glassCardBorder)
                : null,
          ),
          child: InkWell(borderRadius: radius, onTap: onPressed, child: body),
        ),
      ),
    );
  }
}
