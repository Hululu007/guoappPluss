import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_device.dart';
import 'app_flavor.dart';

/// 糖果用到的系统权限，统一从这里申请，不再各功能自己弹各的：
/// - [notifications] 追剧更新、下载完成、播放控制提醒；
/// - [storage] 旧系统读写下载目录；新系统是「全部文件访问」
///   （热加载扫描 Download/Candy/modules），只能去系统设置开。
/// 安装未知应用是更新流程的专用权限，仍在更新弹窗里申请并续办。
enum AppPermission { notifications, storage }

class AppPermissions {
  static const channel = MethodChannel('duanju/permissions');

  /// 旧版首启一次申请齐的标记：老用户已经弹过，用时申请不再重弹。
  static const _startupKey = 'permissions.startupRequested.v1';
  static String _requestedKey(AppPermission permission) =>
      'permissions.requested.${permission.name}.v1';

  /// 测试注入：桌面测试机不是安卓，置 true 才能走通道逻辑。
  @visibleForTesting
  static bool? debugSupportedOverride;

  /// 测试注入：模拟电视形态。
  @visibleForTesting
  static bool? debugTelevisionOverride;

  /// 电视形态不弹系统权限框（遥控难操作、盒子多已预授权）：
  /// 只回当前状态，功能按未授权降级，不打扰观看。
  static bool get _television =>
      debugTelevisionOverride ??
      (isTelevisionFlavor || AppDevice.televisionMode);

  static bool get supported =>
      debugSupportedOverride ?? (!kIsWeb && Platform.isAndroid);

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

  /// 直接弹系统申请框（已授予/本系统不适用的原生侧自动跳过），
  /// 返回申请后的状态。存储在新系统弹不了框，只回当前状态，
  /// 由模块页引导去系统设置开。
  static Future<Map<AppPermission, bool>> request(
    List<AppPermission> permissions,
  ) async {
    if (!supported || _television) return status();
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

  /// 用时申请：首启不再弹权限框，用户第一次真正用到该功能时
  /// 才申请（通知=首次追剧/预约，存储=进热加载页签），且每项
  /// 只弹一次——已授予、已申请过（含旧版首启弹过）都直接返回
  /// 当前状态，不反复打扰。用户在设置里主动打开提醒开关时传
  /// [force]，明确意愿下允许再申请一次。返回申请后是否已授予。
  static Future<bool> requestWhenNeeded(
    AppPermission permission, {
    bool force = false,
  }) async {
    if (!supported) return true;
    // TV 不弹框也不落「已申请」标记：切回手机形态后
    // 用时申请照常，不被电视形态的一次跳过永久吞掉。
    if (_television) return (await status())[permission] ?? false;
    final preferences = await SharedPreferences.getInstance();
    if (!force &&
        (preferences.getBool(_requestedKey(permission)) == true ||
            preferences.getBool(_startupKey) == true)) {
      return (await status())[permission] ?? false;
    }
    if ((await status())[permission] == true) return true;
    // 先落标记：申请框里杀进程也不至于下次用时再弹。
    await preferences.setBool(_requestedKey(permission), true);
    final after = await request([permission]);
    return after[permission] ?? false;
  }

  /// 打开本应用系统设置页（永久拒绝后引导授权，回来复查状态）。
  static Future<void> openAppSettings() async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>('openAppSettings');
    } catch (_) {}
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
