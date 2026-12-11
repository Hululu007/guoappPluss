import '../secret_vault.dart';

export '../secret_vault.dart';

/// 兼容旧名：小智 token 与借力长 token 共用同一套系统凭据库，
/// 实现见 secret_vault.dart。
typedef XiaozhiSecretVault = SecretVault;
typedef SystemXiaozhiSecretVault = SystemSecretVault;
