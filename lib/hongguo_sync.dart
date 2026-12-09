import 'dart:async';

import 'app_language.dart';
import 'core_bridge.dart';
import 'local_store.dart';
import 'models.dart';
import 'webdav_sync_data.dart';

/// 红果官方账号双向同步：观看记录 + 追剧，含增加与删除。
///
/// 协议面在红果模块 `account` 命令里（官网扫码/短信登录、云端历史拉取、
/// 进度回写、视频书架增删），本文件负责凭据保管、合并规则与同步调度。
///
/// 合并规则（冲突以时间新者为准）：
/// - 历史：本地与云端按剧合并，updatedAt 新者胜；本地删除墓碑
///   （与 WebDAV 共用 SyncMeta）压过云端旧记录，不会被同步回来；
///   云端记录消失（官方 App 里删了）且本地未再观看过 → 本地同步删除，
///   进回收站可恢复。官方无服务端删除入口，本地删除无法回写官方，
///   靠墓碑保证本机不再出现，并在回收站/设置里如实说明。
/// - 追剧：本地增删回写官方书架，官方增删同步回本地；
///   删除同样进回收站。本地删除墓碑新于云端收藏时间时回写官方删除。
/// - 首次同步（无已知云端集合）只做并集，不把任何一侧的缺失当删除，
///   避免首登误删。已知集合在每次成功同步后更新。
///
/// 凭据存 `users/<id>/hongguoSync.json`，不进 WebDAV/备份导出；
/// 锁定或切换用户后拒绝读写，避免串号。仅管理员用户可登录同步
/// （与站源账号同一权限口径）。

class CloudWatch {
  const CloudWatch({
    required this.sourceId,
    required this.episodeId,
    required this.episode,
    required this.position,
    required this.duration,
    required this.updatedAtMs,
    this.episodes = 0,
    this.title = '',
    this.cover = '',
    this.description = '',
  });

  factory CloudWatch.fromJson(Map<String, dynamic> json) => CloudWatch(
    sourceId: json['sourceId'] as String? ?? '',
    episodeId: json['episodeId'] as String? ?? '',
    episode: intValue(json['episode']),
    position: (json['position'] as num?)?.toDouble() ?? 0,
    duration: (json['duration'] as num?)?.toDouble() ?? 0,
    updatedAtMs: intValue(json['updatedAtMs']),
    episodes: intValue(json['episodes']),
    title: json['title'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    description: json['description'] as String? ?? '',
  );

  final String sourceId;
  final String episodeId;
  final int episode;
  final double position;
  final double duration;
  final int updatedAtMs;
  final int episodes;
  final String title;
  final String cover;
  final String description;

  String get dramaId => '$hongguoSourceId:$sourceId';

  Drama get drama => Drama(
    id: dramaId,
    source: hongguoSourceId,
    sourceId: sourceId,
    title: title.isEmpty ? tr('短剧') : title,
    description: description,
    cover: cover,
    episodes: episodes,
  );

  WatchEntry get entry => WatchEntry(
    drama: drama,
    episode: episode > 0 ? episode : 1,
    position: position,
    duration: duration,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(
      updatedAtMs > 0 ? updatedAtMs : DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

class CloudFavorite {
  const CloudFavorite({
    required this.sourceId,
    required this.title,
    this.cover = '',
    this.description = '',
    this.episodes = 0,
    this.collectedAtMs = 0,
  });

  factory CloudFavorite.fromJson(Map<String, dynamic> json) => CloudFavorite(
    sourceId: json['sourceId'] as String? ?? '',
    title: json['title'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    description: json['description'] as String? ?? '',
    episodes: intValue(json['episodes']),
    collectedAtMs: intValue(json['collectedAtMs']),
  );

  final String sourceId;
  final String title;
  final String cover;
  final String description;
  final int episodes;
  final int collectedAtMs;

  String get dramaId => '$hongguoSourceId:$sourceId';

  Drama get drama => Drama(
    id: dramaId,
    source: hongguoSourceId,
    sourceId: sourceId,
    title: title.isEmpty ? tr('短剧') : title,
    description: description,
    cover: cover,
    episodes: episodes,
  );
}

/// 回收站条目：同步删除（或本地删除后云端仍在）的记录保留 30 天可恢复。
class HongguoTrashItem {
  const HongguoTrashItem({
    required this.kind,
    required this.drama,
    required this.deletedAtMs,
    required this.origin,
    this.episode = 0,
    this.position = 0,
    this.duration = 0,
    this.updatedAtMs = 0,
  });

  factory HongguoTrashItem.fromJson(Map<String, dynamic> json) =>
      HongguoTrashItem(
        kind: json['kind'] as String? ?? 'history',
        drama: Drama.fromJson(
          Map<String, dynamic>.from(json['drama'] as Map? ?? const {}),
        ),
        deletedAtMs: intValue(json['deletedAtMs']),
        origin: json['origin'] as String? ?? 'cloud',
        episode: intValue(json['episode']),
        position: (json['position'] as num?)?.toDouble() ?? 0,
        duration: (json['duration'] as num?)?.toDouble() ?? 0,
        updatedAtMs: intValue(json['updatedAtMs']),
      );

  /// history / favorite
  final String kind;
  final Drama drama;
  final int deletedAtMs;

  /// cloud = 官方侧删除同步到本地；local = 本地删除（官方历史删不掉时留痕）
  final String origin;
  final int episode;
  final double position;
  final double duration;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'drama': drama.toJson(),
    'deletedAtMs': deletedAtMs,
    'origin': origin,
    'episode': episode,
    'position': position,
    'duration': duration,
    'updatedAtMs': updatedAtMs,
  };
}

class HongguoMergeResult {
  const HongguoMergeResult({
    required this.history,
    required this.favorites,
    required this.meta,
    required this.trash,
    required this.pushProgress,
    required this.addFavorites,
    required this.removeFavorites,
    required this.knownCloudHistory,
    required this.knownCloudFavorites,
    required this.pulledHistory,
    required this.pulledFavorites,
    required this.deletedLocal,
  });

  final List<WatchEntry> history;
  final List<Drama> favorites;
  final SyncMeta meta;
  final List<HongguoTrashItem> trash;

  /// 需要回写官方的本地进度（本地新于云端或云端没有）。
  final List<WatchEntry> pushProgress;

  /// 需要回写官方书架的增删（sourceId）。
  final List<String> addFavorites;
  final List<String> removeFavorites;

  /// 本次同步后已知的云端集合（下次判断云端删除的基线）。
  final Set<String> knownCloudHistory;
  final Set<String> knownCloudFavorites;

  final int pulledHistory;
  final int pulledFavorites;
  final int deletedLocal;
}

String hongguoSourceIdOf(Drama drama) {
  if (drama.sourceId.isNotEmpty) return drama.sourceId;
  final colon = drama.id.indexOf(':');
  return colon > 0 ? drama.id.substring(colon + 1) : '';
}

bool _numeric(String value) => RegExp(r'^[0-9]{1,32}$').hasMatch(value);

/// 纯合并函数，可单测。输入均为红果来源的本地记录。
HongguoMergeResult mergeHongguoLibrary({
  required List<WatchEntry> localHistory,
  required List<Drama> localFavorites,
  required SyncMeta meta,
  required List<CloudWatch> cloudHistory,
  required List<CloudFavorite> cloudFavorites,
  required Set<String> knownCloudHistory,
  required Set<String> knownCloudFavorites,
  Map<String, int> knownCloudHistoryAt = const {},
  int lastSyncMs = 0,
  required List<HongguoTrashItem> trash,
  required int nowMs,
  required bool firstSync,
}) {
  final historyDeleted = Map<String, int>.of(meta.historyDeletedAt);
  final favoriteUpdated = Map<String, int>.of(meta.favoriteUpdatedAt);
  final favoriteDeleted = Map<String, int>.of(meta.favoriteDeletedAt);
  final nextTrash = [...trash];
  var pulledHistory = 0;
  var pulledFavorites = 0;
  var deletedLocal = 0;

  void addTrash(HongguoTrashItem item) {
    nextTrash.removeWhere(
      (old) => old.kind == item.kind && old.drama.id == item.drama.id,
    );
    nextTrash.add(item);
  }

  // ---- 历史 ----
  final localById = {for (final e in localHistory) e.drama.id: e};
  final cloudById = {for (final e in cloudHistory) e.dramaId: e};
  final mergedHistory = <String, WatchEntry>{};
  final pushProgress = <WatchEntry>[];
  final historyIds = {...localById.keys, ...cloudById.keys};
  for (final id in historyIds) {
    final local = localById[id];
    final cloud = cloudById[id];
    final tombstone = historyDeleted[id] ?? 0;
    final cutoff = tombstone > meta.historyClearedAt
        ? tombstone
        : meta.historyClearedAt;
    if (cloud != null && local == null) {
      // 云端有、本地没有：本地删过（墓碑新于云端记录）则不拉回；
      // 否则是官方侧新增/本地从未看过，拉回本地。
      if (cloud.updatedAtMs <= cutoff) continue;
      mergedHistory[id] = cloud.entry;
      historyDeleted.remove(id);
      pulledHistory++;
    } else if (local != null && cloud == null) {
      final localMs = local.updatedAt.millisecondsSinceEpoch;
      if (!firstSync &&
          knownCloudHistory.contains(id) &&
          localMs <= meta.historyClearedAt) {
        continue;
      }
      if (!firstSync &&
          knownCloudHistory.contains(id) &&
          localMs > (knownCloudHistoryAt[id] ?? 0) &&
          localMs > lastSyncMs) {
        // 上次同步后本地又看过：以本地为准保留并回写官方，
        // 不当作官方删除。
        mergedHistory[id] = local;
        if (_numeric(hongguoSourceIdOf(local.drama))) pushProgress.add(local);
        continue;
      }
      if (!firstSync && knownCloudHistory.contains(id)) {
        // 上次云端有、这次没了且本地未再观看 = 官方侧删除：
        // 本地同步删除并进回收站，用户可恢复，恢复后回写官方。
        addTrash(
          HongguoTrashItem(
            kind: 'history',
            drama: local.drama,
            deletedAtMs: nowMs,
            origin: 'cloud',
            episode: local.episode,
            position: local.position,
            duration: local.duration,
            updatedAtMs: localMs,
          ),
        );
        historyDeleted[id] = nowMs;
        deletedLocal++;
        continue;
      }
      mergedHistory[id] = local;
      if (_numeric(hongguoSourceIdOf(local.drama))) pushProgress.add(local);
    } else if (local != null && cloud != null) {
      final localMs = local.updatedAt.millisecondsSinceEpoch;
      if (cloud.updatedAtMs > localMs && cloud.updatedAtMs > cutoff) {
        mergedHistory[id] = WatchEntry(
          drama: local.drama.merge(cloud.drama),
          episode: cloud.episode > 0 ? cloud.episode : local.episode,
          position: cloud.position,
          duration: cloud.duration,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(cloud.updatedAtMs),
        );
        historyDeleted.remove(id);
        pulledHistory++;
      } else {
        mergedHistory[id] = local;
        if (localMs > cloud.updatedAtMs &&
            _numeric(hongguoSourceIdOf(local.drama))) {
          pushProgress.add(local);
        }
      }
    }
  }
  // 本地删除留痕进回收站（官方历史删不掉，设置里说明；恢复即清墓碑）。
  for (final entry in historyDeleted.entries) {
    final cloud = cloudById[entry.key];
    if (cloud != null && cloud.updatedAtMs <= entry.value) {
      addTrash(
        HongguoTrashItem(
          kind: 'history',
          drama: cloud.drama,
          deletedAtMs: entry.value,
          origin: 'local',
          episode: cloud.episode,
          position: cloud.position,
          duration: cloud.duration,
          updatedAtMs: cloud.updatedAtMs,
        ),
      );
    }
  }

  // ---- 追剧 ----
  final localFavById = {for (final d in localFavorites) d.id: d};
  final cloudFavById = {for (final f in cloudFavorites) f.dramaId: f};
  final mergedFavorites = <String, Drama>{};
  final addFavorites = <String>[];
  final removeFavorites = <String>[];
  final favIds = {
    ...localFavById.keys,
    ...cloudFavById.keys,
    ...favoriteDeleted.keys,
  };
  for (final id in favIds) {
    final local = localFavById[id];
    final cloud = cloudFavById[id];
    final deletedAt = favoriteDeleted[id] ?? 0;
    final localAddedAt = favoriteUpdated[id] ?? 0;
    if (cloud != null && local == null) {
      if (deletedAt > 0 && deletedAt >= cloud.collectedAtMs) {
        // 本地删过且不早于云端收藏：回写官方删除，不拉回。
        if (_numeric(cloud.sourceId)) removeFavorites.add(cloud.sourceId);
        continue;
      }
      mergedFavorites[id] = cloud.drama;
      favoriteUpdated[id] = cloud.collectedAtMs > 0
          ? cloud.collectedAtMs
          : nowMs;
      favoriteDeleted.remove(id);
      pulledFavorites++;
    } else if (local != null && cloud == null) {
      if (!firstSync &&
          knownCloudFavorites.contains(id) &&
          localAddedAt > lastSyncMs &&
          lastSyncMs > 0) {
        // 上次同步后本地重新收藏过：保留并回写官方。
        mergedFavorites[id] = local;
        final sourceId = hongguoSourceIdOf(local);
        if (_numeric(sourceId)) addFavorites.add(sourceId);
        continue;
      }
      if (!firstSync && knownCloudFavorites.contains(id)) {
        // 官方侧取消追剧：本地同步删除，进回收站可恢复。
        addTrash(
          HongguoTrashItem(
            kind: 'favorite',
            drama: local,
            deletedAtMs: nowMs,
            origin: 'cloud',
            updatedAtMs: localAddedAt,
          ),
        );
        favoriteUpdated.remove(id);
        favoriteDeleted[id] = nowMs;
        deletedLocal++;
        continue;
      }
      mergedFavorites[id] = local;
      final sourceId = hongguoSourceIdOf(local);
      if (_numeric(sourceId)) addFavorites.add(sourceId);
      if (localAddedAt == 0) favoriteUpdated[id] = nowMs;
    } else if (local != null && cloud != null) {
      mergedFavorites[id] = local.merge(cloud.drama);
      if (localAddedAt == 0 && cloud.collectedAtMs > 0) {
        favoriteUpdated[id] = cloud.collectedAtMs;
      }
      favoriteDeleted.remove(id);
    }
  }

  // 回收站保留 30 天、上限 200 条。
  final trashCutoff = nowMs - 30 * 24 * 3600 * 1000;
  final keptTrash =
      nextTrash.where((item) => item.deletedAtMs >= trashCutoff).toList()
        ..sort((a, b) => b.deletedAtMs.compareTo(a.deletedAtMs));
  if (keptTrash.length > 200) keptTrash.removeRange(200, keptTrash.length);

  final history = mergedHistory.values.toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  pushProgress.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  return HongguoMergeResult(
    history: history,
    favorites: mergedFavorites.values.toList(),
    meta: meta.copyWith(
      historyDeletedAt: historyDeleted,
      favoriteUpdatedAt: favoriteUpdated,
      favoriteDeletedAt: favoriteDeleted,
    ),
    trash: keptTrash,
    pushProgress: pushProgress,
    addFavorites: addFavorites,
    removeFavorites: removeFavorites,
    knownCloudHistory: {
      for (final e in cloudHistory) e.dramaId,
      for (final e in pushProgress) e.drama.id,
    },
    knownCloudFavorites: {
      for (final f in cloudFavorites)
        if (!removeFavorites.contains(f.sourceId)) f.dramaId,
      for (final sourceId in addFavorites) '$hongguoSourceId:$sourceId',
    },
    pulledHistory: pulledHistory,
    pulledFavorites: pulledFavorites,
    deletedLocal: deletedLocal,
  );
}

class HongguoSyncState {
  HongguoSyncState(this.store);

  final LocalStore store;
  Map<String, Object?> _data = {};
  bool _loaded = false;
  Future<void> _queue = Future<void>.value();
  late final int _epoch = store.profileEpoch;

  String get _file => 'users/${store.profile.id}/hongguoSync.json';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await store.files.read(_file);
      if (raw is Map) _data = Map<String, Object?>.from(raw);
    } catch (_) {
      _data = {};
    }
  }

  String get cookie => _data['cookie'] as String? ?? '';
  String get accountName => _data['accountName'] as String? ?? '';
  String get accountId => _data['accountId'] as String? ?? '';
  bool get loggedIn => cookie.isNotEmpty;
  int get lastSyncMs => (_data['lastSyncMs'] as num?)?.toInt() ?? 0;
  bool get hasSynced => _data['hasSynced'] == true;

  Set<String> _idSet(String key) => {
    for (final value in _data[key] as List? ?? const [])
      if (value is String) value,
  };

  Set<String> get knownCloudHistory => _idSet('knownCloudHistory');

  Map<String, int> get knownCloudHistoryAt => {
    for (final entry
        in (_data['knownCloudHistoryAt'] as Map? ?? const {}).entries)
      if (entry.key is String && entry.value is num)
        entry.key as String: (entry.value as num).toInt(),
  };
  Set<String> get knownCloudFavorites => _idSet('knownCloudFavorites');

  List<HongguoTrashItem> get trash => [
    for (final row in _data['trash'] as List? ?? const [])
      if (row is Map) HongguoTrashItem.fromJson(Map<String, dynamic>.from(row)),
  ];

  Map<String, String> get episodeIds => {
    for (final entry in (_data['episodeIds'] as Map? ?? const {}).entries)
      if (entry.key is String && entry.value is String)
        entry.key as String: entry.value as String,
  };

  Future<void> update(Map<String, Object?> patch) {
    _data = {..._data, ...patch};
    final snapshot = Map<String, Object?>.of(_data);
    _queue = _queue.then((_) async {
      if (store.locked || store.profileEpoch != _epoch) return;
      try {
        await store.files.write(_file, snapshot);
      } catch (_) {}
    });
    return _queue;
  }

  Future<void> clearAccount() => update({
    'cookie': '',
    'accountName': '',
    'accountId': '',
    'hasSynced': false,
    'knownCloudHistory': const [],
    'knownCloudFavorites': const [],
  });
}

class HongguoSyncReport {
  const HongguoSyncReport({
    required this.pulledHistory,
    required this.pulledFavorites,
    required this.pushedProgress,
    required this.pushedFavorites,
    required this.deletedLocal,
  });

  final int pulledHistory;
  final int pulledFavorites;
  final int pushedProgress;
  final int pushedFavorites;
  final int deletedLocal;

  String get summary =>
      tr('同步完成：拉取记录 {0} 条、追剧 {1} 部，回写进度 {2} 条、追剧 {3} 部，同步删除 {4} 条（回收站可恢复）', [
        pulledHistory,
        pulledFavorites,
        pushedProgress,
        pushedFavorites,
        deletedLocal,
      ]);
}

class HongguoSyncService {
  HongguoSyncService(this.store, this.repository);

  static HongguoSyncService? _shared;
  static LocalStore? _sharedStore;
  static int _sharedEpoch = -1;

  /// 同一用户会话内共享一个服务，避免自动与手动同步并发。
  factory HongguoSyncService.of(LocalStore store, AppRepository repository) {
    final shared = _shared;
    if (shared != null &&
        identical(_sharedStore, store) &&
        _sharedEpoch == store.profileEpoch) {
      return shared;
    }
    final created = HongguoSyncService(store, repository);
    _shared = created;
    _sharedStore = store;
    _sharedEpoch = store.profileEpoch;
    return created;
  }

  final LocalStore store;
  final AppRepository repository;
  late final HongguoSyncState state = HongguoSyncState(store);
  Future<HongguoSyncReport>? _running;
  Timer? _debounce;
  DateTime? _lastAutoSync;

  Future<Map<String, dynamic>> _command(
    String command, [
    Map<String, Object?> payload = const {},
  ]) => repository.sourceAccountCommand(hongguoSourceId, command, payload);

  // ---- 登录 ----

  Future<({String token, String image, int expiresIn, String cookies})>
  loginQr() async {
    final result = await _command('qr');
    return (
      token: result['token'] as String? ?? '',
      image: result['image'] as String? ?? '',
      expiresIn: intValue(result['expiresIn']),
      cookies: result['cookies'] as String? ?? '',
    );
  }

  /// 返回 true 表示扫码确认完成且已保存登录态。
  Future<bool> pollQr(String token, String cookies) async {
    final result = await _command('qrPoll', {
      'token': token,
      'cookies': cookies,
    });
    if (result['done'] == true) {
      await _saveLogin(result['cookie'] as String? ?? '');
      return true;
    }
    return false;
  }

  Future<({String cookies, String masked, int retrySeconds})> sendCode(
    String mobile,
    String cookies,
  ) async {
    final result = await _command('sendCode', {
      'mobile': mobile,
      'cookies': cookies,
    });
    return (
      cookies: result['cookies'] as String? ?? '',
      masked: result['masked'] as String? ?? '',
      retrySeconds: intValue(result['retrySeconds']),
    );
  }

  Future<void> verifyCode(String mobile, String code, String cookies) async {
    final result = await _command('verifyCode', {
      'mobile': mobile,
      'code': code,
      'cookies': cookies,
    });
    await _saveLogin(result['cookie'] as String? ?? '');
  }

  Future<void> _saveLogin(String cookie) async {
    if (cookie.isEmpty) throw StateError(tr('红果登录未完成'));
    await state.load();
    final profile = await _command('profile', {'cookie': cookie});
    await state.update({
      'cookie': cookie,
      'accountId': profile['id'] as String? ?? '',
      'accountName': profile['name'] as String? ?? '',
      'hasSynced': false,
      'knownCloudHistory': const [],
      'knownCloudFavorites': const [],
    });
  }

  Future<void> logout() async {
    await state.load();
    await state.clearAccount();
  }

  // ---- 同步 ----

  Future<HongguoSyncReport> syncNow() {
    final running = _running;
    if (running != null) return running;
    late final Future<HongguoSyncReport> future;
    future = _sync().whenComplete(() {
      if (identical(_running, future)) _running = null;
    });
    _running = future;
    return future;
  }

  Future<HongguoSyncReport> _sync() async {
    await state.load();
    if (!state.loggedIn) throw StateError(tr('请先登录红果账号'));
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    final epoch = store.profileEpoch;
    final cookie = state.cookie;
    final historyResult = await _command('history', {'cookie': cookie});
    final favoritesResult = await _command('favorites', {'cookie': cookie});
    final cloudHistory = [
      for (final row in historyResult['items'] as List? ?? const [])
        if (row is Map) CloudWatch.fromJson(Map<String, dynamic>.from(row)),
    ];
    final cloudFavorites = [
      for (final row in favoritesResult['items'] as List? ?? const [])
        if (row is Map) CloudFavorite.fromJson(Map<String, dynamic>.from(row)),
    ];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final merged = mergeHongguoLibrary(
      localHistory: [
        for (final entry in store.history)
          if (entry.drama.source == hongguoSourceId) entry,
      ],
      localFavorites: [
        for (final drama in store.favorites)
          if (drama.source == hongguoSourceId) drama,
      ],
      meta: store.syncMeta,
      cloudHistory: cloudHistory,
      cloudFavorites: cloudFavorites,
      knownCloudHistory: state.knownCloudHistory,
      knownCloudFavorites: state.knownCloudFavorites,
      knownCloudHistoryAt: state.knownCloudHistoryAt,
      lastSyncMs: state.lastSyncMs,
      trash: state.trash,
      nowMs: nowMs,
      firstSync: !state.hasSynced,
    );

    // 回写官方：追剧增删逐个（失败不阻塞本地合并，下次同步重试，
    // 因为已知集合只记录成功项）。
    final pushedAdd = <String>{};
    for (final sourceId in merged.addFavorites) {
      try {
        await _command('setFavorite', {
          'cookie': cookie,
          'sourceId': sourceId,
          'add': true,
        });
        pushedAdd.add(sourceId);
      } catch (_) {}
    }
    final pushedRemove = <String>{};
    for (final sourceId in merged.removeFavorites) {
      try {
        await _command('setFavorite', {
          'cookie': cookie,
          'sourceId': sourceId,
          'add': false,
        });
        pushedRemove.add(sourceId);
      } catch (_) {}
    }

    // 回写进度：需要集 ID，优先用缓存，缺失时拉详情解析（每轮上限 20 部）。
    final episodeIds = Map<String, String>.of(state.episodeIds);
    final pushItems = <Map<String, Object?>>[];
    final pushedHistoryIds = <String>{};
    for (final entry in merged.pushProgress.take(20)) {
      final sourceId = hongguoSourceIdOf(entry.drama);
      var episodeId = episodeIds['${entry.drama.id}#${entry.episode}'] ?? '';
      if (!_numeric(episodeId)) {
        try {
          final detail = await repository.detail(entry.drama);
          final episode = detail.episodes
              .where((item) => item.number == entry.episode)
              .firstOrNull;
          final tail = episode?.id.split(':').last ?? '';
          if (_numeric(tail)) {
            episodeId = tail;
            episodeIds['${entry.drama.id}#${entry.episode}'] = tail;
          }
        } catch (_) {}
      }
      if (!_numeric(episodeId)) continue;
      pushItems.add({
        'sourceId': sourceId,
        'episodeId': episodeId,
        'episode': entry.episode,
        'position': entry.position.round(),
        'duration': entry.duration.round(),
        'episodes': entry.drama.episodes,
        'updatedAtMs': entry.updatedAt.millisecondsSinceEpoch,
      });
      pushedHistoryIds.add(entry.drama.id);
    }
    var pushedProgress = 0;
    if (pushItems.isNotEmpty) {
      try {
        final result = await _command('pushProgress', {
          'cookie': cookie,
          'items': pushItems,
        });
        pushedProgress = intValue(result['pushed']);
      } catch (_) {
        pushedHistoryIds.clear();
      }
    }

    final applied = await store.applyHongguoLibrary(
      history: merged.history,
      favorites: merged.favorites,
      meta: merged.meta,
      epoch: epoch,
    );
    if (!applied) throw StateError(tr('用户已切换，同步结果未应用'));

    final knownHistory = {
      for (final e in cloudHistory) e.dramaId,
      ...pushedHistoryIds,
    };
    final knownFavorites = {
      for (final f in cloudFavorites)
        if (!pushedRemove.contains(f.sourceId)) f.dramaId,
      for (final sourceId in pushedAdd) '$hongguoSourceId:$sourceId',
    };
    await state.update({
      'hasSynced': true,
      'lastSyncMs': nowMs,
      'knownCloudHistory': knownHistory.toList(),
      'knownCloudHistoryAt': {
        for (final e in cloudHistory) e.dramaId: e.updatedAtMs,
        for (final entry in merged.pushProgress)
          if (pushedHistoryIds.contains(entry.drama.id))
            entry.drama.id: entry.updatedAt.millisecondsSinceEpoch,
      },
      'knownCloudFavorites': knownFavorites.toList(),
      'trash': [for (final item in merged.trash) item.toJson()],
      'episodeIds': episodeIds,
    });
    return HongguoSyncReport(
      pulledHistory: merged.pulledHistory,
      pulledFavorites: merged.pulledFavorites,
      pushedProgress: pushedProgress,
      pushedFavorites: pushedAdd.length + pushedRemove.length,
      deletedLocal: merged.deletedLocal,
    );
  }

  /// 自动同步：启动/前台时调用，30 分钟节流；本地变更后防抖触发。
  void scheduleAutoSync() {
    if (!store.hongguoSync || store.locked) return;
    final last = _lastAutoSync;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 30)) {
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 5), () async {
      await state.load();
      if (!state.loggedIn || !store.hongguoSync || store.locked) return;
      _lastAutoSync = DateTime.now();
      try {
        await syncNow();
      } catch (_) {
        // 自动同步失败静默，下次时机重试；手动同步会给出错误。
      }
    });
  }

  /// 本地历史/追剧变更后调用（防抖 10 秒，2 分钟节流）。
  void onLocalChanged() {
    if (!store.hongguoSync || store.locked) return;
    final last = _lastAutoSync;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 2)) {
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 10), () async {
      await state.load();
      if (!state.loggedIn || !store.hongguoSync || store.locked) return;
      _lastAutoSync = DateTime.now();
      try {
        await syncNow();
      } catch (_) {}
    });
  }

  /// 回收站恢复：清墓碑并把记录放回本地，下次同步回写官方。
  Future<void> restoreTrash(HongguoTrashItem item) async {
    await state.load();
    final epoch = store.profileEpoch;
    final meta = store.syncMeta;
    final historyDeleted = Map<String, int>.of(meta.historyDeletedAt)
      ..remove(item.drama.id);
    final favoriteDeleted = Map<String, int>.of(meta.favoriteDeletedAt)
      ..remove(item.drama.id);
    final favoriteUpdated = Map<String, int>.of(meta.favoriteUpdatedAt);
    final history = [
      for (final entry in store.history)
        if (entry.drama.source == hongguoSourceId) entry,
    ];
    final favorites = [
      for (final drama in store.favorites)
        if (drama.source == hongguoSourceId) drama,
    ];
    if (item.kind == 'history') {
      history.removeWhere((entry) => entry.drama.id == item.drama.id);
      history.add(
        WatchEntry(
          drama: item.drama,
          episode: item.episode > 0 ? item.episode : 1,
          position: item.position,
          duration: item.duration,
          updatedAt: DateTime.now(),
        ),
      );
    } else {
      favorites.removeWhere((drama) => drama.id == item.drama.id);
      favorites.add(item.drama);
      favoriteUpdated[item.drama.id] = DateTime.now().millisecondsSinceEpoch;
    }
    await store.applyHongguoLibrary(
      history: history,
      favorites: favorites,
      meta: meta.copyWith(
        historyDeletedAt: historyDeleted,
        favoriteDeletedAt: favoriteDeleted,
        favoriteUpdatedAt: favoriteUpdated,
      ),
      epoch: epoch,
    );
    await state.update({
      'trash': [
        for (final old in state.trash)
          if (!(old.kind == item.kind && old.drama.id == item.drama.id))
            old.toJson(),
      ],
      // 恢复后从已知云端集合移除，避免下次同步又被当云端删除。
      'knownCloudHistory': [
        for (final id in state.knownCloudHistory)
          if (id != item.drama.id) id,
      ],
      'knownCloudFavorites': [
        for (final id in state.knownCloudFavorites)
          if (id != item.drama.id) id,
      ],
    });
    onLocalChanged();
  }
}
