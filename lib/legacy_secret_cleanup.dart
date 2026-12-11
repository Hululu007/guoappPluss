import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'diary_service.dart';

/// 旧借力/小智已删除，但它们的长 token 还留在系统凭据库
/// （Android KeyStore / iOS·macOS Keychain / Windows DPAPI /
/// Linux libsecret）里：此前 flutter_secure_storage 随功能
/// 一并移除，没有代码能删。现恢复依赖只为启动清理：
/// 删借力长 token、引擎签发 token 表与全部 xiaozhi.* 键，
/// 失败不挡启动、下次启动再清。清理完成前不删依赖。
Future<void> cleanupLegacySecretVault() async {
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
