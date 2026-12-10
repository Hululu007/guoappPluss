import 'dart:io';

import 'package:duanju_app/ui/modules/module_hotload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ModuleArchiveFile file(String name, int size, [int modified = 0]) =>
      ModuleArchiveFile(
        name: name,
        location: '/tmp/$name-$size',
        size: size,
        modified: modified == 0
            ? null
            : DateTime.fromMillisecondsSinceEpoch(modified),
      );

  test('merge dedups same name and size, keeps same name different size', () {
    final merged = mergeModuleArchives([
      file('a-1.0.0.zip', 100, 3000),
      // 同一文件被公共目录与 MediaStore 各看到一次。
      file('a-1.0.0.zip', 100, 3000),
      // 同名但大小不同是另一个包（例如重复导出改名前的旧包）。
      file('a-1.0.0.zip', 120, 2000),
      file('b-1.0.0.zip', 50, 4000),
      file('', 10),
    ]);
    expect(merged.map((e) => '${e.name}:${e.size}'), [
      'b-1.0.0.zip:50',
      'a-1.0.0.zip:100',
      'a-1.0.0.zip:120',
    ]);
  });

  test('scan finds zips in subdirectories', () async {
    final root = await Directory.systemTemp.createTemp('hotload-test');
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/top.zip').writeAsBytes([1, 2, 3]);
    final nested = Directory('${root.path}/nested')..createSync();
    await File('${nested.path}/inner.ZIP').writeAsBytes([1, 2]);
    await File('${root.path}/note.txt').writeAsString('x');
    final found = scanModuleArchiveDirectory(root);
    expect(found.map((e) => e.name).toSet(), {'top.zip', 'inner.ZIP'});
  });

  test('display path shows storage root hint with trailing slash', () {
    expect(
      moduleArchiveDisplayPath('/storage/emulated/0/Download/Candy/modules'),
      '根目录/Download/Candy/modules/',
    );
    expect(
      moduleArchiveDisplayPath('/storage/emulated/0/Download/模块/'),
      '根目录/Download/模块/',
    );
    expect(
      moduleArchiveDisplayPath('/home/user/modules'),
      '/home/user/modules/',
    );
  });
}
