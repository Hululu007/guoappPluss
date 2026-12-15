import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'diary_service.dart';

/// 旧借力/小智已删除，但它们的长 token 还留在系统凭据库
/// （Android KeyStore / iOS·macOS Keychain / Windows DPAPI /
/// Linux libsecret）里：此前 flutter_secure_storage 随功能
/// 一并移除，没有代码能删。现恢复依赖只为启动清理：
/// 删借力长 token、引擎签发 token 表与全部 xiaozhi.* 键，
/// 失败不挡启动、下次启动再清。清理完成前不删依赖。
///
/// 每进程只跑一次且调用方不 await：此前 LocalStore._load 每次
/// 打开/切用户都 await readAll，平台凭据库慢或无实现时直接拖住
/// 启动（测试 FakeAsync 里 5 秒 timeout 是假时钟、永不触发，
/// openStore 整段挂死）；失败日志也随每次打开反复写 Diary，
/// 污染无痕播放的 diary 断言。进程内只清一次与「下次启动再清」
/// 口径一致。
Future<void>? _cleanupOnce;

Future<void> cleanupLegacySecretVault() =>
    _cleanupOnce ??= _cleanupLegacySecretVault();

Future<void> _cleanupLegacySecretVault() async {
  const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  try {
    final all = await storage.readAll().timeout(
      const Duration(seconds: 5),
    );
    final keys = all.keys.where(
      (key) =>
          key == 'python-borrow-long-token' ||
          key == 'python-engine-issued-tokens' ||
          key.startsWith('xiaozhi.'),
    );
    for (final key in keys) {
      await storage.delete(key: key).timeout(const Duration(seconds: 5));
    }
  } catch (error) {
    DiaryService.addThrottled(
      'legacy-secret-vault-cleanup',
      '[存储] 旧借力/小智凭据库清理失败，下次启动再清：$error',
    );
  }
}
