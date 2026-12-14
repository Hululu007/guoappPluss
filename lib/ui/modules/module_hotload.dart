import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'module_export.dart';

/// 热加载模块：扫描模块包固定目录，把用户自己放进去的 zip 列出来直接安装。
///
/// 安卓优先按文件路径读取（低版本系统或用户已开启「所有文件访问」）；
/// 没开权限时退回 MediaStore，只能看到本应用自己写进去的那部分包。
/// 桌面端直接扫应用文档目录下的同一个相对路径。
const _channel = MethodChannel('duanju/updater');

class ModuleArchiveFile {
  const ModuleArchiveFile({
    required this.name,
    required this.location,
    this.relativePath = '',
    this.size = 0,
    this.modified,
  });
  final String name;
  final String location;

  /// 相对扫描目录（安卓 `Download/Candy/modules`）的路径，
  /// 正斜杠分隔。同一文件被路径扫描与 MediaStore 各看到一次时
  /// 靠它去重；同名包放在不同子目录靠它区分，不能只按
  /// 文件名+大小去重误杀。
  final String relativePath;
  final int size;
  final DateTime? modified;

  /// 所在子目录（相对扫描目录），根目录的包为空。列表里同名
  /// 包靠它区分层级。
  String get directoryLabel {
    final slash = relativePath.lastIndexOf('/');
    return slash < 0 ? '' : relativePath.substring(0, slash);
  }

  String get sizeLabel {
    if (size <= 0) return '—';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  String get modifiedLabel {
    final time = modified;
    if (time == null) return '';
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}

/// 热加载只有一个扫描目录：安卓固定
/// `/storage/emulated/0/Download/Candy/modules`，其它平台为应用文档目录下
/// 的 Candy/modules。自定义路径、应用外部兜底目录都不再扫描，界面也
/// 只显示这一个地址。[installedPath] 是已安装模块的应用内部目录，
/// 只供对比对话框说明，不是扫描目录、不在热加载页签显示。
class ModuleDirectories {
  const ModuleDirectories({
    required this.archivePath,
    required this.installedPath,
  });

  /// 唯一的 .zip 模块包扫描目录（在线下载也落这里）。
  final String archivePath;

  /// 已安装模块的应用内部目录（不是 zip，热加载不扫描这里）。
  final String installedPath;
}

/// 安卓唯一的模块包目录，与原生 saveArchive/listModuleArchives 一致。
const androidModuleArchivePath = '/storage/emulated/0/Download/Candy/modules';

Future<ModuleDirectories> moduleDirectories() async {
  final support = await getApplicationSupportDirectory();
  return ModuleDirectories(
    archivePath: Platform.isAndroid
        ? androidModuleArchivePath
        : (await moduleArchiveDirectory()).path,
    installedPath: '${support.path}/modules',
  );
}

/// 合并扫到的模块包：同一文件被两个入口看到（公共目录路径 +
/// MediaStore）只留一份，靠相对扫描目录的路径去重；
/// 同名同大小但在不同子目录是两个包，都保留。按修改时间倒序。
List<ModuleArchiveFile> mergeModuleArchives(Iterable<ModuleArchiveFile> files) {
  final seen = <String>{};
  final merged = <ModuleArchiveFile>[];
  for (final file in files) {
    if (file.name.isEmpty || file.location.isEmpty) continue;
    final key = file.relativePath.isNotEmpty
        ? 'rel:${file.relativePath}'
        : 'loc:${file.location}';
    if (!seen.add(key)) continue;
    merged.add(file);
  }
  merged.sort((a, b) {
    final left = a.modified, right = b.modified;
    if (left != null && right != null && left != right) {
      return right.compareTo(left);
    }
    if (left == null && right != null) return 1;
    if (left != null && right == null) return -1;
    return a.relativePath.compareTo(b.relativePath);
  });
  return merged;
}

/// 热加载扫描的子目录层级上限：扫描目录下最多再深 4 层子目录
/// （连文件夹拷入的 `整包/modules/包.zip` 是 2 层，足够），
/// 与安卓原生 walkTopDown 的深度口径一致。限深同时防符号
/// 链接环把扫描拖进无限递归。
const moduleArchiveMaxSubdirectoryDepth = 4;

/// 扫描文件数上限：扫描目录被塞进海量 zip 时不把列表撑爆。
const _moduleArchiveMaxFiles = 5000;

/// 递归扫描一个目录（含子目录）里的 .zip 模块包。
/// 不跟随目录符号链接（防环），单个子目录不可读只跳过它，
/// 不让整个扫描失败；指向 zip 文件的符号链接照常列出。
List<ModuleArchiveFile> scanModuleArchiveDirectory(Directory directory) {
  if (!directory.existsSync()) return const [];
  final found = <ModuleArchiveFile>[];
  // 栈里是（目录，相对扫描目录的路径，子目录深度）。
  final stack = <(Directory, String, int)>[(directory, '', 0)];
  while (stack.isNotEmpty && found.length < _moduleArchiveMaxFiles) {
    final (current, prefix, depth) = stack.removeLast();
    final List<FileSystemEntity> entities;
    try {
      entities = current.listSync(followLinks: false);
    } catch (_) {
      continue;
    }
    for (final entity in entities) {
      final name = entity.path
          .split(Platform.pathSeparator)
          .where((part) => part.isNotEmpty)
          .last;
      final relative = prefix.isEmpty ? name : '$prefix/$name';
      if (entity is Directory) {
        if (name.startsWith('.')) continue;
        if (depth < moduleArchiveMaxSubdirectoryDepth) {
          stack.add((entity, relative, depth + 1));
        }
        continue;
      }
      if (!name.toLowerCase().endsWith('.zip')) continue;
      final isFile =
          entity is File ||
          (entity is Link &&
              FileSystemEntity.typeSync(entity.path) ==
                  FileSystemEntityType.file);
      if (!isFile) continue;
      try {
        final file = File(entity.path);
        found.add(
          ModuleArchiveFile(
            name: name,
            location: entity.path,
            relativePath: relative,
            size: file.lengthSync(),
            modified: file.lastModifiedSync(),
          ),
        );
      } catch (_) {
        // 扫描途中被删/不可读的包跳过，不拖垮整个列表。
      }
      if (found.length >= _moduleArchiveMaxFiles) break;
    }
  }
  return found;
}

/// path：可按文件路径读写；media：只能读到本应用写入的条目；
/// unsupported：系统版本不支持开启全部文件访问。
Future<String> moduleArchiveAccess() async {
  if (!Platform.isAndroid) return 'path';
  try {
    return await _channel.invokeMethod<String>('moduleArchiveAccess') ??
        'media';
  } catch (_) {
    return 'media';
  }
}

Future<void> openModuleArchiveAccess() async {
  if (!Platform.isAndroid) return;
  await _channel.invokeMethod<String>('openModuleArchiveAccess');
}

Future<List<ModuleArchiveFile>> listModuleArchives() async {
  if (Platform.isAndroid) {
    // 只扫 /storage/emulated/0/Download/Candy/modules（原生通道口径）。
    final rows = await _channel.invokeListMethod<dynamic>('listModuleArchives');
    return mergeModuleArchives([
      for (final row in rows ?? const <dynamic>[])
        if (row is Map)
          ModuleArchiveFile(
            name: row['name'] as String? ?? '',
            location: row['location'] as String? ?? '',
            relativePath: row['relative'] as String? ?? '',
            size: (row['size'] as num?)?.toInt() ?? 0,
            modified: switch ((row['modified'] as num?)?.toInt()) {
              final value? when value > 0 =>
                DateTime.fromMillisecondsSinceEpoch(value),
              _ => null,
            },
          ),
    ]);
  }
  return mergeModuleArchives(
    scanModuleArchiveDirectory(await moduleArchiveDirectory()),
  );
}

/// 读取模块包内容：安卓的 MediaStore 条目走通道，其余直接读文件。
Future<Uint8List> readModuleArchiveBytes(ModuleArchiveFile file) async {
  if (Platform.isAndroid && file.location.startsWith('content://')) {
    final data = await _channel.invokeMethod<String>('readModuleArchive', {
      'location': file.location,
    });
    if (data == null || data.isEmpty) {
      throw const FormatException('模块包读取失败');
    }
    return Uint8List.fromList(base64Decode(data));
  }
  return File(file.location).readAsBytes();
}

/// 删除一个模块包文件（扫描目录里的 zip 本身，
/// 不影响已安装的模块）。MediaStore 条目走原生通道删除。
Future<void> deleteModuleArchive(ModuleArchiveFile file) async {
  if (Platform.isAndroid) {
    final done = await _channel.invokeMethod<bool>('deleteModuleArchive', {
      'location': file.location,
    });
    if (done == true) return;
    throw const FormatException('模块包删除失败');
  }
  await File(file.location).delete();
}
