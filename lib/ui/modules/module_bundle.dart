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

/// 限量收集 sink：累计超限只记标记不再存，调用方随即 abort，
/// 不让伪造小 size 的条目 inflate 出任意大内存（zip 炸弹）。
class _LimitedBytesSink implements Sink<List<int>> {
  _LimitedBytesSink(this.limit);
  final int limit;
  final chunks = <List<int>>[];
  var total = 0;
  var exceeded = false;

  @override
  void add(List<int> data) {
    total += data.length;
    if (total > limit) {
      exceeded = true;
      chunks.clear();
      return;
    }
    if (!exceeded) chunks.add(data);
  }

  @override
  void close() {}
}

/// 流式 inflate 并限量：输入分片喂、输出累计一超 [limit]
/// 立即 abort 返回 null。旧实现 ZLibDecoder.convert 一次性
/// 解压，中央目录 size 写小、实际膨胀巨大的包能撑爆内存，
/// 事后 length 校验根本来不及。
Uint8List? _inflateLimited(Uint8List compressed, int limit) {
  final sink = _LimitedBytesSink(limit);
  final conversion = ZLibDecoder(windowBits: -15).startChunkedConversion(sink);
  try {
    // 8KB 分片：单片膨胀上限约千倍，超限前最多多解几 MB。
    for (var start = 0; start < compressed.length; start += 8192) {
      final end = start + 8192 > compressed.length
          ? compressed.length
          : start + 8192;
      conversion.add(compressed.sublist(start, end));
      if (sink.exceeded) return null;
    }
    conversion.close();
  } catch (_) {
    return null;
  }
  if (sink.exceeded) return null;
  final out = Uint8List(sink.total);
  var offset = 0;
  for (final chunk in sink.chunks) {
    out.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  return out;
}

/// 读 zip 全部文件（store/deflate），失败返回 null。防 zip 炸弹：
/// 单文件与总量都设上限，inflate 流式限量、累计超限 abort，
/// 路径穿越条目直接丢弃。智能加载本地包 zip 共用同一读取口径。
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
    if (method != 0 && method != 8) continue;
    final compressed = bytes.sublist(start, start + compressedSize);
    // 实际输出以中央目录声明 size 为限（事后本就要求等长）：
    // store 压缩长超声明直接拒不拷贝；deflate 流式限量解压。
    final Uint8List? content = switch (method) {
      0 => compressedSize == size ? Uint8List.fromList(compressed) : null,
      _ => _inflateLimited(compressed, size),
    };
    if (content == null || content.length != size) return null;
    files[name] = content;
  }
  return files;
}
