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
    this.size = 0,
    this.modified,
  });
  final String name;
  final String location;
  final int size;
  final DateTime? modified;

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

/// 两类目录不是一回事，界面上必须分开说清：
/// - [archivePaths]：热加载扫描的 .zip 模块包目录（导出/下载也落这里，
///   用户自己拷进来的包放这里）；
/// - [installedPath]：已安装模块的应用内部目录（每个模块一个子目录，
///   不是 zip，文件管理器一般看不到，热加载也不会扫描这里）。
/// 对比对话框里的「本地 N 个」数的是已安装模块，所以不会出现在热加载列表里；
/// 想把已安装的拷走，要先在对比里勾选导出成 zip。
class ModuleDirectories {
  const ModuleDirectories({
    required this.archivePaths,
    required this.installedPath,
    this.androidSpidersPath = '',
  });
  final List<String> archivePaths;
  final String installedPath;

  /// 安卓 Java/Python 爬虫的内部目录（jar 与脚本），非安卓为空。
  final String androidSpidersPath;
}

/// 安卓公共下载目录里的模块包目录，与原生 saveArchive/listModuleArchives 一致。
const androidModuleArchivePath = '/storage/emulated/0/Download/Candy/modules';

Future<ModuleDirectories> moduleDirectories() async {
  final support = await getApplicationSupportDirectory();
  final archives = <String>[];
  if (Platform.isAndroid) {
    archives.add(androidModuleArchivePath);
    // 兜底目录：MediaStore 保存失败时 saveModuleArchive 写这里，
    // 热加载也必须扫它，否则写进去的包永远扫不到。
    final fallback = (await moduleArchiveDirectory()).path;
    if (!archives.contains(fallback)) archives.add(fallback);
  } else {
    archives.add((await moduleArchiveDirectory()).path);
  }
  return ModuleDirectories(
    archivePaths: archives,
    installedPath: '${support.path}/modules',
    androidSpidersPath: Platform.isAndroid
        ? '${support.path}/android-spiders'
        : '',
  );
}

/// 合并多个目录扫到的模块包：同一文件被两个入口看到（公共目录路径 +
/// MediaStore、或兜底目录与公共目录同名同大小）只留一份；
/// 同名但大小不同是两个包，都保留。按修改时间倒序。
List<ModuleArchiveFile> mergeModuleArchives(Iterable<ModuleArchiveFile> files) {
  final seen = <String>{};
  final merged = <ModuleArchiveFile>[];
  for (final file in files) {
    if (file.name.isEmpty || file.location.isEmpty) continue;
    if (!seen.add('${file.name}\u0000${file.size}')) continue;
    merged.add(file);
  }
  merged.sort((a, b) {
    final left = a.modified, right = b.modified;
    if (left == null) return 1;
    if (right == null) return -1;
    return right.compareTo(left);
  });
  return merged;
}

/// 递归扫描一个目录（含子目录）里的 .zip 模块包。
List<ModuleArchiveFile> scanModuleArchiveDirectory(Directory directory) {
  if (!directory.existsSync()) return const [];
  return [
    for (final entity in directory.listSync(recursive: true))
      if (entity is File && entity.path.toLowerCase().endsWith('.zip'))
        ModuleArchiveFile(
          name: entity.uri.pathSegments.last,
          location: entity.path,
          size: entity.lengthSync(),
          modified: entity.lastModifiedSync(),
        ),
  ];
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
    final rows = await _channel.invokeListMethod<dynamic>('listModuleArchives');
    final fromChannel = [
      for (final row in rows ?? const <dynamic>[])
        if (row is Map)
          ModuleArchiveFile(
            name: row['name'] as String? ?? '',
            location: row['location'] as String? ?? '',
            size: (row['size'] as num?)?.toInt() ?? 0,
            modified: switch ((row['modified'] as num?)?.toInt()) {
              final value? when value > 0 =>
                DateTime.fromMillisecondsSinceEpoch(value),
              _ => null,
            },
          ),
    ];
    // 兜底目录（应用外部目录 Candy/modules）也要扫：
    // saveModuleArchive 保存失败时写那里，只扫公共下载目录会漏掉。
    List<ModuleArchiveFile> fromFallback = const [];
    try {
      fromFallback = scanModuleArchiveDirectory(await moduleArchiveDirectory());
    } catch (_) {}
    return mergeModuleArchives([...fromChannel, ...fromFallback]);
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
