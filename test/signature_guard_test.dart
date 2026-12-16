import 'package:flutter_test/flutter_test.dart';
import 'package:duanju_app/signature_guard.dart';

void main() {
  test('官方指纹放行，大小写/冒号格式不敏感', () {
    final official = officialSignatureSha256.first;
    expect(signatureBlocked(official), isFalse);
    expect(signatureBlocked(official.toUpperCase()), isFalse);
  });

  test('重签名指纹拦截', () {
    expect(signatureBlocked('0' * 64), isTrue);
  });

  test('指纹为空放行防误杀', () {
    expect(signatureBlocked(''), isFalse);
    expect(signatureBlocked('  '), isFalse);
  });
}
