import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../v3/v3_tokens.dart';

/// 播放页相关季条：不用点开选集，控制层里直接横滑选季切换。
/// 当前季白底高亮，待上线季不可点；切换中禁用全部胶囊防连点，
/// 失败走 [onFailure] 提示（播放页的浮层提示），不二次弹窗。
class PlayerSeasonStrip extends StatefulWidget {
  const PlayerSeasonStrip({
    super.key,
    required this.session,
    this.onInteract,
    this.onFailure,
    this.onLight = false,
  });

  final PlaybackSession session;

  /// 放在浅色面板（如宽屏选集侧栏）时用深色字，默认是
  /// 压在画面上的白字。
  final bool onLight;

  /// 点选时先唤醒控制层（重置自动隐藏计时）。
  final VoidCallback? onInteract;
  final ValueChanged<String>? onFailure;

  @override
  State<PlayerSeasonStrip> createState() => _PlayerSeasonStripState();
}

class _PlayerSeasonStripState extends State<PlayerSeasonStrip> {
  bool _switching = false;
  final _currentKey = GlobalKey();
  String? _revealedFor;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final seasons = session.detail.seasons;
    if (seasons.length < 2) return const SizedBox.shrink();
    final playing = session.detail.drama.id;
    if (_revealedFor != playing) {
      _revealedFor = playing;
      // 当前季不在首屏时滚到可见处，不然多季剧看不到自己在哪季。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _currentKey.currentContext;
        if (!mounted || target == null) return;
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: .5,
            duration: const Duration(milliseconds: 250),
          ).catchError((Object _) {}),
        );
      });
    }
    return Row(
      children: [
        Text(
          tr('相关季'),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: widget.onLight ? V3.textSecondary : Colors.white,
            shadows: widget.onLight
                ? null
                : const [Shadow(color: Color(0x66000000), blurRadius: 2)],
          ),
        ),
        const SizedBox(width: V3.chipGap),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: V3.chipGap,
              children: [
                for (final season in seasons)
                  _capsule(season, current: season.drama.id == playing),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _capsule(DramaSeason season, {required bool current}) {
    final busy = _switching || widget.session.switchingSeason;
    final enabled = !current && !season.upcoming && !busy;
    final episodes = season.drama.episodeLabel;
    final label = season.upcoming
        ? tr('{0} · 待上线', [season.label])
        : episodes.isNotEmpty
        ? tr('{0} · {1}', [season.label, episodes])
        : season.label;
    return Opacity(
      key: current ? _currentKey : null,
      opacity: season.upcoming || (busy && !current) ? .45 : 1,
      child: Material(
        color: current
            ? (widget.onLight ? V3.textPrimary : V3.pillWhite)
            : widget.onLight
            ? V3.glassCard
            : Colors.black.withValues(alpha: .38),
        shape: StadiumBorder(
          side: BorderSide(
            color: current ? Colors.transparent : V3.glassCardBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? () => unawaited(_switch(season)) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: V3.chipPaddingH,
              vertical: V3.chipPaddingV,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (busy && !current)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: V3.fontChip,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w600,
                    color: current
                        ? (widget.onLight ? V3.pillWhite : V3.onPillWhite)
                        : widget.onLight
                        ? V3.textPrimary
                        : Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _switch(DramaSeason season) async {
    if (_switching || widget.session.switchingSeason) return;
    widget.onInteract?.call();
    setState(() => _switching = true);
    final ok = await widget.session.playSeason(season);
    if (!mounted) return;
    setState(() => _switching = false);
    if (!ok) {
      widget.onFailure?.call(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }
}
