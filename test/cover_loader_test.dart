import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  final started = <String>[];
  final forces = <bool>[];
  final pending = <String, Completer<CoverAsset>>{};

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    forces.add(force);
    return (pending[drama.id] = Completer<CoverAsset>()).future;
  }
}

String _id(int index) => 'hongguo:$index';

void main() {
  testWidgets(
    'force 透传仓储且仍走限流队列',
    (tester) async {
      final repository = _CoverRepository();
      final normal = CoverLoader.request(repository, drama('n1'));
      final forced = CoverLoader.request(repository, drama('n2'), force: true);
      // 首个立即发、第二个按突发延迟排队，force 不绕限流。
      expect(repository.started, ['hongguo:n1']);
      expect(repository.forces, [false]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(repository.started, hasLength(2));
      expect(repository.forces, [false, true]);
      for (final completer in repository.pending.values) {
        if (!completer.isCompleted) {
          completer.complete(const CoverAsset.file(''));
        }
      }
      await normal.asset;
      await forced.asset;
      await tester.pump(const Duration(milliseconds: 250));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'first cover starts at once, burst waits briefly, six at a time',
    (tester) async {
      final repository = _CoverRepository();
      CoverRequest request(int index) =>
          CoverLoader.request(repository, drama('$index'));
      final requests = {
        for (var index = 0; index < 8; index++) index: request(index),
      };

      expect(repository.started, [_id(0)]);
      await tester.pump(const Duration(milliseconds: 100));
      expect(repository.started, [_id(0)]);
      requests[7]!.cancel();
      await tester.pump(const Duration(milliseconds: 60));
      expect(repository.started, [
        for (var index = 0; index < 6; index++) _id(index),
      ]);

      requests[8] = request(8);
      requests[9] = request(9);
      await tester.pump(const Duration(milliseconds: 160));
      expect(repository.started, hasLength(6));

      repository.pending[_id(0)]!.complete(
        const CoverAsset.file('/covers/0.jpg'),
      );
      expect((await requests[0]!.asset).path, '/covers/0.jpg');
      await tester.pump();
      expect(repository.started.last, _id(9));

      requests[8]!.cancel();
      repository.pending[_id(1)]!.completeError(StateError('失败'));
      await expectLater(requests[1]!.asset, throwsStateError);
      await tester.pump();
      expect(repository.started.last, _id(6));

      repository.pending[_id(2)]!.complete(
        const CoverAsset.file('/covers/2.jpg'),
      );
      await tester.pump();
      expect(repository.started, hasLength(8));
      expect(repository.started, isNot(contains(_id(7))));
      expect(repository.started, isNot(contains(_id(8))));

      for (final completer in repository.pending.values) {
        if (!completer.isCompleted) {
          completer.complete(const CoverAsset.file(''));
        }
      }
      await tester.pump();
    },
    // testWidgets 默认超时 10 分钟且 --timeout 压不住，显式封顶 90 秒防挂死拖整步。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
