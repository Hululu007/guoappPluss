import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 糖果用到的系统权限，统一从这里申请，不再各功能自己弹各的：
/// - [notifications] 追剧更新、下载完成、播放控制提醒；
/// - [storage] 旧系统读写下载目录；新系统是「全部文件访问」
///   （热加载扫描 Download/Candy/modules），只能去系统设置开。
/// 安装未知应用是更新流程的专用权限，仍在更新弹窗里申请并续办。
/// [microphone] 只在小智长按说话时按需申请，不进启动批量申请。
enum AppPermission { notifications, storage, microphone }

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

  /// 直接弹系统申请框（已授予/本系统不适用的原生侧自动跳过），
  /// 返回申请后的状态。存储在新系统弹不了框，只回当前状态，
  /// 由模块页引导去系统设置开。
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

  /// 首次启动把涉及的权限一次申请齐（通知+存储），之后不再
  /// 启动就弹；没给的之后可在系统设置里开，存储（全部文件访问）
  /// 在模块页另有设置引导。电视盒子不弹（遥控操作弹窗别扭）。
  static Future<void> requestOnStartupOnce({required bool television}) async {
    if (!supported || television) return;
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_startupKey) == true) return;
    // 先落标记：申请框里杀进程也不至于每次启动都弹。
    await preferences.setBool(_startupKey, true);
    // 等首页先露出来再弹，别盖住启动画面。
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await request(const [AppPermission.notifications, AppPermission.storage]);
  }

  /// 麦克风是否被永久拒绝（问过且系统不再弹框）：只能去系统设置开。
  static Future<bool> microphonePermanent() async {
    if (!supported) return false;
    try {
      final data = await channel.invokeMapMethod<String, dynamic>('status');
      return data?['microphonePermanent'] == true;
    } catch (_) {
      return false;
    }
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
