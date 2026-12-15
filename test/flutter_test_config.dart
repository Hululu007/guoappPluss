import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/source_fixture.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  installSourceFixture();
  // 统一初始化 binding 并 mock 旧凭据库清理走的安全存储 channel：
  // LocalStore 打开时会触发 cleanupLegacySecretVault，未 mock 时
  // plain test 里 Binding 未初始化、widget test 里 MissingPlugin，
  // 失败日志反复写进 Diary（污染无痕 diary 断言），平台实现慢时
  // 还会拖住 openStore。mock 成空凭据库后清理静默成功，与真实
  // 设备上无旧 token 的常态一致；清理逻辑本身不在此测。
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => switch (call.method) {
          'readAll' => <String, String>{},
          _ => null,
        },
      );
  await testMain();
}
