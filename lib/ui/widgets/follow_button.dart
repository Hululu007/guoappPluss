import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../theme/motion.dart';
import '../theme/app_skin.dart';
import '../theme/glass_surface.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';
import 'group_card.dart';
import 'motion/motion_widgets.dart';

Future<void> _toggle(BuildContext context, LocalStore store, Drama drama) =>
    store.toggleFavorite(drama).catchError((Object failure) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    });

Future<void> quickFollow(
  BuildContext context,
  LocalStore store,
  Drama drama,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final followed = store.isFavorite(drama.id);
  try {
    await store.toggleFavorite(drama);
  } catch (failure) {
    messenger.showSnackBar(SnackBar(content: Text('$failure')));
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        persist: false,
        content: Text(
          followed
              ? tr('已取消追剧「{0}」', [drama.title])
              : tr('已追剧「{0}」', [drama.title]),
        ),
        action: SnackBarAction(
          label: tr('撤销'),
          onPressed: () => store
              .toggleFavorite(drama)
              .catchError(
                (Object failure) =>
                    messenger.showSnackBar(SnackBar(content: Text('$failure'))),
              ),
        ),
      ),
    );
}

/// 列表快速追剧小胶囊（海报卡浮层 / 行尾共用）：六键闭环的
/// 确认键在此切换追剧，不进详情。空格/回车走按钮自带激活，
/// select/gameButtonA（遥控 OK）在此补齐且不连发——全局
/// ActivateIntent 映射在外层，内层先接住不会双触发。
/// 聚焦白细边走 [FocusRing]，与全站焦点口径一致。
class FollowCapsuleButton extends StatelessWidget {
  const FollowCapsuleButton({
    super.key,
    required this.followed,
    required this.onPressed,
    this.focusNode,
  });
  final bool followed;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
          onPressed,
      const SingleActivator(
        LogicalKeyboardKey.gameButtonA,
        includeRepeats: false,
      ): onPressed,
    },
    child: FocusRing(
      radius: 999,
      child: FilledButton.icon(
        key: const ValueKey('quick-follow-button'),
        focusNode: focusNode,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          // 已追剧 = 白胶囊黑字；未追 = 深色半透明底白字，
          // 压在海报上与行尾暗底上都可读。
          backgroundColor: followed ? V3.pillWhite : const Color(0xB3000000),
          foregroundColor: followed ? V3.onPillWhite : Colors.white,
          side: BorderSide(
            color: followed
                ? Colors.transparent
                : Colors.white.withValues(alpha: 0.38),
          ),
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          iconSize: 16,
          textStyle: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
        ),
        icon: Icon(
          followed ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
        ),
        label: Text(followed ? tr('已追剧') : tr('加入追剧')),
      ),
    ),
  );
}

class FollowPill extends StatelessWidget {
  const FollowPill({
    super.key,
    required this.store,
    required this.drama,
    this.height = 40,
    this.radius,
    this.onToggled,
    this.focusNode,
  });
  final LocalStore store;
  final Drama drama;
  final double height;
  final double? radius;
  final VoidCallback? onToggled;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      final corner = radius ?? height / 2;
      final skin = appSkinOf(context);
      final dark = glassDarkOf(context);
      return FocusRing(
        radius: corner,
        child: FilledButton.tonalIcon(
          key: const ValueKey('follow-toggle'),
          focusNode: focusNode,
          onPressed: () {
            _toggle(context, store, drama);
            onToggled?.call();
          },
          style: FilledButton.styleFrom(
            // 已追剧 = 白胶囊黑字；未追 = 玻璃胶囊。点击真实切换追剧状态。
            backgroundColor: followed
                ? GlassButtonTokens.primaryFill(
                    dark ? Brightness.dark : Brightness.light,
                  )
                : (dark ? V3.glassCard : skin.chipFill.withValues(alpha: 0.62)),
            foregroundColor: followed
                ? GlassButtonTokens.primaryForeground(
                    dark ? Brightness.dark : Brightness.light,
                  )
                : (dark ? V3.textPrimary : skin.primaryText),
            side: BorderSide(
              color: followed
                  ? GlassButtonTokens.primaryBorder(
                      dark ? Brightness.dark : Brightness.light,
                    )
                  : (dark ? V3.glassCardBorder : skin.border),
            ),
            minimumSize: Size(0, height),
            padding: EdgeInsets.fromLTRB(height / 4, 0, height * 0.35, 0),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(corner),
            ),
            iconSize: height * 0.45,
            textStyle: TextStyle(
              fontSize: height >= 44 ? 15 : 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          icon: ToggleIconSwitcher(
            child: Icon(
              followed ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              key: ValueKey(followed),
            ),
          ),
          label: Stack(
            alignment: Alignment.center,
            children: [
              Visibility(
                visible: false,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Text(tr('已追剧')),
              ),
              FadeSwitcher(
                duration: Motion.short,
                child: Text(
                  followed ? tr('已追剧') : tr('追剧'),
                  key: ValueKey(followed),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class FollowIcon extends StatelessWidget {
  const FollowIcon({
    super.key,
    required this.store,
    required this.drama,
    required this.color,
    required this.activeColor,
    this.size = 24,
    this.extent = 48,
  });
  final LocalStore store;
  final Drama drama;
  final Color color;
  final Color activeColor;
  final double size;
  final double extent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      return Semantics(
        label: followed ? tr('已追剧，轻点取消') : tr('追剧'),
        button: true,
        excludeSemantics: true,
        child: IconButton(
          key: const ValueKey('follow-toggle'),
          onPressed: () => _toggle(context, store, drama),
          style: IconButton.styleFrom(fixedSize: Size.square(extent)),
          icon: ToggleIconSwitcher(
            child: Icon(
              followed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
              key: ValueKey(followed),
              size: size,
              color: followed ? activeColor : color,
            ),
          ),
        ),
      );
    },
  );
}
