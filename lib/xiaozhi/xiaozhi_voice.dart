import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app_permissions.dart';

/// 小智长按说话：安卓系统语音识别（原生 VoiceBridge，通道 duanju/voice）。
/// 非安卓无原生实现，[supported] 为 false，面板不显示麦克风按钮（打字降级）。
class XiaozhiVoice {
  static const _channel = MethodChannel('duanju/voice');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  void Function(double level)? onLevel;
  void Function(String text)? onPartial;
  void Function(String text)? onFinal;
  void Function(String message)? onError;

  bool _handlerInstalled = false;

  void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'event') return null;
      final event = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      switch (event['type']) {
        case 'level':
          onLevel?.call((event['level'] as num?)?.toDouble() ?? 0);
        case 'partial':
          onPartial?.call(event['text'] as String? ?? '');
        case 'final':
          onFinal?.call(event['text'] as String? ?? '');
        case 'error':
          onError?.call(event['message'] as String? ?? '语音识别失败');
      }
      return null;
    });
  }

  /// 权限闭环：已授权直接 true；未授权弹系统框；永久拒绝引导去
  /// 系统设置，回来复查。返回最终是否可用，失败原因走 [onDenied]。
  Future<bool> ensurePermission({
    required void Function(String message, bool goSettings) onDenied,
  }) async {
    if (!supported) {
      onDenied('当前设备不支持语音输入，打字也一样', false);
      return false;
    }
    var status = await AppPermissions.status();
    if (status[AppPermission.microphone] == true) return true;
    if (await AppPermissions.microphonePermanent()) {
      onDenied('麦克风权限被系统关了，去设置里打开后回来就能说', true);
      await AppPermissions.openAppSettings();
      await AppPermissions.waitForResume();
      status = await AppPermissions.status();
      if (status[AppPermission.microphone] == true) return true;
      onDenied('还没拿到麦克风权限，先打字吧', false);
      return false;
    }
    status = await AppPermissions.request(const [AppPermission.microphone]);
    if (status[AppPermission.microphone] == true) return true;
    onDenied('没给麦克风权限就听不见你说话，先打字吧', false);
    return false;
  }

  /// 开始识别。失败抛 [PlatformException]（no_permission/unavailable…）。
  Future<void> start() async {
    _installHandler();
    await _channel.invokeMethod<void>('start');
  }

  /// 松手：等引擎回最终结果（onFinal/onError）。
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  /// 上滑取消：直接丢弃，不回结果。
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {}
  }

  void dispose() {
    if (_handlerInstalled) _channel.setMethodCallHandler(null);
    _handlerInstalled = false;
    unawaited(cancel());
  }
}
