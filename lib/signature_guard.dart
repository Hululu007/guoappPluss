/// 安卓包签名指纹校验（防君子不防小人）：只有官方签名
/// 的安装包正常运行，别人拉源码重签名/改包重签会被拦
/// 到停用页。源码公开，删掉这段校验仍可绕过——定位是
/// 抬高倒卖/冒充门槛，不冒充强防破解。
///
/// 指纹是公开信息（可从已发 APK 提取），不需要私钥。
/// 换签名密钥时把新指纹加进集合再发版，旧指纹保留
/// 一版过渡，避免老包覆盖升级前被误拦。
const officialSignatureSha256 = <String>{
  '14e12d97b465ed08d64bea5e73a778deeefc6aad40552844de88b74da0ba2a2b',
};

/// 明确不符才拦：指纹为空（非安卓/调试包/读取失败）
/// 一律放行，宁可放行不可误杀官方用户。
bool signatureBlocked(String fingerprint) {
  final normalized = fingerprint.trim().toLowerCase().replaceAll(':', '');
  if (normalized.isEmpty) return false;
  return !officialSignatureSha256.contains(normalized);
}
