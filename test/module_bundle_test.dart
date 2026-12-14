import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:duanju_app/ui/modules/module_bundle.dart';
import 'package:duanju_app/ui/modules/module_export.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List pkg(String id) => buildStoreZip({
  'manifest.json': Uint8List.fromList(
    utf8.encode('{"id":"$id","name":"$id","version":"1.0.0"}'),
  ),
  'main.js': Uint8List.fromList(utf8.encode('// $id')),
});

Uint8List manifestBytes([List<String> modules = const []]) =>
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'candy-module-bundle',
          'version': 1,
          'source': 'test',
          'modules': modules,
        }),
      ),
    );

class _Entry {
  const _Entry(
    this.name,
    this.data, {
    this.method = 0,
    this.descriptor = false,
    this.zip64 = false,
  });
  final String name;
  final List<int> data;
  final int method;
  final bool descriptor;
  final bool zip64;
}

/// 手工拼 zip（crc 写 0，读取层不校验），模拟外部工具的各种形态：
/// deflate、data descriptor、zip64 extra / zip64 EOCD、尾部注释。
Uint8List _craftZip(
  List<_Entry> entries, {
  bool zip64Eocd = false,
  String comment = '',
}) {
  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  void u16(BytesBuilder b, int v) =>
      b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  void u32(BytesBuilder b, int v) =>
      b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void u64(BytesBuilder b, int v) =>
      b.add((ByteData(8)..setUint64(0, v, Endian.little)).buffer.asUint8List());
  for (final entry in entries) {
    final name = utf8.encode(entry.name);
    final compressed = entry.method == 8
        ? ZLibEncoder(raw: true).convert(entry.data)
        : entry.data;
    final offset = out.length;
    final flags = entry.descriptor ? 0x08 : 0;
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, flags);
    u16(out, entry.method);
    u16(out, 0);
    u16(out, 0x21);
    u32(out, 0); // crc
    u32(out, entry.descriptor ? 0 : compressed.length);
    u32(out, entry.descriptor ? 0 : entry.data.length);
    u16(out, name.length);
    u16(out, 0);
    out.add(name);
    out.add(compressed);
    if (entry.descriptor) {
      u32(out, 0x08074b50);
      u32(out, 0);
      u32(out, compressed.length);
      u32(out, entry.data.length);
    }
    final extra = BytesBuilder(copy: false);
    if (entry.zip64) {
      u16(extra, 0x0001);
      u16(extra, 24);
      u64(extra, entry.data.length);
      u64(extra, compressed.length);
      u64(extra, offset);
    }
    final extraBytes = extra.toBytes();
    u32(central, 0x02014b50);
    u16(central, 45);
    u16(central, 20);
    u16(central, flags);
    u16(central, entry.method);
    u16(central, 0);
    u16(central, 0x21);
    u32(central, 0);
    u32(central, entry.zip64 ? 0xFFFFFFFF : compressed.length);
    u32(central, entry.zip64 ? 0xFFFFFFFF : entry.data.length);
    u16(central, name.length);
    u16(central, extraBytes.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, entry.zip64 ? 0xFFFFFFFF : offset);
    central.add(name);
    central.add(extraBytes);
  }
  final cdOffset = out.length;
  final cd = central.toBytes();
  out.add(cd);
  if (zip64Eocd) {
    final eocd64Offset = out.length;
    u32(out, 0x06064b50);
    u64(out, 44);
    u16(out, 45);
    u16(out, 45);
    u32(out, 0);
    u32(out, 0);
    u64(out, entries.length);
    u64(out, entries.length);
    u64(out, cd.length);
    u64(out, cdOffset);
    u32(out, 0x07064b50);
    u32(out, 0);
    u64(out, eocd64Offset);
    u32(out, 1);
  }
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, zip64Eocd ? 0xFFFF : entries.length);
  u16(out, zip64Eocd ? 0xFFFF : entries.length);
  u32(out, zip64Eocd ? 0xFFFFFFFF : cd.length);
  u32(out, zip64Eocd ? 0xFFFFFFFF : cdOffset);
  final commentBytes = utf8.encode(comment);
  u16(out, commentBytes.length);
  out.add(commentBytes);
  return out.toBytes();
}

void main() {
  test('整包打包后可拆回内层模块，普通模块包不误判', () {
    final bundle = buildModuleBundle({
      'a-1.0.0.zip': pkg('a'),
      'b-1.0.0.zip': pkg('b'),
    }, source: 'test');
    final items = parseModuleBundle(bundle);
    expect(items, isNotNull);
    expect(items!.map((e) => e.name), ['a-1.0.0.zip', 'b-1.0.0.zip']);
    expect(parseModuleBundle(items.first.bytes), isNull);
    expect(parseModuleBundle(pkg('a')), isNull);
    expect(parseModuleBundle(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('外部工具 deflate 打的整包可拆（RangeError 回归）', () {
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes(['a.zip']), method: 8),
      _Entry('modules/a.zip', pkg('a'), method: 8),
      _Entry('modules/', const []),
    ], comment: 'packed by external tool');
    final items = parseModuleBundle(bundle);
    expect(items!.map((e) => e.name), ['a.zip']);
    expect(items.single.bytes, pkg('a'));
  });

  test('注释里混假 EOCD 签名、包尾有垃圾字节仍可拆', () {
    final fakeComment = _craftZip([
      _Entry('bundle.json', manifestBytes(), method: 8),
      _Entry('modules/a.zip', pkg('a'), method: 8),
    ], comment: 'PK\u0005\u0006 fake end record inside comment');
    expect(parseModuleBundle(fakeComment)!.single.name, 'a.zip');
    final trailing = Uint8List.fromList([...fakeComment, 0x0A, 0x0A]);
    expect(parseModuleBundle(trailing)!.single.name, 'a.zip');
  });

  test('data descriptor 流式打包的整包可拆', () {
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes(), method: 8, descriptor: true),
      _Entry('modules/a.zip', pkg('a'), method: 8, descriptor: true),
    ]);
    expect(parseModuleBundle(bundle)!.single.name, 'a.zip');
  });

  test('多套一层文件夹、内层 zip 在根目录或更深层都能拆', () {
    final wrapped = _craftZip([
      _Entry('整包/bundle.json', manifestBytes(), method: 8),
      _Entry('整包/modules/a.zip', pkg('a'), method: 8),
      _Entry('整包/b.zip', pkg('b')),
      _Entry('整包/modules/子目录/c.zip', pkg('c')),
      _Entry('无关/d.zip', pkg('d')),
    ]);
    expect(parseModuleBundle(wrapped)!.map((e) => e.name), [
      'b.zip',
      'a.zip',
      'c.zip',
    ]);
    final rootInner = _craftZip([
      _Entry('bundle.json', manifestBytes()),
      _Entry('a.zip', pkg('a')),
      _Entry('deep/nested/b.zip', pkg('b')),
    ]);
    expect(parseModuleBundle(rootInner)!.map((e) => e.name), [
      'a.zip',
      'b.zip',
    ]);
  });

  test('zip64 extra 与 zip64 EOCD 标记可拆、不崩', () {
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes(), method: 8, zip64: true),
      _Entry('modules/a.zip', pkg('a'), zip64: true),
    ], zip64Eocd: true);
    expect(parseModuleBundle(bundle)!.single.bytes, pkg('a'));
  });

  test('bytes 是带偏移的视图时口径一致', () {
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes(), method: 8),
      _Entry('modules/a.zip', pkg('a'), method: 8),
    ]);
    final padded = Uint8List(bundle.length + 13)
      ..setRange(13, 13 + bundle.length, bundle);
    final view = Uint8List.view(padded.buffer, 13, bundle.length);
    expect(parseModuleBundle(view)!.single.name, 'a.zip');
    expect(readZipFiles(view)!.keys, contains('modules/a.zip'));
  });

  test('截断与畸形 zip 不抛 RangeError', () {
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes(), method: 8),
      _Entry('modules/a.zip', pkg('a'), method: 8),
    ]);
    void trial(Uint8List bytes) {
      try {
        parseModuleBundle(bytes);
        readZipFiles(bytes);
      } on FormatException {
        // 已确认整包但损坏时允许中文错误，RangeError 不允许。
      }
    }

    for (var i = 0; i <= bundle.length; i++) {
      trial(Uint8List.sublistView(bundle, 0, i));
    }
    final random = Random(7);
    for (var t = 0; t < 3000; t++) {
      final mutated = Uint8List.fromList(bundle);
      for (var k = 0; k < 10; k++) {
        mutated[random.nextInt(mutated.length)] = random.nextInt(256);
      }
      trial(mutated);
    }
    // 伪造 zip64 标记但 extra 缺失/截断。
    final bogus = _craftZip([
      _Entry('bundle.json', manifestBytes(), zip64: true),
    ]);
    trial(bogus);
  });

  test('内层单包超过 16MB 仍可拆，超过上限给中文提示', () {
    final big = Uint8List(17 * 1024 * 1024);
    final bundle = _craftZip([
      _Entry('bundle.json', manifestBytes()),
      _Entry('modules/big.zip', big),
      _Entry('modules/a.zip', pkg('a')),
    ]);
    expect(parseModuleBundle(bundle)!.map((e) => e.name), ['a.zip', 'big.zip']);
    final huge = _craftZip([
      _Entry('bundle.json', manifestBytes()),
      _Entry('modules/huge.zip', Uint8List(33 * 1024 * 1024)),
    ]);
    expect(
      () => parseModuleBundle(huge),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('过大'),
        ),
      ),
    );
  });

  test('整包无内层 zip 报中文错误，异格式 bundle.json 不误判', () {
    final empty = _craftZip([_Entry('bundle.json', manifestBytes())]);
    expect(() => parseModuleBundle(empty), throwsFormatException);
    final other = _craftZip([
      _Entry('bundle.json', utf8.encode('{"format":"something-else"}')),
      _Entry('modules/a.zip', pkg('a')),
    ]);
    expect(parseModuleBundle(other), isNull);
  });

  test('readZipFiles 跳过目录与穿越条目，保留 a..b 名字', () {
    final zip = _craftZip([
      _Entry('py/', const []),
      _Entry('py/a..b.py', utf8.encode('x')),
      _Entry('../evil.py', utf8.encode('x')),
      _Entry('./py/c.py', utf8.encode('y')),
      _Entry('py/c.py', utf8.encode('z')),
    ]);
    final files = readZipFiles(zip)!;
    expect(files.keys.toSet(), {'py/a..b.py', 'py/c.py'});
    expect(utf8.decode(files['py/c.py']!), 'z');
  });

  test('整包套整包展开到叶子模块包', () {
    final inner = buildModuleBundle({'a.zip': pkg('a')}, source: 'test');
    final outer = buildModuleBundle({'inner.zip': inner}, source: 'test');
    final leaves = expandModulePackages(outer, 'outer.zip');
    expect(leaves.map((e) => e.name), ['a.zip']);
    expect(expandModulePackages(pkg('a'), 'a.zip').single.name, 'a.zip');
  });

  test('旧整包缺 format 带 modules 清单、format 大小写变体可拆', () {
    final legacy = _craftZip([
      _Entry('bundle.json', utf8.encode('{"version":1,"modules":["a.zip"]}')),
      _Entry('modules/a.zip', pkg('a')),
    ]);
    expect(parseModuleBundle(legacy)!.map((e) => e.name), ['a.zip']);
    final upper = _craftZip([
      _Entry(
        'bundle.json',
        utf8.encode('{"format":"Candy-Module-Bundle","modules":["a.zip"]}'),
      ),
      _Entry('modules/a.zip', pkg('a')),
    ]);
    expect(parseModuleBundle(upper)!.map((e) => e.name), ['a.zip']);
  });
}
