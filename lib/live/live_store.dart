import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../diary_service.dart';
import '../local_store.dart';
import 'live_epg.dart';
import 'live_models.dart';
import 'live_parser.dart';

/// 直播本机状态：订阅（含频道缓存）、收藏频道、开机进直播开关，
/// 落 `users/<id>/live.json`（与听歌同一套串行写入与用户隔离）。
/// EPG 只做内存缓存，拉取失败静默降级为无节目表。
class LiveStore extends ChangeNotifier {
  LiveStore(this.store);

  final LocalStore store;
  bool _loaded = false;
  Future<void> _queue = Future<void>.value();
  late final int _epoch = store.profileEpoch;

  List<LiveSubscription> subscriptions = [];
  List<LiveFavorite> favorites = [];
  bool bootToLive = false;

  /// 正在刷新的订阅 id。
  final Set<String> refreshing = {};

  EpgGuide _epg = EpgGuide.empty;
  DateTime? _epgLoadedAt;
  Future<void>? _epgLoading;

  EpgGuide get epg => _epg;

  String get _file => 'users/${store.profile.id}/live.json';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await store.files.read(_file);
      if (raw is Map) {
        final data = Map<String, Object?>.from(raw);
        subscriptions = [
          for (final item in data['subscriptions'] as List? ?? const [])
            if (item is Map)
              LiveSubscription.fromJson(Map<String, Object?>.from(item)),
        ].where((sub) => sub.id.isNotEmpty).toList();
        favorites = liveFavoritesFromJson(data['favorites']);
        bootToLive = data['bootToLive'] == true;
      }
    } catch (_) {
      // 文件损坏按空状态启动，不阻塞直播页。
    }
    notifyListeners();
  }

  void _save() {
    final snapshot = <String, Object?>{
      'subscriptions': [for (final sub in subscriptions) sub.toJson()],
      'favorites': liveFavoritesToJson(favorites),
      'bootToLive': bootToLive,
    };
    _queue = _queue.then((_) async {
      if (store.locked || store.profileEpoch != _epoch) return;
      try {
        await store.files.write(_file, snapshot);
      } catch (error) {
        DiaryService.addThrottled(
          'live-store-write',
          '[存储] 直播记录落盘失败，下次变更会带最新快照重试：$error',
        );
      }
    });
    notifyListeners();
  }

  void setBootToLive(bool value) {
    bootToLive = value;
    _save();
  }

  // ------------------------------------------------------------ 收藏

  bool isFavorite(LiveChannel channel) =>
      favorites.any((item) => item.key == channel.key);

  void toggleFavorite(LiveChannel channel) {
    favorites = isFavorite(channel)
        ? [
            for (final item in favorites)
              if (item.key != channel.key) item,
          ]
        : [channel, ...favorites];
    _save();
  }

  // ------------------------------------------------------------ 订阅

  static String _newId() =>
      'live${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// 按 URL 添加订阅并立即拉取。URL 返回 FongMi lives JSON 时展开为
  /// 多个子订阅逐个拉取。返回新增订阅数，失败抛 [LiveFailure]。
  Future<int> addSubscriptionUrl(
    String url, {
    String name = '',
    String epgUrl = '',
  }) async {
    final trimmed = url.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      throw LiveFailure(tr('订阅地址需以 http:// 或 https:// 开头'));
    }
    final text = await fetchLiveText(trimmed);
    return _ingest(
      text,
      name: name.trim().isEmpty ? _nameFromUrl(trimmed) : name.trim(),
      url: trimmed,
      epgUrl: epgUrl.trim(),
    );
  }

  /// 粘贴文本 / 本地文件内容导入（不可刷新）。内容为 lives JSON 时
  /// 展开子订阅并逐个拉取。
  Future<int> addSubscriptionText(String text, {String name = ''}) =>
      _ingest(text, name: name.trim().isEmpty ? tr('导入的直播源') : name.trim());

  Future<int> _ingest(
    String text, {
    required String name,
    String url = '',
    String epgUrl = '',
  }) async {
    final id = _newId();
    final playlist = parseLivePlaylist(text, sourceId: id);
    if (playlist.sources.isNotEmpty) {
      var added = 0;
      for (final source in playlist.sources) {
        if (subscriptions.any((sub) => sub.url == source.url)) continue;
        subscriptions = [...subscriptions, source];
        added++;
      }
      _save();
      // 子订阅逐个拉取，单个失败不影响其他。
      for (final source in playlist.sources) {
        await refresh(source.id).catchError((_) {});
      }
      if (added == 0) throw LiveFailure(tr('这些直播源已添加过'));
      return added;
    }
    if (playlist.channels.isEmpty) {
      throw LiveFailure(tr('没有解析到频道，请确认是 M3U / TXT / JSON 直播源'));
    }
    subscriptions = [
      ...subscriptions,
      LiveSubscription(
        id: id,
        name: name,
        url: url,
        epgUrl: epgUrl.isNotEmpty
            ? epgUrl
            : (playlist.epgUrls.firstOrNull ?? ''),
        channels: playlist.channels,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    ];
    _save();
    unawaited(loadEpg(force: true));
    return 1;
  }

  void removeSubscription(String id) {
    subscriptions = [
      for (final sub in subscriptions)
        if (sub.id != id) sub,
    ];
    _save();
  }

  void renameSubscription(String id, String name) {
    if (name.trim().isEmpty) return;
    subscriptions = [
      for (final sub in subscriptions)
        sub.id == id ? sub.copyWith(name: name.trim()) : sub,
    ];
    _save();
  }

  void setSubscriptionEpg(String id, String epgUrl) {
    subscriptions = [
      for (final sub in subscriptions)
        sub.id == id ? sub.copyWith(epgUrl: epgUrl.trim()) : sub,
    ];
    _save();
    unawaited(loadEpg(force: true));
  }

  /// 刷新一个订阅；失败保留旧频道并记录原因，抛 [LiveFailure] 供 UI 提示。
  Future<void> refresh(String id) async {
    final sub = subscriptions.where((item) => item.id == id).firstOrNull;
    if (sub == null || !sub.refreshable || refreshing.contains(id)) return;
    refreshing.add(id);
    notifyListeners();
    try {
      final text = await fetchLiveText(sub.url);
      final playlist = parseLivePlaylist(text, sourceId: id);
      if (playlist.channels.isEmpty) {
        throw LiveFailure(tr('刷新后没有解析到频道，已保留旧列表'));
      }
      subscriptions = [
        for (final item in subscriptions)
          item.id == id
              ? item.copyWith(
                  channels: playlist.channels,
                  epgUrl: item.epgUrl.isNotEmpty
                      ? item.epgUrl
                      : (playlist.epgUrls.firstOrNull ?? ''),
                  updatedAt: DateTime.now().millisecondsSinceEpoch,
                  error: '',
                )
              : item,
      ];
      _save();
      unawaited(loadEpg(force: true));
    } catch (error) {
      subscriptions = [
        for (final item in subscriptions)
          item.id == id ? item.copyWith(error: '$error') : item,
      ];
      _save();
      rethrow;
    } finally {
      refreshing.remove(id);
      notifyListeners();
    }
  }

  Future<void> refreshAll() async {
    for (final sub in List.of(subscriptions)) {
      await refresh(sub.id).catchError((_) {});
    }
  }

  // ------------------------------------------------------------ EPG

  /// 拉取全部订阅的 EPG 并合并；6 小时内不重复拉。失败静默。
  Future<void> loadEpg({bool force = false}) {
    final loadedAt = _epgLoadedAt;
    if (!force &&
        loadedAt != null &&
        DateTime.now().difference(loadedAt) < const Duration(hours: 6)) {
      return Future<void>.value();
    }
    return _epgLoading ??= _loadEpg().whenComplete(() => _epgLoading = null);
  }

  Future<void> _loadEpg() async {
    final urls = {
      for (final sub in subscriptions)
        if (sub.epgUrl.isNotEmpty) sub.epgUrl,
    };
    if (urls.isEmpty) return;
    var guide = EpgGuide.empty;
    for (final url in urls) {
      try {
        guide = guide.merged(parseXmltv(await fetchLiveText(url)));
      } catch (_) {
        // 单个 EPG 拉取失败不影响频道列表。
      }
    }
    if (!guide.isEmpty) {
      _epg = guide;
      _epgLoadedAt = DateTime.now();
      notifyListeners();
    }
  }

  // ------------------------------------------------------------ 聚合视图

  /// 全部分组（收藏置顶由 UI 处理），保持订阅与频道原始顺序。
  List<String> get groups {
    final seen = <String>{};
    return [
      for (final sub in subscriptions)
        for (final channel in sub.channels)
          if (seen.add(channel.group)) channel.group,
    ];
  }

  List<LiveChannel> channelsInGroup(String group) => [
    for (final sub in subscriptions)
      for (final channel in sub.channels)
        if (channel.group == group) channel,
  ];

  List<LiveChannel> get allChannels => [
    for (final sub in subscriptions) ...sub.channels,
  ];

  int get channelCount =>
      subscriptions.fold(0, (sum, sub) => sum + sub.channels.length);
}

class LiveFailure implements Exception {
  LiveFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

String _nameFromUrl(String url) {
  final uri = Uri.tryParse(url);
  final host = uri?.host ?? '';
  return host.isEmpty ? '直播源' : host;
}

/// 拉取文本（播放列表/EPG）：跟随重定向，兼容 .gz 直链与 gzip 编码。
Future<String> fetchLiveText(String url) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..userAgent =
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';
  try {
    final request = await client.getUrl(Uri.parse(url));
    final response = await request.close().timeout(const Duration(seconds: 25));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>().catchError((_) {});
      throw LiveFailure(tr('拉取失败（HTTP {0}）', [response.statusCode]));
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 25))) {
      bytes.addAll(chunk);
      if (bytes.length > 32 * 1024 * 1024) {
        throw LiveFailure(tr('直播源文件过大'));
      }
    }
    return decodeLiveBytes(bytes);
  } on LiveFailure {
    rethrow;
  } catch (error) {
    throw LiveFailure(tr('拉取失败：{0}', [error]));
  } finally {
    client.close(force: true);
  }
}

/// 解码字节：gzip 魔数自动解压，UTF-8 容错解码（去 BOM）。
String decodeLiveBytes(List<int> bytes) {
  var data = bytes;
  if (data.length > 2 && data[0] == 0x1f && data[1] == 0x8b) {
    data = GZipCodec().decode(data);
  }
  final text = utf8.decode(data, allowMalformed: true);
  return text.startsWith('\uFEFF') ? text.substring(1) : text;
}
