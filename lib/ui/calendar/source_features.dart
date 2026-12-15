import 'dart:async';

import 'package:flutter/material.dart';

import '../../local_store.dart';
import '../../models.dart';
import '../../reserve/reservation_book.dart';
import '../app_scope.dart';

/// 站源能力探测：排行榜/新剧日历入口只在当前站源真有对应数据时出现，
/// 没有就隐藏，不留点进去空白的死键。切换站源自动重新探测。
enum SourceFeature { ranking, calendar }

class _ProbeEntry {
  _ProbeEntry(this.value, this.at);
  final Future<bool> value;
  final DateTime at;

  /// 探测到真数据缓存 10 分钟；空成功（接口通了但没数据）
  /// 只缓存 60 秒——空成功多是瞬时状态（站源刚切换、目录
  /// 暂时空回），缓存 10 分钟会让入口迟迟不出现；探测
  /// 失败（网络瞬时错误）只缓存 15 秒就可重试。
  Duration ttl = const Duration(minutes: 10);
}

const probeFailureTtl = Duration(seconds: 15);
const probeEmptyTtl = Duration(seconds: 60);
const probeSuccessTtl = Duration(minutes: 10);

Duration probeTtlFor({required bool failed, bool found = false}) => failed
    ? probeFailureTtl
    : found
    ? probeSuccessTtl
    : probeEmptyTtl;

final _probeCache = <String, _ProbeEntry>{};

bool _hasUsableDate(Drama drama) {
  final date = DateTime.tryParse(drama.onlineDate);
  if (date == null) return false;
  final now = DateTime.now();
  final diff = DateTime(
    date.year,
    date.month,
    date.day,
  ).difference(DateTime(now.year, now.month, now.day)).inDays;
  return diff >= -14 && diff <= 60;
}

Future<bool> probeSourceFeature(
  BuildContext context,
  LocalStore store,
  SourceFeature feature,
) {
  final source = store.source;
  // 追剧/预约是本机数据：有追剧或预约，日历的「我的追剧」段就有内容，
  // 与当前站源有没有日期数据无关，入口保留。
  if (feature == SourceFeature.calendar) {
    final book = ReservationBook(
      store.preferences,
      profileId: store.profile.id,
    );
    if (store.favoritesAll.isNotEmpty || book.active.isNotEmpty) {
      return Future.value(true);
    }
  }
  if (source.isEmpty) return Future.value(false);
  final key = '${feature.name}/$source';
  final cached = _probeCache[key];
  if (cached != null &&
      DateTime.now().difference(cached.at) < cached.ttl) {
    return cached.value;
  }
  final repository = AppScope.of(context).repository;
  // 先落缓存条目再跑探测：完成时按结果给本条目定 TTL，
  // 不靠事后按 key 回查（期间条目可能已被新一轮替换，
  // 旧结果的 TTL 不能写到新条目上）。
  final completer = Completer<bool>();
  final entry = _ProbeEntry(completer.future, DateTime.now());
  _probeCache[key] = entry;
  unawaited(() async {
    try {
      switch (feature) {
        case SourceFeature.ranking:
          final boards = await repository.rankingBoards();
          final found = boards.any((board) => board.source == source);
          entry.ttl = probeTtlFor(failed: false, found: found);
          completer.complete(found);
          return;
        case SourceFeature.calendar:
          final site = SourceSite.byId(source);
          final requests = <Future<bool>>[
            repository
                .catalog(source)
                .then((page) => page.items.any(_hasUsableDate)),
            if (site.recommends)
              repository
                  .recommendations(source, 'find_drama')
                  .then((page) => page.items.any(_hasUsableDate)),
            // 预约榜有真数据时日历「即将上线」段有内容，
            // 即使目录暂时没有带日期条目入口也不隐藏。
            repository.rankingBoards().then((boards) async {
              final candidates = [
                for (final board in boards)
                  if (board.source == source && board.isSubscribe) board,
              ];
              if (candidates.isEmpty) return false;
              final board = candidates.firstWhere(
                (b) => b.group == 'all',
                orElse: () => candidates.first,
              );
              final page = await repository.rankings(board);
              return page.items.isNotEmpty;
            }),
          ];
          var anyError = false;
          final results = await Future.wait(
            requests.map(
              (request) => request.then(
                (v) => v,
                onError: (_) {
                  anyError = true;
                  return false;
                },
              ),
            ),
          );
          if (!results.any((v) => v) && anyError) {
            throw StateError('probe failed');
          }
          final found = results.any((v) => v);
          entry.ttl = probeTtlFor(failed: false, found: found);
          completer.complete(found);
          return;
      }
    } catch (_) {
      // 标记失败：短缓存，15 秒后重新探测。
      entry.ttl = probeTtlFor(failed: true);
      completer.complete(false);
    }
  }());
  return completer.future;
}

/// 入口显隐门：探测为真才渲染 child，探测中/为假不占位。
/// 监听 store，切换站源、追剧变化后同步更新。
class SourceFeatureGate extends StatelessWidget {
  const SourceFeatureGate({
    super.key,
    required this.store,
    required this.feature,
    required this.child,
  });

  final LocalStore store;
  final SourceFeature feature;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => FutureBuilder<bool>(
        future: probeSourceFeature(context, store, feature),
        builder: (context, snapshot) =>
            snapshot.data == true ? child : const SizedBox.shrink(),
      ),
    );
  }
}
