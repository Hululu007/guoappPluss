import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';

typedef PreloadTarget = ({
  Drama drama,
  Episode episode,
  int quality,
  bool online,
});

typedef _Slot = ({PlaybackPlan plan, DateTime expires});

/// 播放前的地址与片段预取。
///
/// 参考 fongmi 的预加载思路：真正看进去之后才值得准备下一批。
/// 现在支持一次排多集（短剧可排 5 集、长剧只排 1 集），逐集串行解析，
/// 已取到的放进带过期时间的槽位，切集时按集号直接命中，用完即释放。
class PlaybackPreloader extends ChangeNotifier {
  PlaybackPreloader(
    this.repository, {
    DateTime Function()? now,
    this.isIncognito,
  }) : _now = now ?? DateTime.now;

  final AppRepository repository;
  final DateTime Function() _now;
  final bool Function(String source)? isIncognito;

  /// 同时驻留的预载槽位上限，短剧按 5 集排，留 1 个余量给下一季首集。
  static const int capacity = 6;

  final Map<String, _Slot> _slots = {};
  List<PreloadTarget> _queue = const [];
  Timer? _delay;
  DateTime _retryAt = DateTime(2000);
  int _generation = 0;
  bool _closed = false, loading = false;
  String error = '';

  void _record(String source, String message) {
    if (isIncognito?.call(source) == true) return;
    unawaited(
      repository
          .recordVideoDiagnostic(message, source: source)
          .catchError((Object _) {}),
    );
  }

  void _release(PlaybackPlan plan) =>
      unawaited(repository.release(plan.session).catchError((Object _) {}));

  void _prune() {
    _slots.removeWhere((_, slot) {
      if (_now().isBefore(slot.expires)) return false;
      _release(slot.plan);
      return true;
    });
  }

  bool get ready {
    _prune();
    return _slots.isNotEmpty;
  }

  String get status {
    _prune();
    final count = _slots.length;
    if (count > 1) return tr('接下来 {0} 集已准备', [count]);
    if (count == 1) {
      final slot = _slots.values.first;
      final bytes = slot.plan.prefetchedBytes;
      return slot.plan.local
          ? tr('下一集已下载')
          : bytes > 0
          ? tr('下一集已准备 · 预取 {0} KB', [(bytes / 1024).ceil()])
          : tr('下一集播放地址已准备');
    }
    if (loading || _delay != null) return tr('正在准备下一集');
    return error.isNotEmpty ? tr('下一集预加载暂不可用，切集时会重新获取') : tr('播放后段提前准备下一集');
  }

  String _key(Drama drama, Episode episode, int quality, bool online) =>
      '${drama.id}\u0000${episode.number}\u0000$quality\u0000$online';

  /// 排一批要预载的分集，重复调用会以新的顺序覆盖队列（已解析的槽位保留）。
  void prepareMany(List<PreloadTarget> targets) {
    if (_closed) return;
    _prune();
    final seen = <String>{};
    final queue = <PreloadTarget>[];
    for (final target in targets) {
      final key = _key(
        target.drama,
        target.episode,
        target.quality,
        target.online,
      );
      if (seen.add(key) && !_slots.containsKey(key)) queue.add(target);
    }
    _queue = queue;
    if (_queue.isEmpty) {
      if (!loading && _delay == null) notifyListeners();
      return;
    }
    _pump();
  }

  void prepare(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) => prepareMany([
    (drama: drama, episode: episode, quality: quality, online: online),
  ]);

  void _pump() {
    if (_closed || loading || _delay != null || _queue.isEmpty) return;
    if (!_now().isBefore(_retryAt)) {
      _retryAt = DateTime(2000);
    } else {
      return;
    }
    final pending = _queue.where((target) {
      final key = _key(
        target.drama,
        target.episode,
        target.quality,
        target.online,
      );
      return !_slots.containsKey(key);
    }).toList();
    if (pending.isEmpty) {
      _queue = const [];
      notifyListeners();
      return;
    }
    _queue = pending;
    final target = pending.first;
    final ticket = _generation;
    _delay = Timer(const Duration(milliseconds: 600), () async {
      _delay = null;
      loading = true;
      _record(
        target.drama.source,
        'preload start episode=${target.episode.number}',
      );
      notifyListeners();
      try {
        if (_slots.length >= capacity) {
          final oldest = _slots.keys.first;
          final slot = _slots.remove(oldest);
          if (slot != null) _release(slot.plan);
        }
        final plan = await repository.preload(
          target.drama,
          target.episode,
          quality: target.quality,
          online: target.online,
        );
        if (_closed || ticket != _generation) {
          if (plan != null) await repository.release(plan.session);
          return;
        }
        if (plan == null || plan.url.isEmpty) throw AppFailure(tr('未取得预加载结果'));
        var expires = _now().add(const Duration(minutes: 2));
        if (plan.expiresAt > 0) {
          final authorizationExpiry = DateTime.fromMillisecondsSinceEpoch(
            plan.expiresAt,
          ).subtract(const Duration(seconds: 5));
          if (authorizationExpiry.isBefore(expires)) {
            expires = authorizationExpiry;
          }
        }
        if (!expires.isAfter(_now())) {
          _release(plan);
          throw AppFailure(tr('下一集播放凭证即将过期'));
        }
        _slots[_key(
          target.drama,
          target.episode,
          target.quality,
          target.online,
        )] = (
          plan: plan,
          expires: expires,
        );
        _queue = [
          for (final item in _queue)
            if (_key(item.drama, item.episode, item.quality, item.online) !=
                _key(
                  target.drama,
                  target.episode,
                  target.quality,
                  target.online,
                ))
              item,
        ];
        error = '';
        _record(
          target.drama.source,
          'preload ready episode=${target.episode.number} '
          'prefetched_bytes=${plan.prefetchedBytes} local=${plan.local} '
          'queued=${_slots.length}',
        );
      } catch (failure) {
        if (_closed || ticket != _generation) return;
        error = failure.toString();
        _record(
          target.drama.source,
          'preload failed episode=${target.episode.number} error=$error',
        );
        final retryAt = failure is AppFailure ? failure.retryAt : null;
        final now = _now();
        _retryAt = retryAt != null && retryAt.isAfter(now)
            ? retryAt
            : now.add(const Duration(seconds: 30));
      } finally {
        if (!_closed && ticket == _generation) {
          loading = false;
          notifyListeners();
          _pump();
        }
      }
    });
    notifyListeners();
  }

  PlaybackPlan? take(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) {
    _prune();
    final key = _key(drama, episode, quality, online);
    final slot = _slots.remove(key);
    if (slot != null) {
      _queue = [
        for (final item in _queue)
          if (_key(item.drama, item.episode, item.quality, item.online) != key)
            item,
      ];
    }
    return slot?.plan;
  }

  void pause() {
    final changed = loading || _delay != null || _queue.isNotEmpty;
    _generation++;
    _delay?.cancel();
    _delay = null;
    _queue = const [];
    if (loading) {
      unawaited(repository.cancelPreload().catchError((Object _) {}));
    }
    loading = false;
    if (changed && !_closed) notifyListeners();
  }

  void clear() {
    pause();
    for (final slot in _slots.values) {
      _release(slot.plan);
    }
    _slots.clear();
    _retryAt = DateTime(2000);
    error = '';
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    clear();
    super.dispose();
  }
}
