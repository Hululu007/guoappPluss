import 'package:flutter/material.dart';

import '../app_language.dart';
import '../local_store.dart';
import '../models.dart';
import '../ui/app_scope.dart';
import '../ui/detail/detail_page.dart';
import '../ui/shell/app_shell.dart';
import '../ui/widgets/cover_image.dart';
import '../ui/widgets/focus_ring.dart';
import '../ui/widgets/group_card.dart';
import '../ui/widgets/page_header.dart';
import 'watch_log.dart';
import 'watch_stats.dart';

/// 观看统计页：总览、近 7 天、活跃日历、偏爱类型、活跃时段、看得最久。
/// 数据全部来自本地历史与每日日志，不联网。
class WatchStatsPage extends StatelessWidget {
  const WatchStatsPage({super.key, required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final stats = WatchStats.of(
            history: store.history,
            followingCount: store.favorites.length,
          );
          final log = WatchLog(store.preferences, profileId: store.profile.id);
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              PageHeader(title: tr('观看统计')),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    _overview(context, stats, log),
                    _recentWeek(context, log),
                    _calendar(context, log),
                    if (stats.categories.isNotEmpty)
                      _categories(context, stats),
                    _hours(context, stats),
                    if (stats.top.isNotEmpty) _top(context, stats),
                    Text(
                      tr('总时长按观看进度估算；每日时长从本功能上线起真实记录，之前的日子不补算。统计只存本机。'),
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _overview(BuildContext context, WatchStats stats, WatchLog log) {
    final cells = <({String value, String label})>[
      (
        value: formatWatchDuration(stats.estimatedSeconds),
        label: tr('累计观看（估算）'),
      ),
      (value: tr('{0} 部', [stats.dramaCount]), label: tr('看过的剧')),
      (value: tr('{0} 集', [stats.episodeCount]), label: tr('累计集数')),
      (value: tr('{0} 部', [stats.finishedCount]), label: tr('已看完')),
      (value: tr('{0} 部', [stats.followingCount]), label: tr('追剧中')),
      (value: tr('{0} 天', [log.streak()]), label: tr('连续观看')),
    ];
    return GroupCard(
      padding: const EdgeInsets.all(16),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 560 ? 3 : 2;
            final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 16,
              children: [
                for (final cell in cells)
                  SizedBox(
                    width: width,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          cell.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          cell.label,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _recentWeek(BuildContext context, WatchLog log) {
    final days = log.recentDays(7);
    final maxSeconds = days.fold(0, (m, d) => d.seconds > m ? d.seconds : m);
    final total = days.fold(0, (sum, d) => sum + d.seconds);
    final colors = Theme.of(context).colorScheme;
    const weekLabels = ['一', '二', '三', '四', '五', '六', '日'];
    return _Section(
      title: tr('近 7 天'),
      trailing: total > 0 ? formatWatchDuration(total) : null,
      child: SizedBox(
        height: 120,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final day in days)
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  spacing: 6,
                  children: [
                    Text(
                      day.seconds > 0
                          ? tr('{0}分', [(day.seconds / 60).round()])
                          : '',
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    Container(
                      width: 18,
                      height: maxSeconds == 0
                          ? 4
                          : 4 + 64.0 * day.seconds / maxSeconds,
                      decoration: BoxDecoration(
                        color: day.seconds > 0
                            ? colors.primary
                            : colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    Text(
                      tr('周{0}', [weekLabels[day.day.weekday - 1]]),
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _calendar(BuildContext context, WatchLog log) {
    // 近 12 周活跃日历：列为周，行为周一到周日。
    final today = DateTime.now();
    final base = DateTime(today.year, today.month, today.day);
    final monday = base.subtract(Duration(days: base.weekday - 1));
    final start = monday.subtract(const Duration(days: 7 * 11));
    final all = log.days;
    final maxSeconds = all.values.fold(0, (m, v) => v > m ? v : m);
    final colors = Theme.of(context).colorScheme;
    return _Section(
      title: tr('活跃日历'),
      trailing: tr('近 12 周 · {0} 天在看', [log.activeDays]),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = 3.0;
          final cell = (constraints.maxWidth - gap * 11) / 12;
          return Column(
            spacing: gap,
            children: [
              for (var row = 0; row < 7; row++)
                Row(
                  spacing: gap,
                  children: [
                    for (var column = 0; column < 12; column++)
                      Builder(
                        builder: (context) {
                          final day = start.add(
                            Duration(days: column * 7 + row),
                          );
                          final future = day.isAfter(base);
                          final seconds = all[WatchLog.dayKey(day)] ?? 0;
                          final level = seconds <= 0 || maxSeconds == 0
                              ? 0.0
                              : 0.25 + 0.75 * seconds / maxSeconds;
                          return Tooltip(
                            message: future
                                ? ''
                                : tr('{0}月{1}日 · {2}', [
                                    day.month,
                                    day.day,
                                    seconds > 0
                                        ? formatWatchDuration(seconds)
                                        : tr('没看'),
                                  ]),
                            child: Container(
                              width: cell,
                              height: cell.clamp(10, 22),
                              decoration: BoxDecoration(
                                color: future
                                    ? Colors.transparent
                                    : seconds > 0
                                    ? colors.primary.withValues(alpha: level)
                                    : colors.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _categories(BuildContext context, WatchStats stats) {
    final shown = stats.categories.take(6).toList();
    final maxSeconds = shown.first.seconds;
    final colors = Theme.of(context).colorScheme;
    return _Section(
      title: tr('偏爱类型'),
      child: Column(
        spacing: 12,
        children: [
          for (final category in shown)
            Row(
              spacing: 12,
              children: [
                SizedBox(
                  width: 72,
                  child: Text(
                    category.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: maxSeconds == 0
                          ? 0
                          : category.seconds / maxSeconds,
                      minHeight: 10,
                      backgroundColor: colors.surfaceContainerHighest,
                    ),
                  ),
                ),
                SizedBox(
                  width: 108,
                  child: Text(
                    tr('{0} 部 · {1}', [
                      category.dramas,
                      formatWatchDuration(category.seconds),
                    ]),
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          if (stats.sources.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('站源：{0}', [
                  stats.sources
                      .map(
                        (s) =>
                            '${SourceSite.byId(s.source).name} ${s.dramas} 部',
                      )
                      .join(' · '),
                ]),
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hours(BuildContext context, WatchStats stats) {
    final maxCount = stats.hours.fold(0, (m, v) => v > m ? v : m);
    final colors = Theme.of(context).colorScheme;
    final peak = maxCount == 0 ? -1 : stats.hours.indexOf(maxCount);
    return _Section(
      title: tr('活跃时段'),
      trailing: peak >= 0 ? tr('最常在 {0} 点看', [peak]) : null,
      child: SizedBox(
        height: 72,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 2,
          children: [
            for (var hour = 0; hour < 24; hour++)
              Expanded(
                child: Tooltip(
                  message: tr('{0} 点 · {1} 部', [hour, stats.hours[hour]]),
                  child: Container(
                    height: maxCount == 0
                        ? 4
                        : 4 + 52.0 * stats.hours[hour] / maxCount,
                    decoration: BoxDecoration(
                      color: stats.hours[hour] > 0
                          ? colors.primary
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _top(BuildContext context, WatchStats stats) {
    final colors = Theme.of(context).colorScheme;
    return _Section(
      title: tr('看得最久'),
      child: Column(
        children: [
          for (final (index, item) in stats.top.indexed)
            FocusRing(
              radius: 12,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => openPage<void>(
                  context,
                  (_) => DetailPage(store: store, drama: item.entry.drama),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    spacing: 12,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: index < 3
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 36,
                          height: 48,
                          child: CoverImage(
                            drama: item.entry.drama,
                            repository: AppScope.of(context).repository,
                            placeholder: ColoredBox(
                              color: colors.surfaceContainerHighest,
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            Text(
                              item.entry.drama.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              tr('看到第 {0} 集', [item.entry.episode]),
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formatWatchDuration(item.seconds),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});

  final String title;
  final String? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) => GroupCard(
    padding: const EdgeInsets.all(16),
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          if (trailing != null)
            Text(
              trailing!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
      const SizedBox(height: 14),
      child,
    ],
  );
}
