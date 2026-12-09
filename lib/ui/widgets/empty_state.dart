import 'package:flutter/material.dart';

import '../theme/app_skin.dart';
import '../v3/v3_tokens.dart';
import 'group_card.dart';

/// 全站空态：居中线性图标 + 17/600 标题 + 13 灰说明，不写多余文案。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final skin = appSkinOf(context);
    final dark = glassDarkOf(context);
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 40,
          vertical: compact ? 24 : 48,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: dark ? V3.glassCard : skin.chipFill,
                shape: BoxShape.circle,
                border: Border.all(
                  color: dark ? V3.glassCardBorder : skin.border,
                ),
              ),
              child: Icon(
                icon,
                size: 36,
                color: dark ? V3.textSecondary : skin.secondaryText,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.3,
                color: dark ? V3.textPrimary : skin.primaryText,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: dark ? V3.textTertiary : skin.tertiaryText,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}
