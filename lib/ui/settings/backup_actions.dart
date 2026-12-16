import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';

Future<T> _runFilePicker<T>(Future<T> Function() work) async {
  try {
    return await work();
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
    }
    rethrow;
  }
}

/// TV/无文件管理器设备兜底目录：与本地资源统一 Download/Candy。
Directory _candyDir() => Platform.isAndroid
    ? Directory('/storage/emulated/0/Download/Candy')
    : Directory(
        '${Platform.environment['HOME'] ?? Directory.systemTemp.path}/Download/Candy',
      );

Future<String> _writeBackupFallback(String fileName, String content) async {
  final dir = _candyDir();
  await dir.create(recursive: true);
  final file = File('${dir.path}/$fileName');
  await file.writeAsString(content, flush: true);
  return file.path;
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) async {
  final repository = AppScope.of(context).repository;
  final List<String> modules;
  try {
    modules = [for (final module in await repository.modules()) module.id];
  } catch (failure) {
    throw StateError(tr('无法读取已安装模块，尚未写出备份文件：{0}', [failure]));
  }
  final content = await store.exportBackup(modules: modules);
  final fileName =
      '$appSlug-backup-${DateTime.now().toIso8601String().substring(0, 10)}.json';
  String? saved;
  try {
    saved = await _runFilePicker(
      () => FilePicker.saveFile(
        fileName: fileName,
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: 'application/json',
      ),
    );
  } catch (_) {
    saved = null;
  }
  if (saved != null) return tr('备份已保存：{0}', [saved]);
  // TV 常无系统文件管理器，saveFile 返回空/报错：直接写
  // Download/Candy 并报路径，绝不点了没反应、没有备份包。
  final path = await _writeBackupFallback(fileName, content);
  return tr('备份已保存：{0}', [path]);
}

Future<String?> _pickBackup(BuildContext context) async {
  PlatformFile? file;
  try {
    file = await _runFilePicker(
      () => FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      ),
    );
  } catch (_) {
    file = null;
  }
  if (file == null) {
    // TV 无文件管理器：扫 Download/Candy 里的备份包让遥控选。
    if (!context.mounted) return null;
    return _pickBackupFromCandyDir(context);
  }
  final size = await file.length();
  if (size == null || size > 8 * 1024 * 1024) {
    throw FormatException(tr('备份文件过大或无法读取'));
  }
  return utf8.decode(await file.readAsBytes());
}

Future<String?> restoreBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup(context);
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  final modules = (data['modules'] as List?)?.length ?? 0;
  final accepted = await _confirm(
    context,
    title: tr('恢复备份？'),
    message: [
      modules > 0
          ? tr('包含 {0} 个用户、{1} 个模块。', [
              (data['profiles'] as List).length,
              modules,
            ])
          : tr('包含 {0} 个用户。', [(data['profiles'] as List).length]),
      tr('将替换本机的用户、追剧、观看记录、偏好设置和站源开关；已下载视频保留。'),
      modules > 0
          ? tr('恢复后使用备份内的管理员密码登录，并可选择安装本机缺少的模块。')
          : tr('恢复后使用备份内的管理员密码登录。'),
    ].join(),
    action: tr('恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  final navigator = Navigator.of(context);
  await store.importBackup(content);
  navigator.popUntil((route) => route.isFirst);
  return null;
}

Future<String?> recoverBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup(context);
  if (content == null || !context.mounted) return null;
  store.validateBackup(content);
  final accepted = await _confirm(
    context,
    title: tr('从备份恢复用户与记录？'),
    message: tr('将使用这份备份替换损坏的用户配置、追剧、观看记录和偏好设置；已下载视频保留。建议先导出原始配置。'),
    action: tr('继续恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  await showPasswordDialog(
    context,
    title: tr('验证管理员'),
    helper: tr('原配置或备份中的管理员密码'),
    onSubmit: (pin) => store.recoverBackup(content, pin: pin),
  );
  return null;
}

Future<String?> exportRecoveryFile(LocalStore store) async {
  final content = await store.exportRecoveryData();
  String? saved;
  try {
    saved = await _runFilePicker(
      () => FilePicker.saveFile(
        fileName: '$appSlug-recovery.json',
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: 'application/json',
      ),
    );
  } catch (_) {
    saved = null;
  }
  if (saved != null) return tr('原始配置已保存：{0}', [saved]);
  final path = await _writeBackupFallback('$appSlug-recovery.json', content);
  return tr('原始配置已保存：{0}', [path]);
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: Text(message),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ),
    ],
  ),
);

Future<String?> _pickBackupFromCandyDir(BuildContext context) async {
  final dir = _candyDir();
  final files = <File>[];
  try {
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.json')) {
          files.add(entity);
        }
      }
    }
  } catch (_) {}
  files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  if (!context.mounted) return null;
  if (files.isEmpty) {
    throw AppFailure(tr('没找到备份包：先点「导出备份」生成，或把备份 json 放到 Download/Candy 再恢复'));
  }
  final picked = await showDialog<File>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('选择备份包')),
      content: SizedBox(
        width: 480,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final file in files.take(20))
              ListTile(
                autofocus: file == files.first,
                title: Text(file.uri.pathSegments.last),
                subtitle: Text(file.path),
                onTap: () => Navigator.pop(context, file),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ],
    ),
  );
  if (picked == null) return null;
  if (await picked.length() > 8 * 1024 * 1024) {
    throw FormatException(tr('备份文件过大或无法读取'));
  }
  return picked.readAsString();
}
