import 'dart:io';

/// 局域网地址判定与本机地址枚举（手机遥控用）。

bool isPrivateIpv4(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return false;
  final octets = [for (final part in parts) int.tryParse(part)];
  if (octets.any((value) => value == null || value < 0 || value > 255)) {
    return false;
  }
  final a = octets[0]!;
  final b = octets[1]!;
  if (a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

/// 令牌定长常量时间比较（长度不同直接不等）。
bool lanTokenMatches(String submitted, String expected) {
  if (submitted.length != expected.length) return false;
  var difference = 0;
  for (var i = 0; i < submitted.length; i++) {
    difference |= submitted.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return difference == 0;
}

Future<List<String>> localLanAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );
  final preferred = <String>[];
  final fallback = <String>[];
  for (final interface in interfaces) {
    for (final address in interface.addresses) {
      final host = address.address;
      if (host.startsWith('169.254.') || host.startsWith('127.')) continue;
      if (isPrivateIpv4(host)) {
        if (!preferred.contains(host)) preferred.add(host);
      } else {
        if (!fallback.contains(host)) fallback.add(host);
      }
    }
  }
  return [...preferred, ...fallback];
}
