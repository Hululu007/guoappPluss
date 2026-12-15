import 'package:duanju_app/catalog_sort.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('拼音守卫：单字母不假命中，缩写与全拼可命中', () {
    expect(matchesTitle('霸道总裁', 'b'), isFalse);
    expect(matchesTitle('霸道总裁', 'bd'), isTrue);
    expect(matchesTitle('霸道总裁', 'badao'), isTrue);
    expect(matchesTitle('霸道总裁', '总裁'), isTrue);
    expect(matchesTitle('霸道总裁', 'xyz'), isFalse);
  });
}
