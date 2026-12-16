import 'dart:convert';
import 'dart:io';

import 'app_language.dart';

import 'package:path/path.dart' as path;

class LocalFiles {
  LocalFiles(this.root);

  static const marker = 'users.json';

  final Directory root;

  Directory get _staging => Directory('${root.path}.new');
  Directory get _retired => Directory('${root.path}.old');

  File _file(Directory directory, String name) =>
      File(path.join(directory.path, name));

  Future<bool> _complete(Directory directory) async {
    final primary = _file(directory, marker);
    if (await primary.exists()) return true;
    return File('${primary.path}.bak').exists();
  }

  Future<bool> exists() async {
    final checks = await Future.wait<bool>([
      _complete(root),
      _staging.exists(),
      _retired.exists(),
    ]);
    final ready = checks[0];
    final hasStaging = checks[1];
    final hasRetired = checks[2];
    if (ready) {
      if (hasStaging) await _staging.delete(recursive: true);
      if (hasRetired) await _retired.delete(recursive: true);
      return true;
    }
    if (hasStaging && await _complete(_staging)) {
      if (await root.exists()) await root.delete(recursive: true);
      await _staging.rename(root.path);
    } else if (hasRetired && await _complete(_retired)) {
      if (await root.exists()) await root.delete(recursive: true);
      await _retired.rename(root.path);
    }
    for (final leftover in [_staging, _retired]) {
      if (await leftover.exists()) await leftover.delete(recursive: true);
    }
    return _complete(root);
  }

  Future<Object?> read(String name) async {
    final file = _file(root, name);
    final backup = File('${file.path}.bak');
    var found = false;
    for (final candidate in [file, backup]) {
      if (!await candidate.exists()) continue;
      found = true;
      final bytes = await load(candidate);
      try {
        return jsonDecode(utf8.decode(bytes));
      } on FormatException {
        continue;
      }
    }
    if (found) throw FormatException(tr('{0} 内容无法解析', [name]));
    return null;
  }

  Future<void> quarantine(String name) async {
    final file = _file(root, name);
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (await candidate.exists()) {
        await candidate.rename('${candidate.path}.corrupt');
      }
    }
  }

  Future<List<int>> load(File file) => file.readAsBytes();

  bool _flushOnWrite = true;

  Future<void> persist(File file, String content, {bool flush = true}) =>
      file.writeAsString(content, flush: flush);

  Future<void> _write(
    Directory directory,
    String name,
    Object? value, {
    bool flush = true,
  }) async {
    final file = _file(directory, name);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await persist(temp, jsonEncode(value), flush: flush);
    if (await file.exists()) await file.rename('${file.path}.bak');
    await temp.rename(file.path);
  }

  Future<void> write(String name, Object? value) =>
      _write(root, name, value, flush: _flushOnWrite);

  Future<void> writeUnflushed(String name, Object? value) {
    final previous = _flushOnWrite;
    _flushOnWrite = false;
    try {
      return write(name, value);
    } finally {
      _flushOnWrite = previous;
    }
  }

  /// 记录文件（主文件或 .bak 副本）是否存在。经 [read]
  /// 判断，内存替身等子类覆写 read 后同样可用、不走真实 IO。
  Future<bool> hasFile(String name) => _existsViaRead(name);

  /// 该记录是否有损坏隔离原件（[quarantine] 改名的 .corrupt）。
  Future<bool> hasCorrupt(String name) async =>
      await _existsViaRead('$name.corrupt') ||
      await _existsViaRead('$name.bak.corrupt');

  Future<bool> _existsViaRead(String name) async {
    try {
      return await read(name) != null;
    } on FormatException {
      return true;
    }
  }

  /// 下一次 [replaceAll] 是否保留备份外未知文件。做成开关
  /// 而不是给 replaceAll 加参数：已有子类覆写签名不变。
  bool preserveUnknownOnNextReplace = false;

  /// 整目录替换。[preserveUnknownOnNextReplace] 开启时把
  /// 现有目录里不在 [files] 里的文件原样带进新目录（备份
  /// 外未知文件、旧备份没有的 music.json、损坏隔离原件都
  /// 不因恢复被删）；被覆盖文件的 .bak 旧副本与 .tmp
  /// 临时文件不带，避免恢复后又读回旧值。拷贝失败直接
  /// 抛错且原目录不动，不静默丢文件。
  Future<void> replaceAll(Map<String, Object?> files) async {
    final preserveUnknown = preserveUnknownOnNextReplace;
    preserveUnknownOnNextReplace = false;
    if (await _staging.exists()) await _staging.delete(recursive: true);
    for (final entry in files.entries) {
      if (entry.key != marker) await _write(_staging, entry.key, entry.value);
    }
    if (preserveUnknown) await _copyUnknown(files.keys.toSet());
    await _write(_staging, marker, files[marker]);
    await _swapStaging();
  }

  /// 原始文件内容整目录替换（原始配置 recovery 导入用）：
  /// 值是文件原文，不再 JSON 编码一层。语义同 [replaceAll]。
  Future<void> replaceAllRaw(
    Map<String, String> files, {
    bool preserveUnknown = false,
  }) async {
    if (await _staging.exists()) await _staging.delete(recursive: true);
    for (final entry in files.entries) {
      if (entry.key == marker) continue;
      final file = _file(_staging, entry.key);
      await file.parent.create(recursive: true);
      await persist(file, entry.value);
    }
    if (preserveUnknown) await _copyUnknown(files.keys.toSet());
    final markerFile = _file(_staging, marker);
    await markerFile.parent.create(recursive: true);
    await persist(markerFile, files[marker] ?? '');
    await _swapStaging();
  }

  Future<void> _copyUnknown(Set<String> known) async {
    if (!await root.exists()) return;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final name = path
          .relative(entity.path, from: root.path)
          .replaceAll(r'\', '/');
      if (known.contains(name) || name.endsWith('.tmp')) continue;
      // 被本次替换覆盖的文件，其 .bak 是恢复前旧值：不带进
      // 新目录，否则新文件损坏时会回退到恢复前记录。
      if (name.endsWith('.bak') &&
          known.contains(name.substring(0, name.length - 4))) {
        continue;
      }
      final target = _file(_staging, name);
      await target.parent.create(recursive: true);
      await entity.copy(target.path);
    }
  }

  Future<void> _swapStaging() async {
    if (await _retired.exists()) await _retired.delete(recursive: true);
    if (await root.exists()) await root.rename(_retired.path);
    await _staging.rename(root.path);
    await _retired.delete(recursive: true).catchError((Object _) => _retired);
  }

  Future<void> remove(String directory) async {
    final target = Directory(path.join(root.path, directory));
    if (await target.exists()) await target.delete(recursive: true);
  }

  /// 备份副本里含敏感旧键（如已删除功能的 token）时删掉备份：
  /// 主文件写新版会把旧版改名成 .bak，凭据不能在备份里残留。
  /// 不含则保留备份的容错作用。
  Future<void> scrubBackup(String name, List<String> needles) async {
    final backup = File('${_file(root, name).path}.bak');
    if (!await backup.exists()) return;
    final text = await backup.readAsString().catchError((Object _) => '');
    if (needles.any(text.contains)) await backup.delete();
  }

  /// 删除单个记录文件（含 .bak 备份副本），不存在时静默跳过。
  Future<void> removeFile(String name) async {
    final file = _file(root, name);
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (await candidate.exists()) await candidate.delete();
    }
  }

  Future<Map<String, String>> dump() async {
    final files = <String, String>{};
    if (!await root.exists()) return files;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final name = path.relative(entity.path, from: root.path);
      files[name.replaceAll(r'\', '/')] = await entity
          .readAsString()
          .catchError((Object _) => '');
    }
    return files;
  }
}
