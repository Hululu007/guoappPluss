import 'package:duanju_app/hongguo_sync.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(String sourceId, {String title = '剧'}) => Drama(
  id: 'hongguo:$sourceId',
  source: 'hongguo',
  sourceId: sourceId,
  title: title,
  episodes: 80,
);

WatchEntry watch(String sourceId, int updatedAtMs, {int episode = 3}) =>
    WatchEntry(
      drama: drama(sourceId),
      episode: episode,
      position: 120,
      duration: 600,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
    );

CloudWatch cloudWatch(String sourceId, int updatedAtMs, {int episode = 5}) =>
    CloudWatch(
      sourceId: sourceId,
      episodeId: '900$sourceId',
      episode: episode,
      position: 300,
      duration: 600,
      updatedAtMs: updatedAtMs,
      episodes: 80,
      title: '云端剧',
    );

void main() {
  const now = 100000000;

  test('首次同步只并集，不把缺失当删除', () {
    final result = mergeHongguoLibrary(
      localHistory: [watch('1', now - 1000)],
      localFavorites: [drama('2')],
      meta: const SyncMeta(),
      cloudHistory: [cloudWatch('3', now - 2000)],
      cloudFavorites: const [CloudFavorite(sourceId: '4', title: '云追剧')],
      knownCloudHistory: const {},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: true,
    );
    expect(
      result.history.map((e) => e.drama.id),
      containsAll(['hongguo:1', 'hongguo:3']),
    );
    expect(
      result.favorites.map((d) => d.id),
      containsAll(['hongguo:2', 'hongguo:4']),
    );
    expect(result.pushProgress.map((e) => e.drama.id), ['hongguo:1']);
    expect(result.addFavorites, ['2']);
    expect(result.deletedLocal, 0);
  });

  test('冲突以时间新者为准', () {
    final cloudNewer = mergeHongguoLibrary(
      localHistory: [watch('1', now - 5000, episode: 3)],
      localFavorites: const [],
      meta: const SyncMeta(),
      cloudHistory: [cloudWatch('1', now - 1000, episode: 9)],
      cloudFavorites: const [],
      knownCloudHistory: const {'hongguo:1'},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: false,
    );
    expect(cloudNewer.history.single.episode, 9);
    expect(cloudNewer.pushProgress, isEmpty);

    final localNewer = mergeHongguoLibrary(
      localHistory: [watch('1', now - 1000, episode: 12)],
      localFavorites: const [],
      meta: const SyncMeta(),
      cloudHistory: [cloudWatch('1', now - 5000, episode: 9)],
      cloudFavorites: const [],
      knownCloudHistory: const {'hongguo:1'},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: false,
    );
    expect(localNewer.history.single.episode, 12);
    expect(localNewer.pushProgress.single.episode, 12);
  });

  test('本地删除墓碑压过云端旧记录且进回收站', () {
    final result = mergeHongguoLibrary(
      localHistory: const [],
      localFavorites: const [],
      meta: SyncMeta(historyDeletedAt: {'hongguo:1': now - 1000}),
      cloudHistory: [cloudWatch('1', now - 5000)],
      cloudFavorites: const [],
      knownCloudHistory: const {'hongguo:1'},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: false,
    );
    expect(result.history, isEmpty);
    expect(result.trash.single.origin, 'local');
    expect(result.meta.historyDeletedAt['hongguo:1'], now - 1000);
  });

  test('官方删除历史同步到本地并进回收站', () {
    final result = mergeHongguoLibrary(
      localHistory: [watch('1', now - 50000)],
      localFavorites: const [],
      meta: const SyncMeta(),
      cloudHistory: const [],
      cloudFavorites: const [],
      knownCloudHistory: const {'hongguo:1'},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: false,
      knownCloudHistoryAt: {'hongguo:1': now - 50000},
      lastSyncMs: now - 40000,
    );
    expect(result.history, isEmpty);
    expect(result.trash.single.origin, 'cloud');
    expect(result.deletedLocal, 1);
  });

  test('上次同步后本地又看过不被官方删除误伤', () {
    final result = mergeHongguoLibrary(
      localHistory: [watch('1', now - 1000)],
      localFavorites: const [],
      meta: const SyncMeta(),
      cloudHistory: const [],
      cloudFavorites: const [],
      knownCloudHistory: const {'hongguo:1'},
      knownCloudFavorites: const {},
      trash: const [],
      nowMs: now,
      firstSync: false,
      knownCloudHistoryAt: {'hongguo:1': now - 50000},
      lastSyncMs: now - 40000,
    );
    expect(result.history.single.drama.id, 'hongguo:1');
    expect(result.pushProgress.single.drama.id, 'hongguo:1');
    expect(result.deletedLocal, 0);
  });

  test('追剧本地删除回写官方，官方取消同步本地', () {
    final localDeleted = mergeHongguoLibrary(
      localHistory: const [],
      localFavorites: const [],
      meta: SyncMeta(favoriteDeletedAt: {'hongguo:2': now - 1000}),
      cloudHistory: const [],
      cloudFavorites: const [
        CloudFavorite(sourceId: '2', title: '剧', collectedAtMs: 1000),
      ],
      knownCloudHistory: const {},
      knownCloudFavorites: const {'hongguo:2'},
      trash: const [],
      nowMs: now,
      firstSync: false,
    );
    expect(localDeleted.favorites, isEmpty);
    expect(localDeleted.removeFavorites, ['2']);

    final cloudDeleted = mergeHongguoLibrary(
      localHistory: const [],
      localFavorites: [drama('2')],
      meta: SyncMeta(favoriteUpdatedAt: {'hongguo:2': 1000}),
      cloudHistory: const [],
      cloudFavorites: const [],
      knownCloudHistory: const {},
      knownCloudFavorites: const {'hongguo:2'},
      trash: const [],
      nowMs: now,
      firstSync: false,
      lastSyncMs: now - 40000,
    );
    expect(cloudDeleted.favorites, isEmpty);
    expect(cloudDeleted.trash.single.kind, 'favorite');
    expect(cloudDeleted.deletedLocal, 1);
  });
}
