import 'dart:convert';
import 'dart:typed_data';

import 'package:duanju_app/ui/modules/module_bundle.dart';
import 'package:duanju_app/ui/modules/module_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('整包打包后可拆回内层模块，普通模块包不误判', () {
    Uint8List pkg(String id) => buildStoreZip({
      'manifest.json': Uint8List.fromList(
        utf8.encode('{"id":"$id","name":"$id","version":"1.0.0"}'),
      ),
      'main.js': Uint8List.fromList(utf8.encode('// $id')),
    });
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
}
