import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'module_export.dart';

/// 模块闭环的整包格式：一个 zip 里装多个模块 zip + bundle.json 清单。
/// 在线仓库一键打包、已安装一键导出都生成这种包，落热加载目录；
/// 热加载/恢复/本地文件导入识别后逐个拆包安装，换机拷一个文件即可。
const moduleBundleManifest = 'bundle.json';

class ModuleBundleItem {
  const ModuleBundleItem({required this.name, required this.bytes});
  final String name;
  final Uint8List bytes;
}

/// 把多个模块 zip 打成一个整包 zip（store 模式，内层 zip 本身已压缩）。
Uint8List buildModuleBundle(
  Map<String, Uint8List> packages, {
  required String source,
}) {
  final manifest = jsonEncode({
    'format': 'candy-module-bundle',
    'version': 1,
    'source': source,
    'createdAt': DateTime.now().toIso8601String(),
    'modules': packages.keys.toList(),
  });
  return buildStoreZip({
    moduleBundleManifest: Uint8List.fromList(utf8.encode(manifest)),
    for (final entry in packages.entries) 'modules/${entry.key}': entry.value,
  });
}

/// 若 bytes 是整包，返回内层模块 zip 列表；普通模块包返回 null。
/// 支持 store 与 deflate 两种压缩（外部工具打的包也能拆）。
List<ModuleBundleItem>? parseModuleBundle(Uint8List bytes) {
  final files = readZipFiles(bytes);
  if (files == null || !files.containsKey(moduleBundleManifest)) return null;
  try {
    final manifest = jsonDecode(utf8.decode(files[moduleBundleManifest]!));
    if (manifest is! Map || manifest['format'] != 'candy-module-bundle') {
      return null;
    }
  } catch (_) {
    return null;
  }
  final items = [
    for (final entry in files.entries)
      if (entry.key.startsWith('modules/') &&
          entry.key.toLowerCase().endsWith('.zip'))
        ModuleBundleItem(name: entry.key.split('/').last, bytes: entry.value),
  ]..sort((a, b) => a.name.compareTo(b.name));
  return items.isEmpty ? null : items;
}

/// 读 zip 全部文件（store/deflate），失败返回 null。防 zip 炸弹：
/// 单文件与总量都设上限，路径穿越条目直接丢弃。
/// 智能加载本地包 zip 共用同一读取口径。
Map<String, Uint8List>? readZipFiles(Uint8List bytes) {
  if (bytes.length < 22) return null;
  final data = bytes.buffer.asByteData(bytes.offsetInBytes, bytes.length);
  // 从尾部找 End of Central Directory。
  var eocd = -1;
  for (
    var i = bytes.length - 22;
    i >= 0 && i >= bytes.length - 22 - 65536;
    i--
  ) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return null;
  final count = data.getUint16(eocd + 10, Endian.little);
  var offset = data.getUint32(eocd + 16, Endian.little);
  final files = <String, Uint8List>{};
  var total = 0;
  for (var n = 0; n < count; n++) {
    if (offset + 46 > bytes.length ||
        data.getUint32(offset, Endian.little) != 0x02014b50) {
      return null;
    }
    final method = data.getUint16(offset + 10, Endian.little);
    final compressedSize = data.getUint32(offset + 20, Endian.little);
    final size = data.getUint32(offset + 24, Endian.little);
    final nameLength = data.getUint16(offset + 28, Endian.little);
    final extraLength = data.getUint16(offset + 30, Endian.little);
    final commentLength = data.getUint16(offset + 32, Endian.little);
    final localOffset = data.getUint32(offset + 42, Endian.little);
    final nameStart = offset + 46;
    if (nameStart + nameLength > bytes.length) return null;
    final name = utf8
        .decode(
          bytes.sublist(nameStart, nameStart + nameLength),
          allowMalformed: true,
        )
        .replaceAll('\\', '/');
    offset = nameStart + nameLength + extraLength + commentLength;
    if (name.contains('..') || name.startsWith('/')) continue;
    if (size > 16 * 1024 * 1024 || (total += size) > 128 * 1024 * 1024) {
      return null;
    }
    // 本地头定位数据区。
    if (localOffset + 30 > bytes.length ||
        data.getUint32(localOffset, Endian.little) != 0x04034b50) {
      return null;
    }
    final localNameLength = data.getUint16(localOffset + 26, Endian.little);
    final localExtraLength = data.getUint16(localOffset + 28, Endian.little);
    final start = localOffset + 30 + localNameLength + localExtraLength;
    if (start + compressedSize > bytes.length) return null;
    final compressed = bytes.sublist(start, start + compressedSize);
    final Uint8List content;
    try {
      content = switch (method) {
        0 => Uint8List.fromList(compressed),
        8 => Uint8List.fromList(
          ZLibDecoder(windowBits: -15).convert(compressed),
        ),
        _ => Uint8List(0),
      };
    } catch (_) {
      return null;
    }
    if (method != 0 && method != 8) continue;
    if (content.length != size) return null;
    files[name] = content;
  }
  return files;
}
