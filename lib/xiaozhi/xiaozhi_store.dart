import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import '../local_store.dart';
import 'xiaozhi_secrets.dart';

/// 小智全部本机状态的持久化：设备身份、OTA endpoint、绑定状态、
/// 会话记忆与聊天记录，统一落 `users/<id>/xiaozhi.json`。
///
/// 不进 WebDAV 同步（设备身份本就不该跨设备）；写入走串行队列，
/// 用户切换（profileEpoch 变化）或锁定后拒绝落盘，避免串号。
///
/// 账号 token 与会话 token（[secretKeys]）不落明文文件，走系统凭据库
/// （见 xiaozhi_secrets.dart），内存中以 [_secrets] 持有，文件里只留
/// `secretStorage` 标记（secure / plaintext-degraded）。
/// 旧版本明文 token 在 [load] 时自动迁移进凭据库并从文件删除
/// （含 .bak 备份副本）。明文回退只允许 Linux 无 Secret Service：
/// 暂以明文存文件、标记 plaintext-degraded。安卓/Windows/iOS/macOS
/// 凭据库不可用时绝不明文落盘：token 只留内存（重启需重新登录）、
/// 标记 unavailable。两种情况 [secretsDegraded] 均为真供 UI 提示，
/// 凭据库恢复后自动再迁移，不静默降级。
class XiaozhiStore {
  XiaozhiStore(
    this.store, {
    XiaozhiSecretVault? vault,
    bool? allowPlaintextFallback,
  }) : _vault = vault ?? const SystemXiaozhiSecretVault(),
       _allowPlaintextFallback = allowPlaintextFallback ?? Platform.isLinux;

  final LocalStore store;
  final XiaozhiSecretVault _vault;

  /// 仅 Linux（无 Secret Service）允许明文回退；其余平台禁止。
  final bool _allowPlaintextFallback;
  Map<String, Object?> _data = {};
  final Map<String, String> _secrets = {};

  /// 当前以明文存在文件里的 secret 键（仅 Linux 降级），其余 secret 只在凭据库。
  final Set<String> _plaintextSecrets = {};

  /// 凭据库不可用且不允许明文回退、只留内存的 secret 键。
  final Set<String> _unavailableSecrets = {};
  Future<void>? _loading;
  Future<void> _queue = Future<void>.value();
  late final int _epoch = store.profileEpoch;
  late final String _profileId = store.profile.id;

  static const secretKeys = {'accountToken', 'wsToken'};
  static const _storageMarker = 'secretStorage';
  static const _tombstoneKey = 'secretDeleted';
  static const _vaultTimeout = Duration(seconds: 10);

  String get _file => 'users/$_profileId/xiaozhi.json';

  String get _storageMarkerValue => _plaintextSecrets.isNotEmpty
      ? 'plaintext-degraded'
      : _unavailableSecrets.isNotEmpty
      ? 'unavailable'
      : 'secure';

  String _vaultKey(String key) => 'xiaozhi.$_profileId.$key';

  /// 有 token 正以明文落盘（凭据库不可用降级中），UI 应明确提示。
  bool get secretsDegraded =>
      _plaintextSecrets.isNotEmpty || _unavailableSecrets.isNotEmpty;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await store.files.read(_file);
      if (raw is Map) _data = Map<String, Object?>.from(raw);
    } on FormatException {
      // 主文件与 .bak 都损坏：改名保留原文件再从空开始，
      // 不能让下一次 update 直接覆盖掉可恢复的 token/记录。
      await store.files.quarantine(_file).catchError((Object _) {});
      _data = {};
    } catch (_) {
      _data = {};
    }
    if (store.locked || store.profileEpoch != _epoch) return;
    await _loadSecrets();
  }

  /// 读凭据库、迁移旧明文、处理删除墓碑；文件有变化时落盘清理明文。
  Future<void> _loadSecrets() async {
    var fileChanged = false;
    var scrubBackup = false;
    final tombstones = _tombstones();
    for (final key in secretKeys) {
      final plaintext = _data[key] is String ? _data[key] as String : '';
      if (tombstones.contains(key)) {
        // 上次删除时凭据库不可用，旧 token 还在库里：重试删除且不读回，
        // 避免已退出的账号在下次启动“复活”。
        try {
          await _vault.delete(_vaultKey(key)).timeout(_vaultTimeout);
          tombstones.remove(key);
          fileChanged = true;
        } catch (_) {
          // 仍删不掉就保留墓碑，下次再试；期间不暴露该 token。
        }
        if (_data.remove(key) != null) {
          fileChanged = true;
          scrubBackup = true;
        }
        continue;
      }
      if (plaintext.isNotEmpty) {
        // 文件里有明文即为最新值（安全模式下文件不存 secret）：
        // 旧版遗留或降级期间写入，迁移进凭据库后删明文。
        _secrets[key] = plaintext;
        try {
          await _vault.write(_vaultKey(key), plaintext).timeout(_vaultTimeout);
          final readBack = await _vault
              .read(_vaultKey(key))
              .timeout(_vaultTimeout);
          if (readBack != plaintext) {
            throw StateError('凭据库回读不一致');
          }
          _data.remove(key);
          fileChanged = true;
          scrubBackup = true;
        } catch (_) {
          if (_allowPlaintextFallback) {
            _plaintextSecrets.add(key);
          } else {
            // 非 Linux 不留明文：清文件（含 .bak），本次会话内存可用。
            _unavailableSecrets.add(key);
            _data.remove(key);
            fileChanged = true;
            scrubBackup = true;
          }
        }
        continue;
      }
      if (_data.containsKey(key)) {
        _data.remove(key);
        fileChanged = true;
        scrubBackup = true;
      }
      try {
        final value = await _vault.read(_vaultKey(key)).timeout(_vaultTimeout);
        if (value != null && value.isNotEmpty) _secrets[key] = value;
      } catch (_) {
        // 凭据库读不了且文件无明文：token 暂不可用（表现为未登录），
        // 不销毁库里的数据，凭据库恢复后下次启动自动读回。
      }
    }
    _writeTombstones(tombstones);
    final marker = _storageMarkerValue;
    if (_data[_storageMarker] != marker) {
      _data[_storageMarker] = marker;
      fileChanged = true;
    }
    if (fileChanged) {
      await _persist(scrubBackup: scrubBackup);
    }
  }

  Set<String> _tombstones() {
    final raw = _data[_tombstoneKey];
    return {
      if (raw is List)
        for (final item in raw)
          if (item is String && secretKeys.contains(item)) item,
    };
  }

  void _writeTombstones(Set<String> tombstones) {
    if (tombstones.isEmpty) {
      _data.remove(_tombstoneKey);
    } else {
      _data[_tombstoneKey] = tombstones.toList()..sort();
    }
  }

  Object? get(String key) =>
      secretKeys.contains(key) ? _secrets[key] : _data[key];

  String text(String key) {
    if (secretKeys.contains(key)) return _secrets[key] ?? '';
    return _data[key] is String ? _data[key] as String : '';
  }

  bool flag(String key) => _data[key] == true;

  int number(String key) => _data[key] is num ? (_data[key] as num).toInt() : 0;

  /// 串行写入；锁定或用户已切换时静默丢弃。patch 值传 null 表示删键。
  /// secret 键先写凭据库、成功后才落文件（文件不含明文）；凭据库失败
  /// 则明文降级落文件并标记，见类注释。
  Future<void> update(Map<String, Object?> patch) {
    final secretPatch = <String, String>{};
    for (final entry in patch.entries) {
      if (secretKeys.contains(entry.key)) {
        final value = entry.value is String ? entry.value as String : '';
        secretPatch[entry.key] = value;
        if (value.isEmpty) {
          _secrets.remove(entry.key);
        } else {
          _secrets[entry.key] = value;
        }
      } else if (entry.value == null) {
        _data.remove(entry.key);
      } else {
        _data[entry.key] = entry.value;
      }
    }
    _queue = _queue.then((_) async {
      if (store.locked || store.profileEpoch != _epoch) return;
      var scrubBackup = false;
      for (final entry in secretPatch.entries) {
        scrubBackup = await _storeSecret(entry.key, entry.value) || scrubBackup;
      }
      if (secretPatch.isNotEmpty) {
        _data[_storageMarker] = _storageMarkerValue;
      }
      try {
        await _persist(scrubBackup: scrubBackup);
      } catch (_) {
        // 落盘失败不阻塞对话，下次写入会带上最新快照。
      }
    });
    return _queue;
  }

  /// 把单个 secret 写进凭据库（空值即删除）；返回文件明文是否被
  /// 移除/改动（需要连 .bak 一起清理）。
  Future<bool> _storeSecret(String key, String value) async {
    final oldPlaintext = _data[key] is String ? _data[key] as String : '';
    final hadPlaintext = oldPlaintext.isNotEmpty;
    if (value.isEmpty) {
      _data.remove(key);
      _plaintextSecrets.remove(key);
      _unavailableSecrets.remove(key);
      try {
        await _vault.delete(_vaultKey(key)).timeout(_vaultTimeout);
        final tombstones = _tombstones()..remove(key);
        _writeTombstones(tombstones);
      } catch (_) {
        // 删不掉就留墓碑，下次启动重试且不读回旧 token。
        final tombstones = _tombstones()..add(key);
        _writeTombstones(tombstones);
      }
      return hadPlaintext;
    }
    try {
      await _vault.write(_vaultKey(key), value).timeout(_vaultTimeout);
      _data.remove(key);
      _plaintextSecrets.remove(key);
      _unavailableSecrets.remove(key);
      final tombstones = _tombstones()..remove(key);
      _writeTombstones(tombstones);
      return hadPlaintext;
    } catch (_) {
      if (_allowPlaintextFallback) {
        // 仅 Linux：明文降级并明确标记，不假装已加密。
        _data[key] = value;
        _plaintextSecrets.add(key);
        return hadPlaintext && oldPlaintext != value;
      }
      // 安卓/Windows 等：绝不明文落盘，只留内存并标记不可用。
      _data.remove(key);
      _plaintextSecrets.remove(key);
      _unavailableSecrets.add(key);
      return hadPlaintext;
    }
  }

  /// 落盘当前快照。安全模式的 secret 永不进文件（防御性剔除）；
  /// [scrubBackup] 时连写两次，让 .bak 备份副本也不再含旧明文
  /// （LocalFiles 每次写入把上一版改名为 .bak）。
  Future<void> _persist({bool scrubBackup = false}) async {
    final snapshot = Map<String, Object?>.of(_data);
    for (final key in secretKeys) {
      if (!_plaintextSecrets.contains(key)) snapshot.remove(key);
    }
    await store.files.write(_file, snapshot);
    if (scrubBackup) {
      await store.files.write(_file, snapshot);
    }
  }

  Future<void> remove(List<String> keys) =>
      update({for (final key in keys) key: null});

  // ---- 设备身份 ----

  /// 本地管理位 MAC（首字节 0x02），不会与真实路由器 MAC 冲突。
  String get deviceId {
    var mac = text('mac');
    if (mac.isEmpty) {
      final random = Random.secure();
      final bytes = List.generate(6, (_) => random.nextInt(256));
      bytes[0] = (bytes[0] & 0xFC) | 0x02;
      mac = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':');
      unawaited(update({'mac': mac, 'uuid': _uuid()}));
    }
    return mac;
  }

  String get clientId {
    var uuid = text('uuid');
    if (uuid.isEmpty) {
      uuid = _uuid();
      unawaited(update({'uuid': uuid}));
    }
    return uuid;
  }

  static String _uuid() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// 换一套设备身份（智能体被删等自愈场景），旧绑定随之作废。
  Future<void> resetIdentity() async {
    await remove([
      'mac',
      'uuid',
      'code',
      'message',
      'bound',
      'boundAt',
      'wsUrl',
      'wsToken',
      'boundAgentId',
    ]);
    // 触发重新生成并落盘。
    deviceId;
    clientId;
  }
}
