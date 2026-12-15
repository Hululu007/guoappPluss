import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'app_permissions.dart';
import 'local_store.dart';
import 'reserve/reservation_book.dart';

/// 一条待提醒的追剧更新：新集或新季上线。
class FollowUpdateNotice {
  const FollowUpdateNotice({
    required this.key,
    required this.dramaId,
    required this.title,
    required this.body,
  });

  /// 去重键，同一剧同一新集/新季只提醒一次。
  final String key;

  /// 点击通知要打开的剧 id；新季提醒指向新季的剧 id。
  final String dramaId;
  final String title;
  final String body;
}

/// 追剧更新本地通知。
///
/// 项目里没有 flutter_local_notifications，下载通知走的是前台服务，
/// 因此这里走安卓原生通知通道（独立渠道「追剧更新」），不引入新依赖。
/// 非安卓平台没有系统通知实现，只做去重落盘，更新仍在追剧页以角标呈现。
class FollowNotifier {
  FollowNotifier(this._preferences, {MethodChannel? channel, bool? supported})
    : _channel = channel ?? const MethodChannel('duanju/notifications'),
      _supported = supported ?? Platform.isAndroid;

  static const _seenKey = 'followNotifiedKeys';
  static const _seededKey = 'followNotifiedSeeded';
  static const _maxSeen = 500;
  static const _maxPerRun = 5;

  final SharedPreferences _preferences;
  final MethodChannel _channel;
  final bool _supported;

  /// 传入当前全部未读更新，内部过滤已提醒过的并落盘去重。
  ///
  /// 首次运行只把现有未读记为已提醒（基线），避免功能上线时把历史积压
  /// 一次性全弹出来；开关关闭时同样静默记账，重新打开不会补弹旧更新。
  Future<void> notifyUpdates(
    List<FollowUpdateNotice> current, {
    required bool enabled,
  }) async {
    final seen = _preferences.getStringList(_seenKey)?.toSet() ?? <String>{};
    final seeded = _preferences.getBool(_seededKey) ?? false;
    final fresh = [
      for (final notice in current)
        if (!seen.contains(notice.key)) notice,
    ];
    if (fresh.isEmpty && seeded) return;
    if (!seeded || !enabled || !_supported) {
      await _remember(seen, fresh);
      return;
    }
    final shown = fresh.take(_maxPerRun).toList();
    var delivered = true;
    for (final notice in shown) {
      delivered = await _show(notice) && delivered;
    }
    if (fresh.length > shown.length) {
      delivered =
          await _show(
            FollowUpdateNotice(
              key: 'summary',
              dramaId: '',
              title: tr('追剧更新'),
              body: tr('还有 {0} 部追的剧有更新，点开追剧页看看', [fresh.length - shown.length]),
            ),
          ) &&
          delivered;
    }
    // 通知权限被拒等发送失败时不记账，下次检查再试；其余情况落盘去重。
    if (delivered) await _remember(seen, fresh);
  }

  Future<void> _remember(
    Set<String> seen,
    List<FollowUpdateNotice> fresh,
  ) async {
    seen.addAll(fresh.map((notice) => notice.key));
    final kept = seen.length <= _maxSeen
        ? seen.toList()
        : seen.toList().sublist(seen.length - _maxSeen);
    await _preferences.setStringList(_seenKey, kept);
    await _preferences.setBool(_seededKey, true);
  }

  Future<bool> _show(FollowUpdateNotice notice) async {
    try {
      final shown = await _channel.invokeMethod<bool>('showFollowUpdate', {
        'id': notice.key.hashCode & 0x3fffffff,
        'title': notice.title,
        'body': notice.body,
        'dramaId': notice.dramaId,
      });
      return shown ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 把带预计上线日期的预约同步成系统定时提醒（安卓 AlarmManager）。
  ///
  /// App 被杀/手机重启后追剧检查跑不了，预计日期到日提醒必须靠系统
  /// 闹钟：原生侧落盘清单、开机重排，到点直接发通知。通知 id 与
  /// 应用内到日提醒共用同一去重键，两条路都触发也只显示一条。
  /// [enabled] 关闭时清空已排提醒。
  Future<void> syncReservationReminders(
    List<WatchReservation> active, {
    required bool enabled,
    DateTime? now,
  }) async {
    if (!_supported) return;
    final at = now ?? DateTime.now();
    final items = <Map<String, Object>>[];
    if (enabled) {
      for (final item in active) {
        final expected = item.expectedDate;
        if (expected == null) continue;
        // 预计日当天上午 10 点提醒；已过点的不排，应用内检查会补。
        final fireAt = DateTime(
          expected.year,
          expected.month,
          expected.day,
          10,
        );
        if (!fireAt.isAfter(at)) continue;
        final day = DateTime(expected.year, expected.month, expected.day);
        final key = 'reserve|${item.id}|expected:${day.toIso8601String()}';
        items.add({
          'id': key.hashCode & 0x3fffffff,
          'title': item.drama.title,
          'body': tr('你预约的剧预计今天上线，去看看更新了没'),
          'dramaId': item.id,
          'atMillis': fireAt.millisecondsSinceEpoch,
        });
      }
    }
    try {
      await _channel.invokeMethod<void>('scheduleReservations', {
        'items': items,
      });
    } catch (_) {}
  }

  /// 预约动作发生后调用：同步定时提醒；新预约时顺带申请通知权限
  /// （用户刚明确表达想被提醒，这时弹权限框最合理，只弹一次）。
  /// 设置里主动打开提醒开关传 [forcePermission]，允许再申请。
  static Future<void> syncReservations(
    LocalStore store, {
    bool requestPermission = false,
    bool forcePermission = false,
  }) async {
    if (!Platform.isAndroid) return;
    final notifier = FollowNotifier(store.preferences);
    if (requestPermission && store.followNotifications) {
      await AppPermissions.requestWhenNeeded(
        AppPermission.notifications,
        force: forcePermission,
      );
    }
    // 无痕站源的预约不排系统闹钟：通知标题会带剧名，
    // 与追剧更新通知跳过无痕站源一致（账本条目保留，关无痕后恢复）。
    final active = ReservationBook(
      store.preferences,
      profileId: store.profile.id,
    ).active.where((item) => !store.isIncognito(item.drama.source)).toList();
    await notifier.syncReservationReminders(
      active,
      enabled: store.followNotifications,
    );
  }

  /// 取走点击通知带入的剧 id（冷启动与热启动都走这里），没有则返回 null。
  static Future<String?> takePendingDramaId() async {
    if (!Platform.isAndroid) return null;
    try {
      const channel = MethodChannel('duanju/notifications');
      final id = await channel.invokeMethod<String>('takePendingFollow');
      return id == null || id.isEmpty ? null : id;
    } catch (_) {
      return null;
    }
  }
}
