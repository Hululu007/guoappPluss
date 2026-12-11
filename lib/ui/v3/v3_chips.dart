import 'package:flutter/material.dart';

import 'squircle.dart';
import 'v3_tokens.dart';

/// 胶囊 Chip（借鉴 ArcaneTV FocusPill / DetailsInlineSourceChip 的
/// 状态分层思路）：选中态与焦点态是两件事——
/// 选中 = 白底黑字（不对勾，选中不改变胶囊宽度）；焦点 = 白描边 + 放大。
/// 片源、清晰度、分类等单选胶囊统一走这里。
class V3Chip extends StatelessWidget {
  const V3Chip({
    super.key,
    required this.label,
    required this.selected,
    this.focused = false,
    this.onTap,
    this.television = false,
    this.showCheck = false,
  });

  final String label;
  final bool selected;

  /// 遥控焦点停留（电视面板的虚拟焦点用；真实焦点由外层 FocusRing 画）。
  final bool focused;
  final VoidCallback? onTap;
  final bool television;
  final bool showCheck;

  @override
  Widget build(BuildContext context) {
    final chip = AnimatedScale(
      scale: focused ? 1.08 : 1,
      duration: V3.short,
      curve: V3.ease,
      child: AnimatedContainer(
        duration: V3.short,
        curve: V3.ease,
        height: television ? V3.chipHeightTv : V3.chipHeight,
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(
          horizontal: television ? V3.chipPaddingHTv : V3.chipPaddingH,
        ),
        decoration: ShapeDecoration(
          color: selected
              ? V3.pillWhite
              : Colors.white.withValues(alpha: V3.opacityChipIdle),
          shape: SquircleBorder(
            radius: V3.radiusChip,
            side: focused
                ? const BorderSide(color: Colors.white, width: V3.focusStroke)
                : BorderSide(
                    color: selected
                        ? Colors.transparent
                        : Colors.white.withValues(alpha: V3.opacityChipBorder),
                  ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected && showCheck) ...[
              Icon(
                Icons.check_rounded,
                size: television ? 15 : 13,
                color: V3.onPillWhite,
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: television ? V3.fontChipTv : V3.fontChip,
                fontWeight: FontWeight.w600,
                color: selected
                    ? V3.onPillWhite
                    : Colors.white.withValues(alpha: 0.85),
              ),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      label: label,
      selected: selected,
      button: onTap != null,
      excludeSemantics: true,
      child: onTap == null ? chip : GestureDetector(onTap: onTap, child: chip),
    );
  }
}
