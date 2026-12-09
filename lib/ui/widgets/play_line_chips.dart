import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../v3/v3_chips.dart';
import '../v3/v3_tokens.dart';
import 'focus_ring.dart';

/// 播放线路（子片源）切换 chips：玻璃胶囊横滑，选中紫蓝渐变。
/// 线路不足两条时不渲染。
class PlayLineChips extends StatelessWidget {
  const PlayLineChips({
    super.key,
    required this.lines,
    required this.currentId,
    required this.onSelected,
    this.showLabel = true,
  });

  final List<PlayLine> lines;
  final String currentId;
  final ValueChanged<String> onSelected;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    if (lines.length < 2) return const SizedBox.shrink();
    return Row(
      children: [
        if (showLabel) ...[
          Text(
            tr('线路'),
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: V3.textSecondary,
            ),
          ),
          const SizedBox(width: V3.chipGap),
        ],
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final line in lines) ...[
                  _chip(line),
                  const SizedBox(width: V3.chipGap),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _chip(PlayLine line) {
    final selected = line.id == currentId;
    return FocusRing(
      radius: V3.radiusChip,
      child: V3Chip(
        label: line.name,
        selected: selected,
        onTap: () => onSelected(line.id),
      ),
    );
  }
}
