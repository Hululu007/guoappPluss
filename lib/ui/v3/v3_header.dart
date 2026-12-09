import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/services.dart';

import '../../app_language.dart';
import 'squircle.dart';
import 'v3_tokens.dart';

/// V3 共享头部：站源胶囊 + 搜索框，首页与发现页共用，保证两处一致。
/// 当前站源名胶囊在左上角，点击切换站源；搜索框右侧小智麦克风；
/// 不放 logo/口号/头像/大标题。调用方负责 SafeArea。
class V3SourceHeader extends StatelessWidget {
  const V3SourceHeader({
    super.key,
    required this.inset,
    required this.onSearch,
    required this.sourceName,
    required this.onSwitchSource,
    this.onXiaozhi,
    this.actions = const [],
  });
  final double inset;
  final VoidCallback onSearch;
  final String sourceName;
  final void Function(BuildContext anchor) onSwitchSource;
  final VoidCallback? onXiaozhi;

  /// 站源胶囊右侧的附加按钮（发现页的封面模糊/刷新），首页不传。
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Builder(
              builder: (anchor) => V3Pressable(
                focusRadius: 999,
                onTap: () => onSwitchSource(anchor),
                child: V3Glass(
                  radius: 999,
                  blur: 0,
                  color: Colors.white.withValues(alpha: 0.08),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(13, 9, 8, 9),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.public_rounded,
                            size: 17,
                            color: V3.accentSolid,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              sourceName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.expand_more_rounded,
                            size: 18,
                            color: Colors.white.withValues(alpha: 0.6),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const Spacer(),
            ...actions,
          ],
        ),
        const SizedBox(height: 16),
        V3Pressable(
          onTap: onSearch,
          child: V3Glass(
            radius: V3.radiusPill,
            blur: 0,
            color: Colors.white.withValues(alpha: 0.06),
            child: SizedBox(
              height: 50,
              child: Row(
                children: [
                  const SizedBox(width: 18),
                  Icon(
                    Icons.search_rounded,
                    size: 21,
                    color: Colors.white.withValues(alpha: 0.65),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tr('搜索剧集、电影、人物或主题'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: Colors.white.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                  if (onXiaozhi != null)
                    GestureDetector(
                      onTap: onXiaozhi,
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Icon(
                          Icons.mic_rounded,
                          size: 21,
                          color: V3.accentSolid,
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 18),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 按压缩放（规范 1.5：手机按压缩放 0.97，150ms）；
/// 电视/键盘焦点：放大 1.05 + 紫色描边光晕，确认键触发。
class V3Pressable extends StatefulWidget {
  const V3Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.focusRadius = 18,
    this.autofocus = false,
    this.onFocusChanged,
    this.revealOnly = false,
    this.focusNode,
  });
  final Widget child;
  final VoidCallback? onTap;
  final double focusRadius;
  final bool autofocus;

  /// 外部 FocusNode（焦点记忆还焦用），不传则内部自建。
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  /// 只保证可见、不居中滚动（电视 Hero 按钮，避免聚焦时页面上跳）。
  final bool revealOnly;

  @override
  State<V3Pressable> createState() => _V3PressableState();
}

class _V3PressableState extends State<V3Pressable> {
  bool _down = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: widget.focusNode,
    autofocus: widget.autofocus,
    onFocusChange: (focused) {
      widget.onFocusChanged?.call(focused);
      if (!mounted) return;
      setState(() => _focused = focused);
      if (focused) {
        if (widget.revealOnly) {
          final box = context.findRenderObject();
          if (box is RenderBox && box.hasSize) {
            box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
          }
        } else {
          Scrollable.ensureVisible(
            context,
            alignment: 0.5,
            duration: V3.medium,
            curve: V3.ease,
          );
        }
      }
    },
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.numpadEnter) {
        widget.onTap?.call();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.97 : (_focused ? V3.focusScale : 1),
        duration: V3.short,
        curve: V3.ease,
        child: AnimatedContainer(
          duration: V3.short,
          curve: V3.ease,
          decoration: ShapeDecoration(
            shape: SquircleBorder(
              radius: widget.focusRadius,
              side: _focused
                  ? BorderSide(color: V3.accentSolid, width: V3.focusStroke)
                  : BorderSide.none,
            ),
            shadows: _focused
                ? [
                    BoxShadow(
                      color: V3.accentSolid.withValues(
                        alpha: V3.focusGlowAlpha,
                      ),
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : null,
          ),
          child: widget.child,
        ),
      ),
    ),
  );
}
