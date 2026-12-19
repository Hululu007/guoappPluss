import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_device.dart';
import 'media_controls.dart';

const _preferenceKey = 'miniEdgeSnap';
const _pausePreferenceKey = 'miniEdgePause';

final miniEdgeSnap = ValueNotifier(false);
final miniEdgePause = ValueNotifier(false);
bool _pausedByEdge = false;

/// 原生贴边调用上限：resetAllSettings 在 store 写队列内
/// await 它，原生侧不回话会堵死整条队列（后续保存全排队）。
const miniEdgeSnapApplyTimeout = Duration(seconds: 2);

/// 带超时执行一次原生贴边调用，超时/报错都吞掉：
/// 贴边是增强功能，不能拖住设置保存与重置。
@visibleForTesting
Future<void> applyMiniEdgeSnapCall(
  Future<void> Function() call, {
  Duration timeout = miniEdgeSnapApplyTimeout,
}) async {
  try {
    await call().timeout(timeout);
  } catch (_) {}
}

Future<void> _apply(bool enabled) async {
  if (!Platform.isWindows) return;
  await applyMiniEdgeSnapCall(
    () => AppDevice.channel.invokeMethod<void>('setMiniEdgeSnap', {
      'enabled': enabled,
    }),
  );
}

Future<void> restoreMiniEdgeSnap() async {
  final preferences = await SharedPreferences.getInstance();
  miniEdgeSnap.value = preferences.getBool(_preferenceKey) ?? false;
  miniEdgePause.value = preferences.getBool(_pausePreferenceKey) ?? false;
  await _apply(miniEdgeSnap.value);
}

Future<void> setMiniEdgeSnap(bool enabled) async {
  miniEdgeSnap.value = enabled;
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(_preferenceKey, enabled);
  await _apply(enabled);
}

Future<void> setMiniEdgePause(bool enabled) async {
  miniEdgePause.value = enabled;
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(_pausePreferenceKey, enabled);
}

/// 重置全部设置时复位：通知器、落盘键与原生贴边一并关，
/// 否则设置已重置但小窗仍贴边隐藏、开关显示与实际不一致。
Future<void> resetMiniEdgeSnap() async {
  // 贴边隐藏正暂停着时重置：先恢复播放再清标记，
  // 否则开关已关、小窗不再贴边，播放却永远停在暂停态
  // （隐藏解除的 miniEdgeHidden(false) 也不会再来救）。
  if (_pausedByEdge) {
    _pausedByEdge = false;
    MediaControls.instance.play();
  }
  miniEdgeSnap.value = false;
  miniEdgePause.value = false;
  final preferences = await SharedPreferences.getInstance();
  await preferences.remove(_preferenceKey);
  await preferences.remove(_pausePreferenceKey);
  await _apply(false);
}

void handleMiniEdgeCall(MethodCall call) {
  if (call.method != 'miniEdgeHidden') return;
  final media = MediaControls.instance;
  if (call.arguments == true) {
    if (!miniEdgePause.value || !media.playing) return;
    _pausedByEdge = true;
    media.pause();
  } else if (_pausedByEdge) {
    _pausedByEdge = false;
    media.play();
  }
}
