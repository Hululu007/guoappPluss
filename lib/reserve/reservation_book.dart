import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

/// 云预约 / 下一季预约的本机账本。
///
/// 没有自有服务器：预约条目存本机（按用户隔离），预约时同时加入追剧，
/// 由既有追剧更新检查（FollowUpdater，30 分钟一轮 + 打开追剧页触发）
/// 发现新集/新季并走本地通知提醒。条目带 updatedAt 与 cancelled，
/// 同一部剧取最新一次操作，之后接入同步码合并时不会互相打架。
class WatchReservation {
  const WatchReservation({
    required this.drama,
    this.note = '',
    this.expectedDate,
    required this.createdAt,
    required this.updatedAt,
    this.cancelled = false,
  });

  final Drama drama;

  /// 备注，如「等下一季」「完结再看」。
  final String note;

  /// 预计上线日期（可空）；到日仍未更新时提醒一次。
  final DateTime? expectedDate;

  final DateTime createdAt;
  final DateTime updatedAt;
  final bool cancelled;

  String get id => drama.id;

  WatchReservation copyWith({
    Drama? drama,
    String? note,
    DateTime? expectedDate,
    bool clearExpectedDate = false,
    DateTime? updatedAt,
    bool? cancelled,
  }) => WatchReservation(
    drama: drama ?? this.drama,
    note: note ?? this.note,
    expectedDate: clearExpectedDate ? null : expectedDate ?? this.expectedDate,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    cancelled: cancelled ?? this.cancelled,
  );

  Map<String, dynamic> toJson() => {
    'drama': drama.toJson(),
    'note': note,
    if (expectedDate != null) 'expectedDate': expectedDate!.toIso8601String(),
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'cancelled': cancelled,
  };

  static WatchReservation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final dramaRaw = json['drama'];
    if (dramaRaw is! Map) return null;
    final drama = Drama.fromJson(Map<String, dynamic>.from(dramaRaw));
    if (drama.id.isEmpty) return null;
    final now = DateTime.now();
    return WatchReservation(
      drama: drama,
      note: json['note'] as String? ?? '',
      expectedDate: DateTime.tryParse(json['expectedDate']?.toString() ?? ''),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ?? now,
      cancelled: json['cancelled'] == true,
    );
  }
}

class ReservationBook {
  ReservationBook(this._preferences, {required this.profileId});

  final SharedPreferences _preferences;
  final String profileId;

  String get _key => 'reservations.v1.$profileId';

  List<WatchReservation> get all {
    final raw = _preferences.getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (WatchReservation.fromJson(item) case final parsed?) parsed,
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 未取消的预约，按最近操作降序。
  List<WatchReservation> get active {
    final list = all.where((item) => !item.cancelled).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  WatchReservation? find(String dramaId) {
    for (final item in all) {
      if (item.id == dramaId) return item;
    }
    return null;
  }

  bool isReserved(String dramaId) => find(dramaId)?.cancelled == false;

  /// 整体替换账本（编辑备注/日期、同步合并后落盘用）。
  Future<void> replaceAll(List<WatchReservation> items) => _save(items);

  Future<void> _save(List<WatchReservation> items) => _preferences.setString(
    _key,
    jsonEncode([for (final item in items) item.toJson()]),
  );

  /// 预约（或刷新已有预约的封面/备注/预计日期）。
  Future<WatchReservation> reserve(
    Drama drama, {
    String note = '',
    DateTime? expectedDate,
  }) async {
    final now = DateTime.now();
    final existing = find(drama.id);
    // 已过期的预计日期不记：记了到日提醒会立刻误触发。
    final futureExpected = expectedDate != null && expectedDate.isAfter(now)
        ? expectedDate
        : null;
    final next = WatchReservation(
      drama: drama,
      note: note.isNotEmpty ? note : existing?.note ?? '',
      expectedDate: futureExpected ?? existing?.expectedDate,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    await _save([
      for (final item in all)
        if (item.id != drama.id) item,
      next,
    ]);
    return next;
  }

  /// 取消预约：保留墓碑条目（cancelled），供日后多端合并。
  /// 不动追剧状态——取消预约不等于取消追剧。
  Future<void> cancel(String dramaId) async {
    final existing = find(dramaId);
    if (existing == null || existing.cancelled) return;
    await _save([
      for (final item in all)
        if (item.id == dramaId)
          item.copyWith(cancelled: true, updatedAt: DateTime.now())
        else
          item,
    ]);
  }

  /// 合并另一份账本（同步用）：同剧取 updatedAt 更新的一条。
  static List<WatchReservation> merge(
    List<WatchReservation> local,
    List<WatchReservation> remote,
  ) {
    final byId = <String, WatchReservation>{};
    for (final item in [...local, ...remote]) {
      final current = byId[item.id];
      if (current == null || item.updatedAt.isAfter(current.updatedAt)) {
        byId[item.id] = item;
      }
    }
    return byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }
}
