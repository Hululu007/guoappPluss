import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  final started = <String>[];
  final forces = <bool>[];

  /// 每轮请求实际拿到的剧目标题：同封面碰撞时校验补跑轮
  /// 用的是 force 等待者带来的新元数据，不是陈旧一份。
  final titles = <String>[];

  /// 按调用顺序的 completer：同 id 多轮请求不互相覆盖。
  final calls = <Completer<CoverAsset>>[];
  final pending = <String, Completer<CoverAsset>>{};

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    forces.add(force);
    titles.add(drama.title);
    final completer = Completer<CoverAsset>();
    calls.add(completer);
    pending[drama.id] = completer;
    return completer.future;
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

  // 同封面碰撞：普通已开跑时 force 加入不并发第二路，
  // 普通轮结束补跑 force 轮，且补跑用 force 带来的新
  // 元数据（同 id+cover、标题已刷新），不拿陈旧一份。
  testWidgets(
    '普通已开跑 force 加入：结束后补跑且用新元数据',
    (tester) async {
      await tester.pump(const Duration(milliseconds: 250));
      final repository = _CoverRepository();
      final normal = CoverLoader.request(
        repository,
        drama('same1', title: '旧标题'),
      );
      expect(repository.started, ['hongguo:same1'], reason: '普通轮立即开跑');
      final forced = CoverLoader.request(
        repository,
        drama('same1', title: '新标题'),
        force: true,
      );
      await tester.pump();
      expect(repository.started, hasLength(1), reason: '不并发第二路');
      repository.calls[0].complete(const CoverAsset.file('/normal.jpg'));
      expect((await normal.asset).path, '/normal.jpg', reason: '普通等待者拿本轮');
      await tester.pump();
      expect(repository.started, hasLength(2), reason: '普通轮结束补跑 force');
      expect(repository.forces, [false, true]);
      expect(repository.titles, ['旧标题', '新标题'], reason: '补跑用新元数据');
      repository.calls[1].complete(const CoverAsset.file('/force.jpg'));
      expect((await forced.asset).path, '/force.jpg');
      await tester.pump(const Duration(milliseconds: 250));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    '普通轮失败仍补跑 force，新元数据照常传递',
    (tester) async {
      await tester.pump(const Duration(milliseconds: 250));
      final repository = _CoverRepository();
      final normal = CoverLoader.request(
        repository,
        drama('same2', title: '旧标题'),
      );
      final forced = CoverLoader.request(
        repository,
        drama('same2', title: '新标题'),
        force: true,
      );
      repository.calls[0].completeError(StateError('普通轮失败'));
      await expectLater(normal.asset, throwsStateError);
      await tester.pump();
      expect(repository.started, hasLength(2), reason: '失败不吞 force 补跑');
      expect(repository.forces, [false, true]);
      expect(repository.titles, ['旧标题', '新标题']);
      repository.calls[1].complete(const CoverAsset.file('/force.jpg'));
      expect((await forced.asset).path, '/force.jpg');
      await tester.pump(const Duration(milliseconds: 250));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'force 等待者取消后不补跑，普通轮照常交付',
    (tester) async {
      await tester.pump(const Duration(milliseconds: 250));
      final repository = _CoverRepository();
      final normal = CoverLoader.request(repository, drama('same3'));
      final forced = CoverLoader.request(
        repository,
        drama('same3', title: '新标题'),
        force: true,
      );
      forced.cancel();
      await expectLater(forced.asset, throwsStateError);
      repository.calls[0].complete(const CoverAsset.file('/normal.jpg'));
      expect((await normal.asset).path, '/normal.jpg');
      await tester.pump(const Duration(milliseconds: 250));
      expect(repository.started, hasLength(1), reason: '无主 force 不补跑');
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    '普通未开跑 force 加入：原地升级一轮且用新元数据',
    (tester) async {
      await tester.pump(const Duration(milliseconds: 250));
      final repository = _CoverRepository();
      // 先占住突发窗口，第二个 job 进延迟未开跑。
      final first = CoverLoader.request(repository, drama('busy'));
      final normal = CoverLoader.request(
        repository,
        drama('same4', title: '旧标题'),
      );
      final forced = CoverLoader.request(
        repository,
        drama('same4', title: '新标题'),
        force: true,
      );
      expect(repository.started, ['hongguo:busy']);
      await tester.pump(const Duration(milliseconds: 200));
      expect(repository.started, ['hongguo:busy', 'hongguo:same4']);
      expect(repository.forces, [false, true], reason: '升级为 force 一轮');
      expect(repository.titles, ['busy', '新标题'], reason: '本轮就用新元数据');
      for (final completer in repository.calls) {
        if (!completer.isCompleted) {
          completer.complete(const CoverAsset.file('/cover.jpg'));
        }
      }
      await first.asset;
      expect((await normal.asset).path, '/cover.jpg');
      expect((await forced.asset).path, '/cover.jpg');
      await tester.pump(const Duration(milliseconds: 250));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
