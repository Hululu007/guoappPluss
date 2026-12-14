import 'dart:io';

import 'package:duanju_app/ui/modules/module_hotload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ModuleArchiveFile file(
    String name,
    int size, {
    String relativePath = '',
    String location = '',
    int modified = 0,
  }) => ModuleArchiveFile(
    name: name,
    location: location.isEmpty ? '/tmp/$relativePath$name-$size' : location,
    relativePath: relativePath,
    size: size,
    modified: modified == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(modified),
  );

  test('merge dedups same relative path seen via path and MediaStore', () {
    final merged = mergeModuleArchives([
      file(
        'a-1.0.0.zip',
        100,
        relativePath: 'sub/a-1.0.0.zip',
        location: '/storage/emulated/0/Download/Candy/modules/sub/a-1.0.0.zip',
        modified: 3000,
      ),
      // 同一文件被 MediaStore 再看到一次：location 是 content://，
      // 相对路径相同，只留一份。
      file(
        'a-1.0.0.zip',
        100,
        relativePath: 'sub/a-1.0.0.zip',
        location: 'content://media/external/downloads/42',
        modified: 3000,
      ),
      file('b-1.0.0.zip', 50, relativePath: 'b-1.0.0.zip', modified: 4000),
    ]);
    expect(merged.map((e) => e.relativePath), [
      'b-1.0.0.zip',
      'sub/a-1.0.0.zip',
    ]);
  });

  test('merge keeps same name and size at different directory levels', () {
    final merged = mergeModuleArchives([
      file('a.zip', 100, relativePath: 'a.zip', modified: 3000),
      // 同名同大小但在子目录，是另一个包，不能误杀。
      file('a.zip', 100, relativePath: '旧版/a.zip', modified: 2000),
      file('a.zip', 120, relativePath: '新版/a.zip', modified: 4000),
      file('', 10),
    ]);
    expect(merged.map((e) => e.relativePath), [
      '新版/a.zip',
      'a.zip',
      '旧版/a.zip',
    ]);
  });

  test('scan finds zips in nested subdirectories up to depth limit', () async {
    final root = await Directory.systemTemp.createTemp('hotload-test');
    addTearDown(() => root.delete(recursive: true));
    Future<void> put(String relative) async {
      final target = File('${root.path}/$relative');
      await target.parent.create(recursive: true);
      await target.writeAsBytes([1, 2, 3]);
    }

    await put('top.zip');
    await put('nested/inner.ZIP');
    // 连文件夹拷入：整包目录里还有 modules 子目录。
    await put('整包/modules/packed.zip');
    await put('a/b/c/d/deep.zip');
    // 超过层级上限的不扫（防符号链接环与误扫深层目录）。
    await put('a/b/c/d/e/too-deep.zip');
    await put('.hidden/secret.zip');
    await File('${root.path}/note.txt').writeAsString('x');
    final found = scanModuleArchiveDirectory(root);
    expect(found.map((e) => e.relativePath).toSet(), {
      'top.zip',
      'nested/inner.ZIP',
      '整包/modules/packed.zip',
      'a/b/c/d/deep.zip',
    });
  });

  test('scan survives symlink cycle and lists linked zip file', () async {
    final root = await Directory.systemTemp.createTemp('hotload-link');
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/real.zip').writeAsBytes([1, 2, 3]);
    // 目录符号链接指回根目录：不能无限递归。
    await Link('${root.path}/loop').create(root.path);
    await Link('${root.path}/alias.zip').create('${root.path}/real.zip');
    final found = scanModuleArchiveDirectory(root);
    expect(found.map((e) => e.relativePath).toSet(), {'real.zip', 'alias.zip'});
  });
}
