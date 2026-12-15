import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../module_updates.dart';
import '../app_scope.dart';
import 'module_install.dart';

var _checked = false;
var _checking = false;

/// 启动时站源更新傻瓜化：不再弹窗串行打断用户，发现新版直接
/// 静默自动更新（用户此前明确忽略的版本仍尊重，不偷偷装）。
/// 全部成功只给一条非阻塞提示；失败保留旧版继续用，同样只给
/// 一条非阻塞提示说明，细节去模块中心手动更新。
Future<void> checkModuleUpdatesAtStartup(
  BuildContext context,
  LocalStore store,
) async {
  bool allowed() =>
      context.mounted &&
      store.profile.admin &&
      !store.locked &&
      store.checkUpdates &&
      store.transformed &&
      store.configLoaded;
  if (_checked || _checking || !allowed()) return;
  _checking = true;
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  final preferences = ModuleUpdatePreferences(store.preferences);
  final List<ModuleUpdate> updates;
  try {
    final installed = await repository.modules();
    if (installed.isEmpty) {
      _checked = true;
      return;
    }
    updates = availableModuleUpdates(
      installed,
      (await repository.moduleIndex()).entries,
      preferences.ignored,
    );
    _checked = true;
  } catch (_) {
    // 查不到更新就静默跳过：站源旧版照常可用，不打扰启动。
    return;
  } finally {
    _checking = false;
  }
  if (!context.mounted ||
      !allowed() ||
      store.profileEpoch != epoch ||
      updates.isEmpty) {
    return;
  }
  final messenger = ScaffoldMessenger.of(context);
  try {
    final result = await installIndexedModules(
      repository,
      store,
      [for (final update in updates) update.latest],
      enable: false,
      verb: tr('更新'),
      canContinue: () =>
          store.profile.admin && !store.locked && store.profileEpoch == epoch,
    );
    if (!allowed() || store.profileEpoch != epoch) return;
    final text = result.failed == 0
        ? tr('站源已自动更新：{0}', [result.message])
        : result.succeeded == 0
        ? tr('站源自动更新失败，已保留旧版继续使用，可在模块中心手动更新')
        : tr('站源已自动更新 {0} 个，{1} 个失败已保留旧版', [result.succeeded, result.failed]);
    messenger.showSnackBar(SnackBar(content: Text(text)));
  } catch (_) {
    if (allowed() && store.profileEpoch == epoch) {
      messenger.showSnackBar(
        SnackBar(content: Text(tr('站源自动更新失败，已保留旧版继续使用，可在模块中心手动更新'))),
      );
    }
  }
}
