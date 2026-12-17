import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'cover_image.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';
import 'group_card.dart';
import 'label_fit.dart';
import 'motion/motion_widgets.dart';
import 'translated_text.dart';

const _coverRadius = V3.radiusPoster;

class _PosterButton extends StatefulWidget {
  const _PosterButton({
    required this.cover,
    required this.caption,
    required this.label,
    required this.onTap,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.checked,
  });
  final Widget cover;
  final List<Widget> caption;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? checked;

  @override
  State<_PosterButton> createState() => _PosterButtonState();
}

class _PosterButtonState extends State<_PosterButton> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_highlightChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_highlightChanged);
    super.dispose();
  }

  void _highlightChanged() {
    if (_focused && mounted) setState(() {});
  }

  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final visible = focusVisible(_focused);
    final layer = _pressed ? 0.12 : (_hovered ? 0.08 : 0.0);
    Widget poster = widget.cover;
    if (layer > 0) {
      poster = Stack(
        fit: StackFit.expand,
        children: [
          poster,
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_coverRadius),
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: layer),
              ),
            ),
          ),
        ],
      );
    }
    if (television || visible) {
      poster = FocusOutline(
        visible: visible,
        radius: _coverRadius,
        child: poster,
      );
    }
    final button = InkWell(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onTap: widget.onTap,
      onLongPress: widget.onMore,
      onSecondaryTap: widget.onMore,
      onFocusChange: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
      },
      onHover: (hovered) {
        if (_hovered != hovered) setState(() => _hovered = hovered);
      },
      onHighlightChanged: (pressed) {
        if (_pressed != pressed) setState(() => _pressed = pressed);
      },
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(aspectRatio: 2 / 3, child: poster),
          ...widget.caption,
        ],
      ),
    );
    Widget content = button;
    if (television || visible) {
      content = AnimatedScale(
        scale: visible ? 1.08 : 1,
        duration: const Duration(milliseconds: 120),
        child: content,
      );
    }
    if (widget.onMore != null && (television || desktopPlatform)) {
      content = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): widget.onMore!,
        },
        child: content,
      );
    }
    return Semantics(
      label: widget.label,
      checked: widget.checked,
      child: content,
    );
  }
}

Widget _line(BuildContext context, String text, TextStyle style, int lines) =>
    Padding(
      padding: EdgeInsets.zero,
      child: SizedBox(
        height:
            MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            style.height! *
            lines,
        child: Text(
          text,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );

class DramaTile extends StatelessWidget {
  const DramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.subtitle,
    this.rank,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.watched = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool showScore;
  final bool exploreBlur;
  final bool watched;
  final String? subtitle;
  final int? rank;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;

  static TextStyle titleStyle(BuildContext context, {bool watched = false}) =>
      TextStyle(
        // 以首页海报卡为准：手机/PC 15，TV 网格保持 15（横版卡 18 不套网格）。
        fontSize: V3.fontCardTitle,
        fontWeight: watched ? FontWeight.w400 : FontWeight.w600,
        height: V3.cardTitleLineHeight,
        color: watched
            ? (glassDarkOf(context)
                  ? V3.textTertiary
                  : Theme.of(context).colorScheme.onSurfaceVariant)
            : (glassDarkOf(context) ? V3.textPrimary : null),
      );

  static TextStyle subtitleStyle(BuildContext context) => TextStyle(
    fontSize: AppScope.of(context).television
        ? V3.fontCardSubTv
        : V3.fontCardSub,
    height: V3.cardSubLineHeight,
    color: glassDarkOf(context)
        ? V3.textTertiary
        : Theme.of(context).colorScheme.onSurfaceVariant,
  );

  static double extentFor(BuildContext context, double width) =>
      extentForMetrics(
        width,
        textScaler: MediaQuery.textScalerOf(context),
        television: AppScope.of(context).television,
      );

  static double extentForMetrics(
    double width, {
    required TextScaler textScaler,
    required bool television,
  }) {
    final title =
        textScaler.scale(V3.fontCardTitle) * V3.cardTitleLineHeight * 2;
    final subtitle =
        textScaler.scale(television ? V3.fontCardSubTv : V3.fontCardSub) *
        V3.cardSubLineHeight;
    return (width * 1.5 +
            V3.coverCaptionGap +
            title +
            V3.cardTitleSubGap +
            subtitle)
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => _PosterButton(
    cover: DramaCover(
      drama: drama,
      radius: _coverRadius,
      rank: rank,
      showScore: showScore,
      exploreBlur: exploreBlur,
    ),
    label: [
      if (rank != null) tr('第{0}名', [rank]),
      drama.title,
      if (watched) tr('已看过'),
      if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
      if (drama.vip) 'VIP',
      if (showScore && drama.score.isNotEmpty) tr('评分{0}', [drama.score]),
    ].join(tr('，')),
    onTap: onTap,
    onMore: onMore,
    focusNode: focusNode,
    autofocus: autofocus,
    caption: [
      const SizedBox(height: V3.coverCaptionGap),
      if (subtitle case final subtitle?) ...[
        _line(context, drama.title, titleStyle(context, watched: watched), 2),
        const SizedBox(height: V3.cardTitleSubGap),
        _line(context, subtitle, subtitleStyle(context), 1),
      ] else
        TranslatedText(
          drama.title,
          builder: (translation) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                1,
              ),
              const SizedBox(height: V3.cardTitleSubGap),
              _line(context, translation, subtitleStyle(context), 2),
            ],
          ),
          placeholder: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                2,
              ),
              const SizedBox(height: V3.cardTitleSubGap),
              _line(context, drama.category, subtitleStyle(context), 1),
            ],
          ),
        ),
    ],
  );
}

class ProgressPoster extends StatelessWidget {
  const ProgressPoster({
    super.key,
    required this.drama,
    required this.progress,
    required this.caption,
    this.longCaption,
    required this.onTap,
    this.tag,
    this.onMore,
    this.focusNode,
    this.width,
    this.selected,
    this.badge,
    this.cornerBadge,
  });
  final Drama drama;
  final double? progress;
  final String caption;
  final String? longCaption;
  final String? tag;
  final String? badge;
  final (String, String)? cornerBadge;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final double? width;
  final bool? selected;

  static double extentFor(BuildContext context, double width) =>
      extentForMetrics(
        width,
        textScaler: MediaQuery.textScalerOf(context),
        television: AppScope.of(context).television,
      );

  static double extentForMetrics(
    double width, {
    required TextScaler textScaler,
    required bool television,
  }) {
    final title = textScaler.scale(V3.fontCardTitle) * V3.cardTitleLineHeight;
    final caption =
        textScaler.scale(television ? V3.fontCardSubTv : V3.fontCardSub) *
        V3.cardSubLineHeight;
    return (width * 1.5 +
            V3.coverCaptionGap +
            title +
            V3.cardTitleSubGap +
            caption)
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final captionStyle = TextStyle(
      fontSize: television ? V3.fontCardSubTv : V3.fontCardSub,
      height: V3.cardSubLineHeight,
      color: colors.onSurfaceVariant,
    );
    final button = _PosterButton(
      cover: Stack(
        fit: StackFit.expand,
        children: [
          DramaCover(drama: drama, radius: _coverRadius, details: false),
          if (tag case final tag?)
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: V3.circleButton,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  tag,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ),
            ),
          if (badge case final badge? when selected == null)
            Positioned(
              right: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: V3.pillWhite,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    color: V3.onPillWhite,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
              ),
            ),
          if (television)
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(_coverRadius)),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [.55, 1],
                    colors: [Colors.transparent, Color(0xB3000000)],
                  ),
                ),
              ),
            ),
          // 角标左右锚定 + Align 靠右，不依赖外部传入宽度（上游 09683df
          // 把 width 改为可选后，旧的 ConstrainedBox(width-16) 不再成立）。
          if (cornerBadge case (final line1, final line2))
            Positioned(
              left: television ? 8 : 6,
              right: television ? 8 : 6,
              bottom: progress != null ? (television ? 16 : 8) : 6,
              child: Align(
                alignment: Alignment.bottomRight,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey('poster-corner-badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: V3.circleButton,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          line1,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: television ? 11.5 : 10.5,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                        Text(
                          line2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: television ? 10.5 : 9.5,
                            fontWeight: FontWeight.w500,
                            height: 1.25,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (progress case final progress?)
            Positioned(
              left: television ? 8 : _coverRadius,
              right: television ? 8 : _coverRadius,
              bottom: television ? 8 : 0,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(television ? 2 : 1.5),
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  minHeight: television ? 4 : 3,
                  color: V3.pillWhite,
                  backgroundColor: Colors.white.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.zero,
                  stopIndicatorColor: Colors.transparent,
                ),
              ),
            ),
          if (selected case final selected?) ...[
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: selected ? 1 : 0,
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(_coverRadius),
                    border: Border.all(color: V3.accentSolid, width: 3),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 8,
              top: 8,
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected ? V3.pillWhite : V3.circleButton,
                  border: selected
                      ? null
                      : Border.all(color: Colors.white, width: 2),
                ),
                child: ToggleIconSwitcher(
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          key: const ValueKey(true),
                          size: 18,
                          color: V3.onPillWhite,
                        )
                      : const SizedBox.shrink(key: ValueKey(false)),
                ),
              ),
            ),
          ],
        ],
      ),
      label: [
        drama.title,
        ?tag,
        ?badge,
        if (cornerBadge case (final line1, final line2)) ...[line1, line2],
        longCaption ?? caption,
      ].join(tr('，')),
      checked: selected,
      onTap: onTap,
      onMore: onMore,
      focusNode: focusNode,
      caption: [
        const SizedBox(height: V3.coverCaptionGap),
        _line(
          context,
          drama.title,
          TextStyle(
            fontSize: V3.fontCardTitle,
            fontWeight: FontWeight.w600,
            height: V3.cardTitleLineHeight,
          ),
          1,
        ),
        const SizedBox(height: V3.cardTitleSubGap),
        if (longCaption case final long?)
          _AdaptiveLine(short: caption, long: long, style: captionStyle)
        else
          _line(context, caption, captionStyle, 1),
      ],
    );
    return switch (width) {
      final width? => SizedBox(width: width, child: button),
      null => button,
    };
  }
}

class _AdaptiveLine extends StatelessWidget {
  const _AdaptiveLine({
    required this.short,
    required this.long,
    required this.style,
  });
  final String short;
  final String long;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final shortChild = _line(context, short, style, 1);
    final longChild = _line(context, long, style, 1);
    return LayoutBuilder(
      builder: (context, constraints) =>
          labelFits(context, long, constraints.maxWidth)
          ? longChild
          : shortChild,
    );
  }
}
