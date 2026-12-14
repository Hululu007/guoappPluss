import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

/// 新剧日历：按站源目录/推荐的真实上线日期（onlineDate）分组。
/// 只展示有完整日期的数据；只有年份的归入「日期待定」，不编造日期。
/// 全端共用：TV 顶栏、PC 侧栏、手机发现页均可进入。
class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  bool _loading = true;
  String? _error;
  List<Drama> _items = const [];
  int _rangeDays = 14;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading && _items.isEmpty && _error == null) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repository = AppScope.of(context).repository;
      final source = widget.store.source;
      final seen = <String>{};
      final items = <Drama>[];
      void addAll(Iterable<Drama> dramas) {
        for (final drama in dramas) {
          if (seen.add('${drama.source}/${drama.id}')) items.add(drama);
        }
      }

      String? failure;
      if (source.isNotEmpty) {
        final site = SourceSite.byId(source);
        Future<CatalogPage?> guard(Future<CatalogPage> request) =>
            request.then<CatalogPage?>(
              (p) => p,
              onError: (Object error) {
                failure ??= '$error';
                return null;
              },
            );
        final futures = <Future<CatalogPage?>>[
          for (var page = 1; page <= 5; page++)
            guard(repository.catalog(source, page: page, force: force)),
          if (site.recommends)
            guard(
              repository.recommendations(source, 'find_drama', force: force),
            ),
        ];
        var succeeded = 0;
        for (final page in await Future.wait(futures)) {
          if (page == null) continue;
          succeeded++;
          addAll(page.items);
        }
        // 全部请求失败是失败、不是「暂无新剧」：不拿追剧兜底
        // 伪装成完整日历，直接进失败态给重试。部分成功照常展示。
        if (succeeded == 0 && failure != null) {
          if (!mounted) return;
          setState(() {
            _loading = false;
            _error = failure;
          });
          return;
        }
      }
      // 追剧/预约里有上线日期的也并进来，日历不只看当前站源目录。
      addAll(widget.store.favoritesAll);
      items.sort((a, b) {
        final da = DateTime.tryParse(a.onlineDate);
        final db = DateTime.tryParse(b.onlineDate);
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return db.compareTo(da);
      });
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Map<String, List<Drama>> get _grouped {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final groups = <String, List<Drama>>{};
    for (final drama in _items) {
      final date = DateTime.tryParse(drama.onlineDate);
      String key;
      if (date == null) {
        if (_rangeDays != 0) continue;
        key = tr('日期待定');
      } else {
        final day = DateTime(date.year, date.month, date.day);
        final diff = day.difference(today).inDays;
        if (_rangeDays == -1 && diff <= 0) continue;
        if (_rangeDays == 1 && diff != 0) continue;
        if (_rangeDays > 1 && (diff < -_rangeDays || diff > 30)) continue;
        key = diff == 0
            ? tr('今天')
            : diff == 1
            ? tr('明天')
            : diff == -1
            ? tr('昨天')
            : '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
      }
      groups.putIfAbsent(key, () => []).add(drama);
    }
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final inset = television ? televisionInset : 20.0;
    final groups = _grouped;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('新剧日历')),
        actions: [
          FocusRing(
            radius: 999,
            child: IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: tr('刷新'),
              onPressed: () => unawaited(_load(force: true)),
            ),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 8, inset, 12),
            child: Wrap(
              spacing: 8,
              children: [
                for (final (index, (days, label)) in [
                  (1, tr('今日上新')),
                  (14, tr('近14天')),
                  (-1, tr('即将上线')),
                  (0, tr('全部')),
                ].indexed)
                  FocusRing(
                    radius: 999,
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _rangeDays == days,
                      // TV 进页要有初始焦点落点（同排行榜做法）。
                      autofocus: television && index == 1,
                      onSelected: (_) => setState(() => _rangeDays = days),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? StatusView(
                    title: tr('新剧日历加载失败'),
                    message: _error,
                    icon: Icons.calendar_month_outlined,
                    action: tr('重试'),
                    autofocus: television,
                    onAction: () => unawaited(_load(force: true)),
                  )
                : groups.isEmpty
                ? StatusView(
                    title: tr('当前站源暂无带上线日期的新剧'),
                    message: tr('换个站源，或切到「全部」看看'),
                    icon: Icons.calendar_month_outlined,
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 24),
                    children: [
                      for (final entry in groups.entries) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            '${entry.key} · ${entry.value.length}',
                            style: TextStyle(
                              fontSize: television ? 22 : 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 14,
                          runSpacing: 18,
                          children: [
                            for (final drama in entry.value)
                              _CalendarCard(
                                drama: drama,
                                store: widget.store,
                                television: television,
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _CalendarCard extends StatelessWidget {
  const _CalendarCard({
    required this.drama,
    required this.store,
    required this.television,
  });
  final Drama drama;
  final LocalStore store;
  final bool television;

  @override
  Widget build(BuildContext context) {
    final width = television ? 168.0 : 128.0;
    return SizedBox(
      width: width,
      child: FocusRing(
        radius: 14,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          focusColor: Colors.transparent,
          onTap: () =>
              openPage(context, (_) => DetailPage(store: store, drama: drama)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: 3 / 4,
                  child: CoverImage(
                    drama: drama,
                    repository: AppScope.of(context).repository,
                    placeholder: const ColoredBox(color: V3.glassCard),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: television ? 16 : 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (drama.onlineDate.isNotEmpty)
                Text(
                  drama.onlineDate,
                  style: const TextStyle(fontSize: 12, color: V3.textSecondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
