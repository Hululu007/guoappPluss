import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../player/episode_grid.dart';
import '../theme/motion.dart';
import '../v3/v3_tokens.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'download_actions.dart';

class DownloadPickerPage extends StatefulWidget {
  const DownloadPickerPage({
    super.key,
    required this.store,
    required this.detail,
  });
  final LocalStore store;
  final DramaDetail detail;

  @override
  State<DownloadPickerPage> createState() => _DownloadPickerPageState();
}

/// 默认预选：全部未下载、未在下载中的集；VIP 集默认不选，
/// 用户在「包含 VIP 集」开关打开时才一并预选。
Set<int> defaultDownloadSelection(
  List<Episode> episodes, {
  required bool includeVip,
  Set<int> downloaded = const {},
  Set<int> downloading = const {},
}) => {
  for (final (index, episode) in episodes.indexed)
    if (!downloaded.contains(index) &&
        !downloading.contains(index) &&
        (includeVip || !episode.vip))
      index,
};

class _DownloadPickerPageState extends State<DownloadPickerPage> {
  // 进页即预选全部可选集（已下载/下载中标记回来后再剔除），
  // 用户不用先点全选；想少下再逐集取消或反选/清空。
  late final _selected = defaultDownloadSelection(
    widget.detail.episodes,
    includeVip: widget.store.downloadPreferences.includeVip,
  );
  Set<int> _downloaded = const {};
  Set<int> _downloading = const {};
  bool _marked = false;
  bool _submitting = false;

  List<Episode> get _episodes => widget.detail.episodes;
  bool get _v3 => widget.store.v3Ui;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_marked) return;
    _marked = true;
    _loadMarks();
  }

  Future<void> _loadMarks() async {
    try {
      final jobs = await AppScope.of(context).repository.downloads();
      if (!mounted) return;
      final marks = downloadMarks(jobs, widget.detail.drama.id);
      Set<int> indexes(Set<int> numbers) => {
        for (final (index, episode) in _episodes.indexed)
          if (numbers.contains(episode.number)) index,
      };
      setState(() {
        _downloaded = indexes(marks.downloaded);
        _downloading = indexes(marks.downloading);
        _selected.removeWhere(
          (index) =>
              _downloaded.contains(index) || _downloading.contains(index),
        );
      });
    } catch (_) {}
  }

  List<int> get _selectable => defaultDownloadSelection(
    _episodes,
    includeVip: widget.store.downloadPreferences.includeVip,
    downloaded: _downloaded,
    downloading: _downloading,
  ).toList();

  void _selectAll() => setState(() => _selected.addAll(_selectable));

  /// 反选：只在可选集内翻转，已下载/下载中/VIP 锁定集不动。
  void _invert() => setState(() {
    for (final index in _selectable) {
      if (!_selected.remove(index)) _selected.add(index);
    }
  });

  Future<void> _submit() async {
    if (_selected.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    final indexes = _selected.toList()..sort();
    final added = await downloadEpisodes(context, widget.store, widget.detail, [
      for (final index in indexes) _episodes[index],
    ]);
    if (!mounted) return;
    if (added) {
      Navigator.pop(context);
    } else {
      setState(() => _submitting = false);
    }
  }

  Widget _textAction(String label, VoidCallback? onPressed) => TextButton(
    onPressed: _submitting ? null : onPressed,
    style: TextButton.styleFrom(
      foregroundColor: _v3 ? V3.textPrimary : null,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      minimumSize: const Size(0, 40),
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    ),
    child: Text(label),
  );

  /// 右上「…」：真实下载开关（包含 VIP 集 / 下载弹幕）+ 清空选择。
  Widget _moreMenu() => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final preferences = widget.store.downloadPreferences;
      return PopupMenuButton<String>(
        tooltip: tr('更多'),
        color: _v3 ? V3.bgCard : null,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: Icon(Icons.more_vert_rounded, color: _v3 ? V3.textPrimary : null),
        onSelected: (value) {
          switch (value) {
            case 'vip':
              final includeVip = !preferences.includeVip;
              widget.store.updateDownloadPreferences(
                (p) => p.copyWith(includeVip: includeVip),
              );
              // 开关与选择同步：打开即把未下载 VIP 集选上，
              // 关闭即把已选 VIP 集摘掉，不用再手动全选/逐集点。
              setState(() {
                if (includeVip) {
                  _selected.addAll(
                    defaultDownloadSelection(
                      _episodes,
                      includeVip: true,
                      downloaded: _downloaded,
                      downloading: _downloading,
                    ),
                  );
                } else {
                  _selected.removeWhere((index) => _episodes[index].vip);
                }
              });
            case 'danmaku':
              widget.store.updateDownloadPreferences(
                (p) => p.copyWith(downloadDanmaku: !p.downloadDanmaku),
              );
            case 'clear':
              setState(_selected.clear);
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: 'vip',
            checked: preferences.includeVip,
            child: Text(tr('包含 VIP 集')),
          ),
          CheckedPopupMenuItem(
            value: 'danmaku',
            checked: preferences.downloadDanmaku,
            child: Text(tr('下载弹幕')),
          ),
          PopupMenuItem(
            value: 'clear',
            enabled: _selected.isNotEmpty,
            child: Text(tr('清空选择')),
          ),
        ],
      );
    },
  );

  String get _submitLabel =>
      _selected.isEmpty ? tr('加入下载') : tr('加入下载 · {0} 集', [_selected.length]);

  /// 底部白色大胶囊「加入下载 · N 集」（参考图标志件）。
  Widget _submitButton() => FocusRing(
    radius: 999,
    child: Material(
      color: _selected.isEmpty || _submitting
          ? V3.pillWhite.withValues(alpha: .35)
          : V3.pillWhite,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _selected.isEmpty || _submitting ? null : _submit,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            if (_submitting)
              const SizedBox.square(
                dimension: 17,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: V3.onPillWhite,
                ),
              )
            else
              const Icon(
                Icons.download_rounded,
                size: 19,
                color: V3.onPillWhite,
              ),
            AnimatedSize(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              child: Text(
                _submitLabel,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: V3.onPillWhite,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _wideSubmitButton() => FocusRing(
    radius: 20,
    child: FilledButton.icon(
      onPressed: _selected.isEmpty || _submitting ? null : _submit,
      icon: ToggleIconSwitcher(
        child: _submitting
            ? const SizedBox.square(
                key: ValueKey(true),
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(
                Icons.download_rounded,
                key: ValueKey(false),
                size: 18,
              ),
      ),
      label: AnimatedSize(
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        child: Text(_submitLabel),
      ),
    ),
  );

  /// 画质行：画质 + 自动·优先高清 ▾，点选真实写入下载偏好。
  Widget _qualityRow() => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final preferences = widget.store.downloadPreferences;
      return Row(
        spacing: 10,
        children: [
          Text(
            tr('画质'),
            style: const TextStyle(fontSize: 14, color: V3.textSecondary),
          ),
          PopupMenuButton<int>(
            tooltip: tr('画质'),
            color: V3.bgCard,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            initialValue: preferences.quality,
            onSelected: (quality) => widget.store.updateDownloadPreferences(
              (p) => p.copyWith(quality: quality),
            ),
            itemBuilder: (_) => [
              for (final quality in DownloadPreferences.qualities)
                CheckedPopupMenuItem(
                  value: quality,
                  checked: quality == preferences.quality,
                  child: Text(quality == 0 ? tr('自动 · 优先高清') : '${quality}P'),
                ),
            ],
            child: Container(
              padding: const EdgeInsets.only(bottom: 5),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: V3.glassCardBorder)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Text(
                    preferences.qualityLabel,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: V3.textPrimary,
                    ),
                  ),
                  const Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 20,
                    color: V3.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget? _legend() {
    final hasMarks = _downloaded.isNotEmpty || _downloading.isNotEmpty;
    final hasVip = _episodes.any((episode) => episode.vip);
    if (!hasMarks && !hasVip) return null;
    final style = TextStyle(fontSize: 12, color: V3.textTertiary);
    Widget mark(IconData icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Icon(icon, size: 14, color: V3.textTertiary),
        Text(label, style: style),
      ],
    );
    return Wrap(
      spacing: 16,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_downloaded.isNotEmpty) mark(Icons.check_rounded, tr('已下载')),
        if (_downloading.isNotEmpty)
          mark(Icons.arrow_downward_rounded, tr('下载中')),
        if (hasVip)
          Text(tr('VIP 集可能只包含试看内容'), style: style.copyWith(color: V3.rating)),
      ],
    );
  }

  /// 手机页头（随网格滚动）：剧名 / 画质 / 说明 / 选集·共N集。
  Widget _phoneHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Text(
          widget.detail.drama.title,
          style: const TextStyle(
            fontSize: 22,
            height: 1.35,
            fontWeight: FontWeight.w600,
            color: V3.textPrimary,
          ),
        ),
        _qualityRow(),
        Text(
          tr('保存源站原始视频；指定画质不可用时自动换线路，仍不符会明确提示不静默降档。下载时请保持应用运行。'),
          style: const TextStyle(
            fontSize: 14,
            height: 1.55,
            color: V3.textTertiary,
          ),
        ),
        Text(
          tr('选集 · {0}', [episodeCountLabel(_episodes.length)]),
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: V3.textPrimary,
          ),
        ),
        if (_legend() case final legend?) legend,
      ],
    ),
  );

  Widget _grid({
    required double inset,
    required double minCellWidth,
    required bool touch,
    Widget? header,
    double? cellHeight,
    double? cellGap,
  }) => EpisodeGrid(
    episodes: _episodes,
    current: -1,
    selecting: !_submitting,
    selected: _selected,
    downloaded: _downloaded,
    downloading: _downloading,
    minCellWidth: minCellWidth,
    inset: inset,
    touch: touch,
    header: header,
    cellHeight: cellHeight ?? 48,
    cellGap: cellGap ?? 8,
    onSelectionChanged: () => setState(() {}),
    onPick: (_) {},
  );

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    if (form == FormFactor.phone) {
      return Scaffold(
        backgroundColor: _v3 ? V3.bgPrimary : null,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // 参考图顶栏：‹ 圆钮 + 下载选集 + 全选 反选 ⋮
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Row(
                  children: [
                    Material(
                      color: V3.circleButton,
                      shape: const CircleBorder(
                        side: BorderSide(color: V3.glassCardBorder),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => Navigator.maybePop(context),
                        child: const SizedBox.square(
                          dimension: 40,
                          child: Icon(
                            Icons.chevron_left_rounded,
                            size: 26,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          tr('下载选集'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: V3.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    _textAction(tr('全选'), _selectAll),
                    _textAction(tr('反选'), _invert),
                    _moreMenu(),
                  ],
                ),
              ),
              Expanded(
                child: _grid(
                  inset: 20,
                  minCellWidth: 72,
                  touch: true,
                  header: _phoneHeader(),
                  cellHeight: 44,
                  cellGap: 14,
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
            child: SizedBox(height: 50, child: _submitButton()),
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 8,
                  children: [
                    const BackButton(),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          tr('下载选集'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    _textAction(tr('全选'), _selectAll),
                    _textAction(tr('反选'), _invert),
                    _moreMenu(),
                    _wideSubmitButton(),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _grid(
                inset: 24,
                minCellWidth: 76,
                touch: form != FormFactor.window,
                header: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      Text(
                        widget.detail.drama.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_v3) _qualityRow(),
                      Text(
                        tr('选集 · {0}', [episodeCountLabel(_episodes.length)]),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_legend() case final legend?) legend,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
