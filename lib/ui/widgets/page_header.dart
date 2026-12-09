import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import 'bar_button.dart';
import 'group_card.dart';

class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.onTitleTap,
    this.titleTooltip,
  });
  final String title;
  final List<Widget> actions;
  final VoidCallback? onTitleTap;
  final String? titleTooltip;

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
      child: SizedBox(
        height: AppScope.formFactorOf(context) == FormFactor.phone ? 56 : 64,
        child: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                button: onTitleTap != null,
                child: Tooltip(
                  message: titleTooltip ?? '',
                  child: InkWell(
                    onTap: onTitleTap,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 4,
                      ),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          color: dark
                              ? V3.textPrimary
                              : appSkinOf(context).primaryText,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// 子页顶栏：圆形返回钮 + 粗标题（短剧之家子页形态），替代默认 AppBar。
/// 返回钮真实执行 [onBack]，不传则 Navigator.maybePop；无可返回路由时不显示。
/// TV 上返回钮可聚焦（FocusRing 在 BarButton 内），遥控确认键触发。
class GlassAppBar extends StatelessWidget implements PreferredSizeWidget {
  const GlassAppBar({
    super.key,
    required this.title,
    this.actions = const [],
    this.onBack,
    this.showBack = true,
  });
  final String title;
  final List<Widget> actions;
  final VoidCallback? onBack;
  final bool showBack;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    final dark = glassDarkOf(context);
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    return SafeArea(
      bottom: false,
      child: SizedBox(
        height: 64,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            spacing: 12,
            children: [
              if (showBack && (onBack != null || canPop))
                BarButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: tr('返回'),
                  onPressed: onBack ?? () => Navigator.maybePop(context),
                ),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      color: dark
                          ? V3.textPrimary
                          : appSkinOf(context).primaryText,
                    ),
                  ),
                ),
              ),
              ...actions,
            ],
          ),
        ),
      ),
    );
  }
}
