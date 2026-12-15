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

  /// 真无数据缓存 10 分钟；探测失败（网络瞬时错误）只缓存
  /// 15 秒就可重试，入口不因一次失败消失 10 分钟。
  Duration ttl = const Duration(minutes: 10);
}

const probeFailureTtl = Duration(seconds: 15);
const probeSuccessTtl = Duration(minutes: 10);

Duration probeTtlFor({required bool failed}) =>
    failed ? probeFailureTtl : probeSuccessTtl;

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
  final future = () async {
    try {
      switch (feature) {
        case SourceFeature.ranking:
          final boards = await repository.rankingBoards();
          return boards.any((board) => board.source == source);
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
          return results.any((v) => v);
      }
    } catch (_) {
      // 标记失败：短缓存，15 秒后重新探测。
      _probeCache[key]?.ttl = probeTtlFor(failed: true);
      return false;
    }
  }();
  _probeCache[key] = _ProbeEntry(future, DateTime.now());
  return future;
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
