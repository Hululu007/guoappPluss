import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';

/// 桌面窗口标题栏跟随应用主题：V3 是暖黑底，系统浅色时原生
/// 标题栏一整条白与界面不协调。深浅 + 底色/字色一起同步，
/// 原版浅色主题时则回到浅色标题栏。
(Brightness, Color, Color)? _synced;

void syncWindowTitleBar(Brightness brightness, Color caption, Color text) {
  if (kIsWeb) return;
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.windows &&
      platform != TargetPlatform.macOS &&
      platform != TargetPlatform.linux) {
    return;
  }
  final key = (brightness, caption, text);
  if (_synced == key) return;
  _synced = key;
  unawaited(() async {
    try {
      await windowManager.setBrightness(brightness);
      await windowManager.setBackgroundColor(caption);
      if (platform == TargetPlatform.windows) {
        await AppDevice.channel.invokeMethod<void>('setTitleBarTheme', {
          'dark': brightness == Brightness.dark,
          'caption': caption.toARGB32(),
          'text': text.toARGB32(),
        });
      }
    } catch (_) {
      // 标题栏配色失败不影响使用，下次主题变化再试。
      if (_synced == key) _synced = null;
    }
  }());
}
