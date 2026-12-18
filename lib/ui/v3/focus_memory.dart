import 'package:flutter/material.dart';

import '../widgets/focus_ring.dart' show focusNodeAttached;

/// TV 焦点记忆（借鉴 ArcaneTV HomeFocusMemory / HomeRowFocusMemory 思路）：
/// 记住每行最后聚焦的卡片与行横滑位置，进详情再返回、上下切行再回来，
/// 焦点与位置都不丢，不用从头方向键找。
///
/// 记忆只活在进程内（不落盘）：站源切换后旧 key 自然失效，
/// 条目数有上限防无限增长。
class TvFocusMemory {
  TvFocusMemory._();

  static const _maxEntries = 64;

  /// scope（行标题/页面）→ 最后聚焦条目的 key（如剧 id）。
  static final _focused = <String, String>{};

  /// scope → 行横滑偏移。
  static final _offsets = <String, double>{};

  /// 各卡片的 FocusNode 池，key 为 `scope:itemKey`，返回页面时按它还焦。
  static final _nodes = <String, FocusNode>{};

  static void record(String scope, String itemKey) {
    _focused.remove(scope);
    _focused[scope] = itemKey;
    if (_focused.length > _maxEntries) {
      _focused.remove(_focused.keys.first);
    }
  }

  static String? recall(String scope) => _focused[scope];

  static void recordOffset(String scope, double offset) {
    _offsets.remove(scope);
    _offsets[scope] = offset;
    if (_offsets.length > _maxEntries) {
      _offsets.remove(_offsets.keys.first);
    }
  }

  static double offsetOf(String scope) => _offsets[scope] ?? 0;

  /// 取（或建）某卡片的 FocusNode。节点随记忆池常驻，
  /// 卡片被回收重建后仍是同一节点，还焦才找得到。
  static FocusNode nodeFor(String scope, String itemKey) {
    final key = '$scope:$itemKey';
    final existing = _nodes.remove(key);
    if (existing != null) {
      _nodes[key] = existing;
      return existing;
    }
    final node = FocusNode(debugLabel: key);
    _nodes[key] = node;
    // 超上限时从最旧的开始回收已脱离构建树且未聚焦的节点；
    // 只看队首的话，队首一旦聚焦就再也回收不了，池子无限增长。
    // 还挂在树上的节点不能 dispose（卡片仍在用），宁可暂时超上限。
    while (_nodes.length > _maxEntries * 4) {
      String? victim;
      for (final entry in _nodes.entries) {
        if (entry.key == key) continue;
        if (!entry.value.hasFocus && !focusNodeAttached(entry.value)) {
          victim = entry.key;
          break;
        }
      }
      if (victim == null) break;
      _nodes.remove(victim)?.dispose();
    }
    return node;
  }

  /// 还焦到某行最后聚焦的卡片；成功返回 true。
  /// 卡片不在当前构建树里（如数据已换）时返回 false，调用方走默认落点。
  static bool restore(String scope) {
    final itemKey = _focused[scope];
    if (itemKey == null) return false;
    final node = _nodes['$scope:$itemKey'];
    if (!focusNodeAttached(node) || !node!.canRequestFocus) {
      return false;
    }
    node.requestFocus();
    final box = node.context?.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
    }
    return true;
  }
}
