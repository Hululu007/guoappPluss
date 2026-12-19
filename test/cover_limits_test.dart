import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/music/platform_search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('响应上限', () {
    test('TMDB 封面上限 8MB，超限抛海报不可用', () async {
      expect(tmdbCoverMaxBytes, 8 * 1024 * 1024);
      expect(
        await collectCoverBytesLimited(
          Stream.fromIterable([
            [1, 2],
            [3],
          ]),
          maxBytes: 3,
        ),
        [1, 2, 3],
      );
      await expectLater(
        collectCoverBytesLimited(
          Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
          maxBytes: 3,
        ),
        throwsA(
          isA<AppFailure>().having((e) => e.message, 'message', '海报暂不可用'),
        ),
      );
    });

    test('音乐平台搜索 JSON 上限 4MB，超限抛 StateError', () async {
      expect(PlatformSearch.maxJsonBytes, 4 * 1024 * 1024);
      expect(
        await PlatformSearch.collectJsonBytesLimited(
          Stream.fromIterable([
            [123, 125],
          ]),
          maxBytes: 2,
        ),
        [123, 125],
      );
      await expectLater(
        PlatformSearch.collectJsonBytesLimited(
          Stream.fromIterable([
            [1, 2, 3],
          ]),
          maxBytes: 2,
        ),
        throwsStateError,
      );
    });
  });

  test('cover force 独立 inflight 去重，不与普通请求串结果', () async {
    final repository = NativeRepository(background: true);
    // TMDB 源但非官方图片域名：在发网络请求前即抛海报不可用，
    // 借此离线验证去重语义（同 key 同 future、force 独立 key）。
    const target = Drama(
      id: 'tmdb:1',
      source: 'tmdb',
      title: '趋势剧',
      cover: 'https://example.com/poster.jpg',
    );
    final force1 = repository.cover(target, force: true);
    final force2 = repository.cover(target, force: true);
    final normal1 = repository.cover(target);
    final normal2 = repository.cover(target);
    expect(identical(force1, force2), isTrue, reason: 'force 并发只发一轮');
    expect(identical(normal1, normal2), isTrue);
    expect(identical(force1, normal1), isFalse, reason: 'force 不搭普通请求');
    await expectLater(force1, throwsA(isA<AppFailure>()));
    await expectLater(normal1, throwsA(isA<AppFailure>()));
    // 完成后 inflight 已摘除，下一轮是新请求。
    final force3 = repository.cover(target, force: true);
    expect(identical(force1, force3), isFalse);
    await expectLater(force3, throwsA(isA<AppFailure>()));
  });
}
