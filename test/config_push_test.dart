import 'package:duanju_app/remote/remote_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _syncBackupTests();
  test('config push url validation only accepts http json addresses', () {
    expect(isValidConfigPushUrl('https://example.com/config.json'), isTrue);
    expect(isValidConfigPushUrl(' http://192.168.1.8:8080/a.json '), isTrue);
    expect(isValidConfigPushUrl(''), isFalse);
    expect(isValidConfigPushUrl('config.json'), isFalse);
    expect(isValidConfigPushUrl('ftp://example.com/config.json'), isFalse);
    expect(isValidConfigPushUrl('https:///config.json'), isFalse);
    expect(isValidConfigPushUrl('{"sites":[]}'), isFalse);
    expect(isValidConfigPushUrl('https://example.com/${'a' * 4096}'), isFalse);
  });

  test('config push page posts url with qr token from query', () {
    expect(configPushPageHtml, contains('推送影视配置到糖果'));
    expect(configPushPageHtml, contains("fetch('/config?t='"));
    expect(configPushPageHtml, contains('同一 Wi-Fi'));
  });
}

void _syncBackupTests() {
  test('同步备份保留电视形态', () {
    final out = preserveDisplayModeInBackup(
      '{"displayMode":"phone","themeMode":"dark"}',
      'television',
    );
    expect(out, contains('"displayMode":"television"'));
    expect(out, contains('"themeMode":"dark"'));
    expect(preserveDisplayModeInBackup('bad', 'television'), 'bad');
  });
}
