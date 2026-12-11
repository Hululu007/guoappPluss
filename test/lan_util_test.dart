import 'package:duanju_app/lan_util.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isPrivateIpv4 identifies LAN ranges', () {
    expect(isPrivateIpv4('192.168.1.20'), isTrue);
    expect(isPrivateIpv4('10.0.0.5'), isTrue);
    expect(isPrivateIpv4('172.16.0.1'), isTrue);
    expect(isPrivateIpv4('172.31.255.254'), isTrue);
    expect(isPrivateIpv4('172.32.0.1'), isFalse);
    expect(isPrivateIpv4('8.8.8.8'), isFalse);
    expect(isPrivateIpv4('169.254.1.1'), isFalse);
  });

  test('lanTokenMatches requires exact match', () {
    expect(lanTokenMatches('123456', '123456'), isTrue);
    expect(lanTokenMatches('123457', '123456'), isFalse);
    expect(lanTokenMatches('12345', '123456'), isFalse);
  });
}
