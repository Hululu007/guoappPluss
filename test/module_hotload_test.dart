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
        relativePath: 'modules/sub/a-1.0.0.zip',
        location: '/storage/emulated/0/Download/Candy/modules/sub/a-1.0.0.zip',
        modified: 3000,
      ),
      // 同一文件被 MediaStore 再看到一次：location 是 content://，
      // 相对路径相同，只留一份。
      file(
        'a-1.0.0.zip',
        100,
        relativePath: 'modules/sub/a-1.0.0.zip',
        location: 'content://media/external/downloads/42',
        modified: 3000,
      ),
      file('b-1.0.0.zip', 50, relativePath: 'b-1.0.0.zip', modified: 4000),
    ]);
    expect(merged.map((e) => e.relativePath), [
      'b-1.0.0.zip',
      'modules/sub/a-1.0.0.zip',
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
    // Candy 下 5 层子目录里的包扫得到（modules/a/b/c/d 等深）。
    await put('a/b/c/d/e/deep.zip');
    // 超过层级上限的不扫（防符号链接环与误扫深层目录）。
    await put('a/b/c/d/e/f/too-deep.zip');
    await put('.hidden/secret.zip');
    await put('modules/.hidden/secret.zip');
    await File('${root.path}/note.txt').writeAsString('x');
    final found = scanCandyArchives(root);
    expect(found.map((e) => e.relativePath).toSet(), {
      'top.zip',
      'nested/inner.ZIP',
      '整包/modules/packed.zip',
      'a/b/c/d/e/deep.zip',
    });
  });

  test('merge dedups by candy-relative path across levels', () {
    final merged = mergeModuleArchives([
      // 老包在 Candy 根目录：路径扫描与 MediaStore 相对 Candy
      // 路径同为 a.zip，只留一份。
      file(
        'a.zip',
        100,
        relativePath: 'a.zip',
        location: '/storage/emulated/0/Download/Candy/a.zip',
        modified: 3000,
      ),
      file(
        'a.zip',
        100,
        relativePath: 'a.zip',
        location: 'content://media/external/downloads/43',
        modified: 3000,
      ),
      // modules/py 里的同名包是不同文件，不能误杀。
      file(
        'a.zip',
        100,
        relativePath: 'modules/a.zip',
        location: '/storage/emulated/0/Download/Candy/modules/a.zip',
        modified: 2000,
      ),
      file('a.zip', 100, relativePath: 'py/a.zip', modified: 1000),
    ]);
    expect(merged.map((e) => e.relativePath), [
      'a.zip',
      'modules/a.zip',
      'py/a.zip',
    ]);
    expect(merged.first.inCandyRoot, isTrue);
    expect(merged.first.directoryLabel, isEmpty);
    expect(merged[1].inCandyRoot, isFalse);
    expect(merged[1].directoryLabel, 'modules');
    expect(merged[2].directoryLabel, 'py');
  });

  test('scan recurses whole candy tree incl root/modules/py/js', () async {
    final candy = await Directory.systemTemp.createTemp('hotload-candy');
    addTearDown(() => candy.delete(recursive: true));
    Future<void> put(String relative) async {
      final target = File('${candy.path}/$relative');
      await target.parent.create(recursive: true);
      await target.writeAsBytes([1, 2, 3]);
    }

    // 老用户放哪层都找到：根层（含与 modules 同名）、modules
    // 子目录、py/js 里的 zip、任意其它子目录。
    await put('old.zip');
    await put('same.zip');
    await put('LEGACY.ZIP');
    await put('modules/same.zip');
    await put('modules/sub/inner.zip');
    await put('py/spider.zip');
    await put('py/nested/deep.zip');
    await put('js/tool.zip');
    await put('other/stray.zip');
    // 无关文件与隐藏目录不扫。
    await put('note.txt');
    await put('py/spider.py');
    await put('config.json');
    await put('.hidden/secret.zip');
    await put('js/.cache/tool.zip');
    final found = scanModuleArchives(Directory('${candy.path}/modules'));
    expect(found.map((e) => e.relativePath).toSet(), {
      'old.zip',
      'same.zip',
      'LEGACY.ZIP',
      'modules/same.zip',
      'modules/sub/inner.zip',
      'py/spider.zip',
      'py/nested/deep.zip',
      'js/tool.zip',
      'other/stray.zip',
    });
    // 每份只出现一次，不因整树扫描双份。
    expect(found.length, 9);
  });

  test('scan survives symlink cycle and lists linked zip file', () async {
    final root = await Directory.systemTemp.createTemp('hotload-link');
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/real.zip').writeAsBytes([1, 2, 3]);
    // 目录符号链接指回根目录：不能无限递归。
    await Link('${root.path}/loop').create(root.path);
    await Link('${root.path}/alias.zip').create('${root.path}/real.zip');
    final found = scanCandyArchives(root);
    expect(found.map((e) => e.relativePath).toSet(), {'real.zip', 'alias.zip'});
  });

  test('macOS AppleDouble 影子包不列入热加载', () async {
    final root = await Directory.systemTemp.createTemp('hotload-macosx');
    addTearDown(() => root.delete(recursive: true));
    Future<void> put(String relative) async {
      final target = File('${root.path}/$relative');
      await target.parent.create(recursive: true);
      await target.writeAsBytes([1, 2, 3]);
    }

    await put('modules/真包.zip');
    await put('modules/._真包.zip');
    await put('__MACOSX/modules/._真包.zip');
    await put('modules/__MACOSX/._真包.zip');
    final found = scanModuleArchives(Directory('${root.path}/modules'));
    expect(found.map((e) => e.relativePath), ['modules/真包.zip']);
    // MediaStore 路径合并同样过滤。
    final merged = mergeModuleArchives([
      file('._真包.zip', 10, relativePath: 'modules/._真包.zip'),
      file('真包.zip', 10, relativePath: '__MACOSX/真包.zip'),
    ]);
    expect(merged, isEmpty);
  });
}
