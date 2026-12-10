import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'ui/widgets/focus_ring.dart';

/// 糖果用到的系统权限，统一从这里申请，不再各功能自己弹各的：
/// - [microphone] 小智语音输入；
/// - [notifications] 追剧更新、下载完成、播放控制提醒；
/// - [storage] 旧系统读写下载目录；新系统是「全部文件访问」
///   （热加载扫描 Download/Candy/modules），只能去系统设置开。
/// 安装未知应用是更新流程的专用权限，仍在更新弹窗里申请并续办。
enum AppPermission { microphone, notifications, storage }

class AppPermissions {
  static const channel = MethodChannel('duanju/permissions');
  static const _startupKey = 'permissions.startupRequested.v1';

  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// 当前授予状态；非安卓返回全 true（桌面/iOS 不走这套申请）。
  static Future<Map<AppPermission, bool>> status() async {
    if (!supported) {
      return {for (final permission in AppPermission.values) permission: true};
    }
    try {
      final data = await channel.invokeMapMethod<String, dynamic>('status');
      return {
        for (final permission in AppPermission.values)
          permission: data?[permission.name] == true,
      };
    } catch (_) {
      return {for (final permission in AppPermission.values) permission: false};
    }
  }

  static Future<bool> granted(AppPermission permission) async =>
      (await status())[permission] ?? false;

  /// 直接弹系统申请框（已授予/本系统不适用的原生侧自动跳过），
  /// 返回申请后的状态。存储在新系统弹不了框，只回当前状态。
  static Future<Map<AppPermission, bool>> request(
    List<AppPermission> permissions,
  ) async {
    if (!supported) return status();
    try {
      final data = await channel.invokeMapMethod<String, dynamic>('request', {
        'names': [for (final permission in permissions) permission.name],
      });
      return {
        for (final permission in AppPermission.values)
          permission: data?[permission.name] == true,
      };
    } catch (_) {
      return status();
    }
  }

  /// 首次启动把涉及的权限一次申请齐（麦克风+通知+存储），之后不再
  /// 启动就弹；没给的在使用到对应功能时再申请。电视盒子不弹
  /// （多半没麦克风、遥控操作弹窗别扭），用时照样能申请。
  static Future<void> requestOnStartupOnce({required bool television}) async {
    if (!supported || television) return;
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_startupKey) == true) return;
    // 先落标记：申请框里杀进程也不至于每次启动都弹。
    await preferences.setBool(_startupKey, true);
    // 等首页先露出来再弹，别盖住启动画面。
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await request(AppPermission.values);
  }

  /// 使用时确保权限到位，拿到才返回 true，调用方接着办原来的事：
  /// 已授予直接过；没授予先弹系统框；还不给（或存储要去设置开）
  /// 就说明用途并引导去系统设置，用户授权返回软件后自动复查，
  /// 给了就继续，不用再点一次。
  static Future<bool> ensure(
    BuildContext context,
    AppPermission permission, {
    required String title,
    required String reason,
  }) async {
    if (!supported) return true;
    if (await granted(permission)) return true;
    final after = await request([permission]);
    if (after[permission] == true) return true;
    if (!context.mounted) return false;
    final open = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr(title)),
        content: Text(tr(reason)),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('稍后再说')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('去开启')),
            ),
          ),
        ],
      ),
    );
    if (open != true) return false;
    try {
      await channel.invokeMethod<bool>(
        permission == AppPermission.storage
            ? 'openAllFilesSettings'
            : 'openAppSettings',
      );
    } catch (_) {
      return false;
    }
    await waitForResume();
    return granted(permission);
  }

  /// 等应用从系统设置回到前台。设置页没打开成（没切后台）时
  /// 短暂等待后也返回，让调用方复查状态而不是一直挂着。
  static Future<void> waitForResume() {
    final completer = Completer<void>();
    var leftForeground = false;
    late final _ResumeObserver observer;
    void finish() {
      if (completer.isCompleted) return;
      WidgetsBinding.instance.removeObserver(observer);
      completer.complete();
    }

    observer = _ResumeObserver((state) {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.inactive ||
          state == AppLifecycleState.hidden) {
        leftForeground = true;
      } else if (state == AppLifecycleState.resumed && leftForeground) {
        finish();
      }
    });
    WidgetsBinding.instance.addObserver(observer);
    Timer(const Duration(milliseconds: 1200), () {
      if (!leftForeground) finish();
    });
    return completer.future;
  }
}

class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this.onState);
  final void Function(AppLifecycleState state) onState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onState(state);
}

/// 小智语音输入：系统语音识别转文字（安卓），识别结果直接当一句话
/// 发给小智。事件经同一条权限通道回来。
class SpeechInput {
  static void Function(String type, String text, int code)? _onEvent;
  static var _handlerInstalled = false;

  static bool get supported => AppPermissions.supported;

  static Future<bool> available() async {
    if (!supported) return false;
    try {
      return await AppPermissions.channel.invokeMethod<bool>(
            'speechAvailable',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 开始听。type: ready/begin/partial/final/error/end；
  /// partial/final 的 text 是识别文字，error 的 code 是系统错误码。
  static Future<void> start(
    void Function(String type, String text, int code) onEvent,
  ) async {
    _onEvent = onEvent;
    if (!_handlerInstalled) {
      _handlerInstalled = true;
      AppPermissions.channel.setMethodCallHandler((call) async {
        if (call.method == 'speechEvent') {
          final args = call.arguments as Map? ?? const {};
          _onEvent?.call(
            args['type'] as String? ?? '',
            args['text'] as String? ?? '',
            (args['code'] as num?)?.toInt() ?? 0,
          );
        }
        return null;
      });
    }
    await AppPermissions.channel.invokeMethod<bool>('startSpeech', {
      'language': englishActive ? 'en-US' : 'zh-CN',
    });
  }

  static Future<void> stop() async {
    try {
      await AppPermissions.channel.invokeMethod<void>('stopSpeech');
    } catch (_) {}
  }

  static Future<void> cancel() async {
    _onEvent = null;
    try {
      await AppPermissions.channel.invokeMethod<void>('cancelSpeech');
    } catch (_) {}
  }

  /// 系统识别错误码翻成人话；返回空串表示不用提示（如用户自己停的）。
  static String errorMessage(int code) => switch (code) {
    // ERROR_NO_MATCH / ERROR_SPEECH_TIMEOUT：没听清
    7 || 6 => tr('没听清，再说一遍试试'),
    // ERROR_INSUFFICIENT_PERMISSIONS
    9 => tr('还没有麦克风权限，点麦克风按钮授权后就能说话'),
    // ERROR_RECOGNIZER_BUSY
    8 => tr('语音识别正忙，稍等一下再试'),
    // ERROR_NETWORK / ERROR_NETWORK_TIMEOUT / ERROR_SERVER
    2 || 1 || 4 => tr('语音识别服务连不上，检查网络或先打字'),
    // ERROR_AUDIO
    3 => tr('麦克风没声音，检查一下是不是被别的软件占着'),
    _ => tr('语音识别没成功，先打字也行'),
  };
}
