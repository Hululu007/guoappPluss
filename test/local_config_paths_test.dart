import 'dart:io';

import 'package:duanju_app/local_config_paths.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late Directory candy;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local-config-paths');
    candy = Directory('${temp.path}/Download/Candy');
    for (final relative in [
      'py/甲站.py',
      'js/乙站.js',
      'modules/包.zip',
      'py/ext.json',
    ]) {
      final file = File('${candy.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('x');
    }
    File('${temp.path}/Download/外面.py').writeAsStringSync('x');
  });
  tearDown(() => temp.delete(recursive: true));

  test('Candy 根 config：./、裸路径、反斜杠同口径解析', () {
    final config = '${candy.path}/config.json';
    for (final ref in ['./py/甲站.py', 'py/甲站.py', r'py\甲站.py']) {
      final resolved = resolveLocalConfigReference(config, ref)!;
      expect(resolved.ok, isTrue, reason: ref);
      expect(resolved.resolvedPath, '${candy.path}/py/甲站.py');
      expect(resolved.allowedRoot, candy.path);
    }
    expect(resolveLocalConfigReference(config, './modules/包.zip')!.ok, isTrue);
    expect(resolveLocalConfigReference(config, 'js/乙站.js')!.ok, isTrue);
  });

  test('config 在子目录：../modules、../js 在 Candy 内可达', () {
    final config = '${candy.path}/py/config.json';
    final zip = resolveLocalConfigReference(config, '../modules/包.zip')!;
    expect(zip.ok, isTrue);
    expect(zip.resolvedPath, '${candy.path}/modules/包.zip');
    expect(resolveLocalConfigReference(config, r'..\js\乙站.js')!.ok, isTrue);
    expect(resolveLocalConfigReference(config, './ext.json')!.ok, isTrue);
  });

  test('逃出 Candy 拒绝并给中文提示（相对、绝对、file://、编码穿越）', () {
    final config = '${candy.path}/config.json';
    for (final ref in [
      '../外面.py',
      '../../外面.py',
      '${temp.path}/Download/外面.py',
      Uri.file('${temp.path}/Download/外面.py').toString(),
      '%2e%2e/%e5%a4%96%e9%9d%a2.py',
    ]) {
      final resolved = resolveLocalConfigReference(config, ref)!;
      expect(resolved.withinAllowedRoot, isFalse, reason: ref);
      expect(resolved.problem, contains('超出了允许范围'), reason: ref);
      expect(resolved.problem, contains(candy.path), reason: ref);
    }
  });

  test('相对路径不存在给中文明确提示（原引用 + 解析后路径）', () {
    final resolved = resolveLocalConfigReference(
      '${candy.path}/config.json',
      './py/不存在.py',
    )!;
    expect(resolved.withinAllowedRoot, isTrue);
    expect(resolved.exists, isFalse);
    expect(resolved.problem, contains('相对路径文件不存在'));
    expect(resolved.problem, contains('./py/不存在.py'));
    expect(resolved.problem, contains('${candy.path}/py/不存在.py'));
  });

  test('符号链接指向 Candy 外同样拒绝', () async {
    final link = Link('${candy.path}/py/链接.py');
    try {
      await link.create('${temp.path}/Download/外面.py');
    } on FileSystemException {
      return; // 平台不支持符号链接时跳过
    }
    final resolved = resolveLocalConfigReference(
      '${candy.path}/config.json',
      './py/链接.py',
    )!;
    expect(resolved.withinAllowedRoot, isFalse);
    expect(resolved.problem, contains('超出了允许范围'));
  });

  test('非 Candy 本地包：允许上一级、拒绝再上一级', () async {
    final pack = Directory('${temp.path}/pack');
    File('${pack.path}/py/甲.py')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
    File('${temp.path}/外面2.py').writeAsStringSync('x');
    final config = '${pack.path}/sub/config.json';
    expect(resolveLocalConfigReference(config, '../py/甲.py')!.ok, isTrue);
    final escaped = resolveLocalConfigReference(config, '../../外面2.py')!;
    expect(escaped.withinAllowedRoot, isFalse);
    expect(escaped.allowedRoot, pack.path);
  });

  test('远程引用不走本地解析', () {
    expect(
      resolveLocalConfigReference(
        '${candy.path}/config.json',
        'https://example.com/py/甲.py',
      ),
      isNull,
    );
    expect(isLocalConfigReference('//example.com/甲.py'), isFalse);
  });

  test('输入框相对路径以 Candy 为基准，逃出拒绝', () {
    expect(isLocalConfigInput('config.json'), isTrue);
    expect(isLocalConfigInput('py/config.json'), isTrue);
    expect(isLocalConfigInput(r'py\config.json'), isTrue);
    expect(isLocalConfigInput('./config.json'), isTrue);
    expect(isLocalConfigInput('https://example.com/config.json'), isFalse);
    expect(isLocalConfigInput('{"sites":[]}'), isFalse);
    expect(
      resolveLocalConfigInput('config.json', candy.path),
      '${candy.path}/config.json',
    );
    expect(
      resolveLocalConfigInput('py/config.json', candy.path),
      '${candy.path}/py/config.json',
    );
    expect(resolveLocalConfigInput('../config.json', candy.path), isNull);
    expect(
      resolveLocalConfigInput('/data/config.json', candy.path),
      '/data/config.json',
    );
  });

  test('带空格/括号的相对 config 文件名认本地，不当粘贴 JSON', () {
    expect(isLocalConfigInput('我的 配置.json'), isTrue);
    expect(isLocalConfigInput('py/config (1).json'), isTrue);
    expect(isLocalConfigInput('{"sites": []}'), isFalse);
    expect(isLocalConfigInput('[\n{"key":"a"}\n]'), isFalse);
    expect(
      resolveLocalConfigInput('我的 配置.json', candy.path),
      '${candy.path}/我的 配置.json',
    );
  });

  test('file 地址大小写/单斜杠/未编码空格中文归一成本机路径', () {
    final config = '${candy.path}/config.json';
    for (final ref in [
      'FILE://${candy.path}/py/甲站.py',
      'File:${candy.path}/py/甲站.py',
      'file://${candy.path}/py/甲站.py',
    ]) {
      expect(isLocalConfigReference(ref), isTrue, reason: ref);
      expect(resolveLocalConfigReference(config, ref)!.ok, isTrue, reason: ref);
    }
    expect(isLocalConfigInput('FILE:///data/我的 配置.json'), isTrue);
    expect(
      resolveLocalConfigInput('file:///data/我的 配置.json', candy.path),
      '/data/我的 配置.json',
    );
    expect(
      resolveLocalConfigInput(
        'file:///data/%E6%88%91%E7%9A%84%20%E9%85%8D%E7%BD%AE.json',
        candy.path,
      ),
      '/data/我的 配置.json',
    );
  });
}
