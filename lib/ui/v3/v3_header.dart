import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import 'squircle.dart';
import 'v3_tokens.dart';

/// V3 共享头部（短剧之家风格）：左侧站源胶囊（深色玻璃，点按切换站源），
/// 右侧圆形玻璃图标组——附加动作 / 搜索，首页与发现页共用。
/// 首页把本行叠在全幅 Hero 顶部；发现页单独成行。调用方负责 SafeArea。
class V3SourceHeader extends StatelessWidget {
  const V3SourceHeader({
    super.key,
    required this.inset,
    required this.onSearch,
    required this.sourceName,
    required this.onSwitchSource,
    this.actions = const [],
    this.showSearch = true,
    this.wideSearch = false,
    this.sourceFocusNode,
    this.searchFocusNode,
  });
  final double inset;
  final VoidCallback onSearch;
  final String sourceName;
  final void Function(BuildContext anchor) onSwitchSource;

  /// 圆形图标组左侧的附加按钮：首页传换一换/榜单/画质，
  /// 发现页传封面模糊/刷新。每个都必须接真实功能，不放摆设。
  final List<Widget> actions;

  /// 首页搜索在底栏独立圆钮，顶部不再重复放搜索圆钮。
  final bool showSearch;

  /// 宽屏（PC/平板横屏）顶部居中搜索胶囊（短剧之家 PC 版版式）：
  /// 宽度 >=840 时显示搜索框并隐藏搜索圆钮，窄屏保持原样。
  final bool wideSearch;
  final FocusNode? sourceFocusNode;
  final FocusNode? searchFocusNode;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = wideSearch && constraints.maxWidth >= 840;
      return Padding(
        padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
        child: Row(
          children: [
            Builder(
              builder: (anchor) => V3Pressable(
                focusNode: sourceFocusNode,
                focusRadius: 999,
                onTap: () => onSwitchSource(anchor),
                child: V3Glass(
                  radius: 999,
                  blur: 0,
                  color: V3.circleButton,
                  borderColor: V3.glassCardBorder,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? 168 : 96),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(11, 8, 6, 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.public_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              sourceName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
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
            if (wide)
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: V3Pressable(
                      focusNode: searchFocusNode,
                      focusRadius: 999,
                      onTap: onSearch,
                      child: V3Glass(
                        radius: 999,
                        blur: 0,
                        color: V3.circleButton,
                        borderColor: V3.glassCardBorder,
                        child: SizedBox(
                          height: 40,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.search_rounded,
                                  size: 18,
                                  color: Colors.white.withValues(alpha: 0.75),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  // PC 搜索框把快捷键写进 placeholder。
                                  desktopPlatform ? tr('搜索（Ctrl+K）') : tr('搜索'),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.white.withValues(alpha: 0.65),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else
              const Spacer(),
            ...actions,
            if (showSearch && !wide) ...[
              const SizedBox(width: 5),
              V3CircleButton(
                icon: Icons.search_rounded,
                tooltip: tr('搜索'),
                onTap: onSearch,
              ),
            ],
          ],
        ),
      );
    },
  );
}

/// 顶部圆形玻璃图标钮：黑 40% 圆底 + 白细描边 + 白图标（短剧之家标志件）。
class V3CircleButton extends StatelessWidget {
  const V3CircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = V3.headerCircleSize,
    this.focusNode,
  });
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final double size;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final button = V3Pressable(
      focusNode: focusNode,
      focusRadius: 999,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: V3.circleButton,
          shape: BoxShape.circle,
          border: Border.all(color: V3.glassCardBorder),
        ),
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, size: size * 0.5, color: Colors.white),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// 按压缩放（规范 1.5：手机按压缩放 0.97，150ms）；
/// 电视/键盘焦点：放大 1.05 + 白色描边光晕，确认键触发。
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
      // 长按连发不重复激活，只认 KeyDown。
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.gameButtonA ||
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
                  ? const BorderSide(color: Colors.white, width: V3.focusStroke)
                  : BorderSide.none,
            ),
            shadows: _focused
                ? [
                    BoxShadow(
                      color: Colors.white.withValues(
                        alpha: V3.focusGlowAlpha * 0.55,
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
