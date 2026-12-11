import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 系统凭据库抽象，方便测试注入假实现。小智 token、借力引擎
/// 长 token 等长期凭据都收进这里，不明文落 settings。
///
/// 生产实现 [SystemSecretVault] 走 flutter_secure_storage：
/// - Android/TV：Android KeyStore 包裹的 AES-GCM（API 23+，本应用 minSdk 24）
/// - iOS：Keychain
/// - macOS：旧版 Keychain（usesDataProtectionKeychain: false，避免
///   keychain-access-groups entitlement 与 provisioning 要求，
///   否则未签名/自签分发会起不来）
/// - Windows：DPAPI
/// - Linux：libsecret / Secret Service（构建需 libsecret-1-dev，
///   AppImage 随包捆绑 libsecret；运行时无 Secret Service 时调用报错，
///   由调用方降级并明确标注，不假装已加密）
abstract interface class SecretVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SystemSecretVault implements SecretVault {
  const SystemSecretVault([
    this._storage = const FlutterSecureStorage(
      // resetOnError: false：KeyStore 出错时把错误抛给上层降级处理，
      // 不要让插件静默清空全部凭据。
      aOptions: AndroidOptions(resetOnError: false),
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  ]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
