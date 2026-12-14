import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../app_language.dart';
import 'module_export.dart';

/// 模块闭环的整包格式：一个 zip 里装多个模块 zip + bundle.json 清单。
/// 在线仓库一键打包、已安装一键导出都生成这种包，落热加载目录
/// （安卓 `Download/Candy/modules`）；热加载/恢复/本地文件导入
/// 识别后逐个拆包安装，换机拷一个文件即可。
const moduleBundleManifest = 'bundle.json';

/// 普通 zip 读取上限（智能加载本地包共用）：单文件 / 总量。
const _zipMaxFileBytes = 16 * 1024 * 1024;
const _zipMaxTotalBytes = 128 * 1024 * 1024;

/// 整包上限比普通 zip 放宽：内层模块包本身可达数 MB，一键打包
/// 几十个模块总量容易过百 MB。单包仍设限防 zip 炸弹；超过
/// 安装上限（8MB）的内层包由安装层逐个提示跳过，不拖垮整包。
const _bundleMaxItemBytes = 32 * 1024 * 1024;
const _bundleMaxTotalBytes = 256 * 1024 * 1024;
const _bundleManifestMaxBytes = 1024 * 1024;

/// 导入时整包文件本身的大小护栏：读入内存前先查，超过直接
/// 中文提示，不把几百 MB 文件整包读进来再判。留了压缩与
/// 包头余量，高于内层总上限。
const moduleArchiveMaxBytes = 288 * 1024 * 1024;

/// 整包套整包的最大展开层级，防嵌套膨胀包无限递归。
const _bundleMaxDepth = 4;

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
///
/// 外部工具多套一层文件夹（`xxx/bundle.json` + `xxx/modules/*.zip`）、
/// 内层 zip 放在整包根目录或更深子目录都能拆：以清单所在目录为
/// 整包根，根下任意层级的 .zip 都算内层模块。
///
/// 已确认是整包但损坏/过大时抛 [FormatException]（中文提示），
/// 不再装作普通模块包去走 prepare 报看不懂的错；任何畸形输入
/// 都不抛 RangeError。
List<ModuleBundleItem>? parseModuleBundle(Uint8List bytes) {
  try {
    return _parseModuleBundle(bytes);
  } on FormatException {
    rethrow;
  } catch (_) {
    // 畸形输入的兜底：宁可当普通包走 prepare，也不把
    // RangeError 之类内部错误抛到界面上。
    return null;
  }
}

List<ModuleBundleItem>? _parseModuleBundle(Uint8List bytes) {
  final entries = _readCentralDirectory(bytes);
  if (entries == null) return null;
  // 清单候选按层级浅到深试：最外层 bundle.json 优先。
  final manifests =
      [
        for (final entry in entries)
          if (entry.name.split('/').last.toLowerCase() == moduleBundleManifest)
            entry,
      ]..sort((a, b) {
        final depth = a.name
            .split('/')
            .length
            .compareTo(b.name.split('/').length);
        return depth != 0 ? depth : a.name.compareTo(b.name);
      });
  for (final manifest in manifests) {
    final extracted = _extractEntry(bytes, manifest, _bundleManifestMaxBytes);
    if (extracted.bytes == null) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(extracted.bytes!));
    } catch (_) {
      continue;
    }
    // format 认齐大小写；旧导出缺 format 但带 modules 清单
    // 也认。异格式（format 写了别的值）仍不误判为整包。
    final format = decoded is Map ? decoded['format'] : null;
    final isBundleFormat =
        format is String &&
        format.trim().toLowerCase() == 'candy-module-bundle';
    final legacyBundle =
        decoded is Map && format == null && decoded['modules'] is List;
    if (!isBundleFormat && !legacyBundle) {
      continue;
    }
    // 已确认整包：清单所在目录即整包根，只收根下的内层 zip，
    // 整包外同包里的无关 zip 不误装。
    final slash = manifest.name.lastIndexOf('/');
    final prefix = slash < 0 ? '' : manifest.name.substring(0, slash + 1);
    final byPath = <String, _ZipEntry>{};
    for (final entry in entries) {
      final lowerEntry = entry.name.toLowerCase();
      if (entry.name.startsWith(prefix) &&
          (lowerEntry.endsWith('.zip') || lowerEntry.endsWith('.idjplugin'))) {
        byPath[entry.name] = entry; // 同路径重复条目以最后一个为准。
      }
    }
    final inner = byPath.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    if (inner.isEmpty) {
      throw FormatException(tr('整包里没有找到模块包（.zip），请检查打包内容'));
    }
    final items = <ModuleBundleItem>[];
    var total = 0;
    for (final entry in inner) {
      final name = entry.name.split('/').last;
      if (entry.size > _bundleMaxItemBytes) {
        throw FormatException(
          tr('整包过大：模块 {0} 超过 {1}MB，请拆分后逐个导入', [
            name,
            _bundleMaxItemBytes ~/ 1024 ~/ 1024,
          ]),
        );
      }
      total += entry.size;
      if (total > _bundleMaxTotalBytes) {
        throw FormatException(
          tr('整包过大：内层模块总大小超过 {0}MB，请拆成多个整包导入', [
            _bundleMaxTotalBytes ~/ 1024 ~/ 1024,
          ]),
        );
      }
      final content = _extractEntry(bytes, entry, _bundleMaxItemBytes);
      // 单个内层包损坏/压缩方式不支持时跳过它，其余照常装；
      // 全部都读不出来才整体报错（见下）。
      if (content.bytes == null) continue;
      items.add(ModuleBundleItem(name: name, bytes: content.bytes!));
    }
    if (items.isEmpty) {
      throw FormatException(tr('整包已损坏：内层模块包都无法解压，请重新打包'));
    }
    return items;
  }
  return null;
}

/// 把一个包展开成叶子模块包：普通包原样返回，整包逐层拆开
/// （整包套整包也展开）。安装与启动恢复共用，层级口径一致。
List<ModuleBundleItem> expandModulePackages(
  Uint8List bytes,
  String name, {
  int depth = 0,
}) {
  final bundle = parseModuleBundle(bytes);
  if (bundle == null) return [ModuleBundleItem(name: name, bytes: bytes)];
  if (depth >= _bundleMaxDepth) {
    throw FormatException(tr('整包嵌套层级过深，已停止拆包'));
  }
  return [
    for (final item in bundle)
      ...expandModulePackages(item.bytes, item.name, depth: depth + 1),
  ];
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
  try {
    // raw: true 才是裸 deflate 流；windowBits: -15 在 dart:io
    // 里直接抛 RangeError（合法范围 8..15），外部工具 deflate
    // 打的整包曾因此整包导入报 RangeError。构造也放进 try。
    final conversion = ZLibDecoder(raw: true).startChunkedConversion(sink);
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

class _ZipEntry {
  const _ZipEntry({
    required this.name,
    required this.flags,
    required this.method,
    required this.compressedSize,
    required this.size,
    required this.localOffset,
  });
  final String name;
  final int flags;
  final int method;
  final int compressedSize;
  final int size;
  final int localOffset;
}

/// 条目名规范化：反斜杠转正斜杠、去掉 `.` 与空段；路径穿越
/// （`..` 段）、绝对路径、盘符路径返回 null（丢弃该条目）。
/// 名字里带 `..` 子串（如 `a..b.zip`）是合法文件名，不误杀。
String? _normalizeEntryName(String raw) {
  final replaced = raw.replaceAll('\\', '/');
  if (replaced.startsWith('/')) return null;
  final parts = <String>[];
  for (final part in replaced.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') return null;
    parts.add(part);
  }
  if (parts.isEmpty) return null;
  if (parts.first.length == 2 && parts.first.endsWith(':')) return null;
  return parts.join('/');
}

/// 解析中央目录（含 zip64 EOCD / zip64 extra），失败返回 null。
/// 只读目录不解压：判整包时先看清单，不必把普通模块包整包
/// inflate 一遍。目录条目、穿越条目不进结果。
List<_ZipEntry>? _readCentralDirectory(Uint8List bytes) {
  try {
    return _readCentralDirectoryChecked(bytes);
  } catch (_) {
    return null;
  }
}

List<_ZipEntry>? _readCentralDirectoryChecked(Uint8List bytes) {
  if (bytes.length < 22) return null;
  // bytes 可能是带偏移的视图：ByteData 与 sublist 都按视图口径。
  final data = bytes.buffer.asByteData(bytes.offsetInBytes, bytes.length);
  // 从尾部收集 End of Central Directory 候选：注释里可能混有
  // 同样的签名字节，个别工具还会在包尾追加垃圾字节。注释长度
  // 与尾部严格吻合的优先，其余候选逐个试解析中央目录，
  // 第一个能完整解析的才算数，不被假签名带偏。
  final exact = <int>[];
  final loose = <int>[];
  final earliest = bytes.length - 22 - 65535;
  for (var i = bytes.length - 22; i >= 0 && i >= earliest; i--) {
    if (data.getUint32(i, Endian.little) != 0x06054b50) continue;
    final commentEnd = i + 22 + data.getUint16(i + 20, Endian.little);
    if (commentEnd == bytes.length) {
      exact.add(i);
    } else if (commentEnd < bytes.length) {
      loose.add(i);
    }
  }
  for (final eocd in [...exact, ...loose]) {
    final entries = _readEntriesAt(bytes, data, eocd);
    if (entries != null) return entries;
  }
  return null;
}

List<_ZipEntry>? _readEntriesAt(Uint8List bytes, ByteData data, int eocd) {
  var count = data.getUint16(eocd + 10, Endian.little);
  var directorySize = data.getUint32(eocd + 12, Endian.little);
  var offset = data.getUint32(eocd + 16, Endian.little);
  if (count == 0xFFFF || directorySize == 0xFFFFFFFF || offset == 0xFFFFFFFF) {
    // zip64：EOCD 前 20 字节是 locator，指向 zip64 EOCD 记录。
    final locator = eocd - 20;
    if (locator < 0 || data.getUint32(locator, Endian.little) != 0x07064b50) {
      return null;
    }
    final record = data.getUint64(locator + 8, Endian.little);
    if (record < 0 || record + 56 > bytes.length) return null;
    if (data.getUint32(record, Endian.little) != 0x06064b50) return null;
    count = data.getUint64(record + 32, Endian.little);
    directorySize = data.getUint64(record + 40, Endian.little);
    offset = data.getUint64(record + 48, Endian.little);
  }
  // 每条中央目录至少 46 字节：条目数与目录范围先做合理性校验，
  // 伪造的大 count 不能让循环空转或越界读。
  if (count < 0 || offset < 0 || directorySize < 0) return null;
  if (count > bytes.length ~/ 46 + 1) return null;
  if (offset > bytes.length || directorySize > bytes.length - offset) {
    return null;
  }
  final directoryEnd = offset + directorySize;
  final entries = <_ZipEntry>[];
  for (var n = 0; n < count; n++) {
    if (offset + 46 > directoryEnd ||
        data.getUint32(offset, Endian.little) != 0x02014b50) {
      return null;
    }
    final flags = data.getUint16(offset + 8, Endian.little);
    final method = data.getUint16(offset + 10, Endian.little);
    var compressedSize = data.getUint32(offset + 20, Endian.little);
    var size = data.getUint32(offset + 24, Endian.little);
    final nameLength = data.getUint16(offset + 28, Endian.little);
    final extraLength = data.getUint16(offset + 30, Endian.little);
    final commentLength = data.getUint16(offset + 32, Endian.little);
    var localOffset = data.getUint32(offset + 42, Endian.little);
    final nameStart = offset + 46;
    final extraStart = nameStart + nameLength;
    final next = extraStart + extraLength + commentLength;
    if (next > directoryEnd) return null;
    if (size == 0xFFFFFFFF ||
        compressedSize == 0xFFFFFFFF ||
        localOffset == 0xFFFFFFFF) {
      // zip64 extra（0x0001）：按 size、compressedSize、
      // localOffset 顺序，只为被标记为 0xFFFFFFFF 的字段出现。
      var cursor = extraStart;
      final extraEnd = extraStart + extraLength;
      var resolved = false;
      while (cursor + 4 <= extraEnd) {
        final id = data.getUint16(cursor, Endian.little);
        final length = data.getUint16(cursor + 2, Endian.little);
        final valueStart = cursor + 4;
        if (valueStart + length > extraEnd) return null;
        if (id == 0x0001) {
          var p = valueStart;
          int? read64() {
            if (p + 8 > valueStart + length) return null;
            final value = data.getUint64(p, Endian.little);
            p += 8;
            return value;
          }

          if (size == 0xFFFFFFFF) {
            final value = read64();
            if (value == null) return null;
            size = value;
          }
          if (compressedSize == 0xFFFFFFFF) {
            final value = read64();
            if (value == null) return null;
            compressedSize = value;
          }
          if (localOffset == 0xFFFFFFFF) {
            final value = read64();
            if (value == null) return null;
            localOffset = value;
          }
          resolved = true;
        }
        cursor = valueStart + length;
      }
      if (!resolved) return null;
    }
    final rawName = utf8.decode(
      bytes.sublist(nameStart, extraStart),
      allowMalformed: true,
    );
    offset = next;
    // 目录条目没有内容，智能加载解包时还会把目录当文件写出错。
    if (rawName.endsWith('/') || rawName.endsWith('\\')) continue;
    final name = _normalizeEntryName(rawName);
    if (name == null) continue;
    if (size < 0 || compressedSize < 0 || localOffset < 0) return null;
    entries.add(
      _ZipEntry(
        name: name,
        flags: flags,
        method: method,
        compressedSize: compressedSize,
        size: size,
        localOffset: localOffset,
      ),
    );
  }
  return entries;
}

enum _ExtractFailure { tooLarge, corrupt, unsupported }

/// 解出单个条目。本地头只用来定位数据区，大小以中央目录为准
/// （data descriptor 形态本地头大小为 0，靠中央目录才读得对）。
({Uint8List? bytes, _ExtractFailure? failure}) _extractEntry(
  Uint8List bytes,
  _ZipEntry entry,
  int limit,
) {
  if (entry.size > limit) {
    return (bytes: null, failure: _ExtractFailure.tooLarge);
  }
  if (entry.flags & 0x1 != 0 || (entry.method != 0 && entry.method != 8)) {
    return (bytes: null, failure: _ExtractFailure.unsupported);
  }
  final data = bytes.buffer.asByteData(bytes.offsetInBytes, bytes.length);
  final localOffset = entry.localOffset;
  if (localOffset + 30 > bytes.length ||
      data.getUint32(localOffset, Endian.little) != 0x04034b50) {
    return (bytes: null, failure: _ExtractFailure.corrupt);
  }
  final localNameLength = data.getUint16(localOffset + 26, Endian.little);
  final localExtraLength = data.getUint16(localOffset + 28, Endian.little);
  final start = localOffset + 30 + localNameLength + localExtraLength;
  if (start > bytes.length || entry.compressedSize > bytes.length - start) {
    return (bytes: null, failure: _ExtractFailure.corrupt);
  }
  final compressed = bytes.sublist(start, start + entry.compressedSize);
  // 实际输出以中央目录声明 size 为限（事后本就要求等长）：
  // store 压缩长超声明直接拒不拷贝；deflate 流式限量解压。
  final Uint8List? content = switch (entry.method) {
    0 =>
      entry.compressedSize == entry.size
          ? Uint8List.fromList(compressed)
          : null,
    _ => _inflateLimited(compressed, entry.size),
  };
  if (content == null || content.length != entry.size) {
    return (bytes: null, failure: _ExtractFailure.corrupt);
  }
  return (bytes: content, failure: null);
}

/// 读 zip 全部文件（store/deflate），失败返回 null。防 zip 炸弹：
/// 单文件与总量都设上限，inflate 流式限量、累计超限 abort，
/// 路径穿越条目直接丢弃。智能加载本地包 zip 共用同一读取口径。
/// 任何畸形输入都返回 null，不抛 RangeError。
Map<String, Uint8List>? readZipFiles(
  Uint8List bytes, {
  int maxFileBytes = _zipMaxFileBytes,
  int maxTotalBytes = _zipMaxTotalBytes,
}) {
  try {
    final entries = _readCentralDirectory(bytes);
    if (entries == null) return null;
    final files = <String, Uint8List>{};
    var total = 0;
    for (final entry in entries) {
      if (entry.method != 0 && entry.method != 8) continue;
      if (entry.size > maxFileBytes) return null;
      total += entry.size;
      if (total > maxTotalBytes) return null;
      final content = _extractEntry(bytes, entry, maxFileBytes);
      if (content.bytes == null) {
        // 压缩方式不支持/加密的条目跳过，其余损坏整体判失败，
        // 与旧口径一致：半包不能当好包解。
        if (content.failure == _ExtractFailure.unsupported) continue;
        return null;
      }
      files[entry.name] = content.bytes!;
    }
    return files;
  } catch (_) {
    return null;
  }
}
