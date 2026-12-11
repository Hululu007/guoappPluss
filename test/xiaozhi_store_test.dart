import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_secrets.dart';
import 'package:duanju_app/xiaozhi/xiaozhi_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';

class _FakeVault implements XiaozhiSecretVault {
  final values = <String, String>{};
  bool available = true;

  void _check() {
    if (!available) throw StateError('凭据库不可用');
  }

  @override
  Future<String?> read(String key) async {
    _check();
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _check();
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _check();
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({LocalStore store, File file})> setup(
    Map<String, Object?> initial,
  ) async {
    final files = temporaryFiles();
    final store = await openStore(const {}, null, files);
    final file = File(
      path.join(files.root.path, 'users', 'default', 'xiaozhi.json'),
    );
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(initial));
    // .bak 里也放一份旧明文，迁移后必须一并清理。
    await File('${file.path}.bak').writeAsString(jsonEncode(initial));
    return (store: store, file: file);
  }

  test('旧明文 token 迁移进凭据库并从文件与 .bak 删除', () async {
    final (:store, :file) = await setup({
      'accountToken': 'secret-a',
      'wsToken': 'secret-w',
      'bound': true,
    });
    final vault = _FakeVault();
    final xstore = XiaozhiStore(store, vault: vault);
    await xstore.load();

    expect(xstore.text('accountToken'), 'secret-a');
    expect(xstore.text('wsToken'), 'secret-w');
    expect(xstore.secretsDegraded, isFalse);
    expect(vault.values.values, containsAll(['secret-a', 'secret-w']));
    for (final candidate in [file, File('${file.path}.bak')]) {
      final content = await candidate.readAsString();
      expect(content, isNot(contains('secret-a')));
      expect(content, isNot(contains('secret-w')));
      expect(jsonDecode(content)['secretStorage'], 'secure');
    }
  });

  test('新 token 只进凭据库，删除后不复活', () async {
    final (:store, :file) = await setup({});
    final vault = _FakeVault();
    final xstore = XiaozhiStore(store, vault: vault);
    await xstore.load();
    await xstore.update({'accountToken': 'fresh'});
    expect(await file.readAsString(), isNot(contains('fresh')));
    expect(vault.values.values, contains('fresh'));

    await xstore.remove(['accountToken']);
    expect(xstore.text('accountToken'), '');
    expect(vault.values, isEmpty);

    final reopened = XiaozhiStore(store, vault: vault);
    await reopened.load();
    expect(reopened.text('accountToken'), '');
  });

  test('凭据库不可用时明文降级并标记，恢复后自动迁移', () async {
    final (:store, :file) = await setup({'accountToken': 'legacy'});
    final vault = _FakeVault()..available = false;
    final xstore = XiaozhiStore(
      store,
      vault: vault,
      allowPlaintextFallback: true,
    );
    await xstore.load();

    expect(xstore.text('accountToken'), 'legacy');
    expect(xstore.secretsDegraded, isTrue);
    final degraded = jsonDecode(await file.readAsString());
    expect(degraded['secretStorage'], 'plaintext-degraded');
    expect(degraded['accountToken'], 'legacy');

    vault.available = true;
    final reopened = XiaozhiStore(store, vault: vault);
    await reopened.load();
    expect(reopened.secretsDegraded, isFalse);
    expect(reopened.text('accountToken'), 'legacy');
    expect(await file.readAsString(), isNot(contains('legacy')));
  });

  test('非 Linux 凭据库不可用不明文落盘，只留内存并标记', () async {
    final (:store, :file) = await setup({'accountToken': 'legacy'});
    final vault = _FakeVault()..available = false;
    final xstore = XiaozhiStore(
      store,
      vault: vault,
      allowPlaintextFallback: false,
    );
    await xstore.load();
    expect(xstore.text('accountToken'), 'legacy');
    expect(xstore.secretsDegraded, isTrue);
    for (final candidate in [file, File('${file.path}.bak')]) {
      expect(await candidate.readAsString(), isNot(contains('legacy')));
    }
    expect(
      jsonDecode(await file.readAsString())['secretStorage'],
      'unavailable',
    );
    await xstore.update({'wsToken': 'fresh-ws'});
    expect(await file.readAsString(), isNot(contains('fresh-ws')));
  });

  test('删除时凭据库不可用留墓碑，恢复后删掉且不读回', () async {
    final (:store, :file) = await setup({});
    final vault = _FakeVault();
    final xstore = XiaozhiStore(store, vault: vault);
    await xstore.load();
    await xstore.update({'accountToken': 'to-clear'});

    vault.available = false;
    await xstore.remove(['accountToken']);
    expect(xstore.text('accountToken'), '');
    expect(jsonDecode(await file.readAsString())['secretDeleted'], [
      'accountToken',
    ]);

    vault.available = true;
    final reopened = XiaozhiStore(store, vault: vault);
    await reopened.load();
    expect(reopened.text('accountToken'), '');
    expect(vault.values, isEmpty);
  });
}
