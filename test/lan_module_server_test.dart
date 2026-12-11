import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/lan_module_server.dart';
import 'package:flutter_test/flutter_test.dart';

Future<({int status, String body, String? cookie})> _send(
  HttpClient client,
  String method,
  Uri uri, {
  String? contentType,
  List<int>? bytes,
  Map<String, String>? headers,
}) async {
  final request = await client.openUrl(method, uri);
  if (contentType != null) {
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
  }
  headers?.forEach(request.headers.set);
  if (bytes != null) {
    request.add(bytes);
  }
  final response = await request.close();
  final body = await utf8.decodeStream(response);
  return (
    status: response.statusCode,
    body: body,
    cookie: response.headers.value(HttpHeaders.setCookieHeader),
  );
}

/// 地址不带令牌：填设备显示的短码换会话 Cookie。
Future<String> _unlock(HttpClient client, Uri base, String code) async {
  final res = await _send(
    client,
    'POST',
    base.resolve('unlock'),
    contentType: 'text/plain; charset=utf-8',
    bytes: utf8.encode(code),
  );
  expect(res.status, HttpStatus.ok);
  expect(res.cookie, contains('HttpOnly'));
  expect(res.cookie, contains('SameSite=Strict'));
  return res.cookie!.split(';').first;
}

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

  test('isPrivateIpv6 / isLanAddress identifies IPv6 LAN ranges', () {
    expect(isPrivateIpv6('::1'), isTrue);
    expect(isPrivateIpv6('fd00::1'), isTrue);
    expect(isPrivateIpv6('fd12:3456::abcd'), isTrue);
    expect(isPrivateIpv6('fe80::1'), isTrue);
    expect(isPrivateIpv6('fe80::1%en0'), isTrue);
    expect(isPrivateIpv6('febf::1'), isTrue);
    expect(isPrivateIpv6('fec0::1'), isFalse);
    expect(isPrivateIpv6('2001:db8::1'), isFalse);
    expect(isPrivateIpv6('::'), isFalse);
    expect(isPrivateIpv6('::ffff:192.168.1.20'), isTrue);
    expect(isPrivateIpv6('::ffff:8.8.8.8'), isFalse);
    expect(isLanAddress('127.0.0.1'), isTrue);
    expect(isLanAddress('fd00::2'), isTrue);
    expect(isLanAddress('8.8.8.8'), isFalse);
  });

  test('code unlocks upload page, rejects bad code/origin/url', () async {
    final temp = await Directory.systemTemp.createTemp('lan_module_test_');
    final server = await LanModuleServer.start(
      cacheDirectory: temp,
      resolveAddresses: () async => ['127.0.0.1'],
      bindAddress: InternetAddress.loopbackIPv4,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final base = Uri.parse(server.urls.single);
    // 地址不带令牌，旧的令牌路径不再存在。
    expect(base.path, '/');
    expect(server.code, matches(RegExp(r'^\d{6}$')));
    final missing = await _send(
      client,
      'GET',
      base.replace(path: '/wrong-token/'),
    );
    expect(missing.status, HttpStatus.notFound);

    // 未验证只给填码页，提交接口直接拒。
    final lockedPage = await _send(client, 'GET', base);
    expect(lockedPage.status, HttpStatus.ok);
    expect(lockedPage.body, contains('请输入设备上显示的 6 位验证码'));
    expect(lockedPage.body, isNot(contains('发送下载地址')));
    final unauth = await _send(
      client,
      'POST',
      base.resolve('url'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode('https://example.com/mod.zip'),
    );
    expect(unauth.status, HttpStatus.unauthorized);
    final wrongCode = await _send(
      client,
      'POST',
      base.resolve('unlock'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode(server.code == '000000' ? '111111' : '000000'),
    );
    expect(wrongCode.status, HttpStatus.unauthorized);

    final cookie = await _unlock(client, base, server.code);
    final auth = {HttpHeaders.cookieHeader: cookie};
    final page = await _send(client, 'GET', base, headers: auth);
    expect(page.status, HttpStatus.ok);
    expect(page.body, contains('局域网安装模块'));
    expect(page.body, isNot(contains(server.code)));

    // 跨站 Origin 即使带 Cookie 也拒。
    final crossOrigin = await _send(
      client,
      'POST',
      base.resolve('url'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode('https://example.com/mod.zip'),
      headers: {...auth, HttpHeaders.originHeader: 'http://evil.example'},
    );
    expect(crossOrigin.status, HttpStatus.forbidden);

    final badUrl = await _send(
      client,
      'POST',
      base.resolve('url'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode('ftp://example.com/mod.zip'),
      headers: auth,
    );
    expect(badUrl.status, HttpStatus.badRequest);

    final okUrl = await _send(
      client,
      'POST',
      base.resolve('url'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode('https://example.com/mod.zip'),
      headers: {...auth, HttpHeaders.originHeader: 'http://${base.authority}'},
    );
    expect(okUrl.status, HttpStatus.ok);
    final payload = await server.received;
    expect(payload, isA<LanModuleUrl>());
    expect((payload as LanModuleUrl).url, 'https://example.com/mod.zip');

    final second = await _send(
      client,
      'POST',
      base.resolve('url'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode('https://example.com/other.zip'),
      headers: auth,
    );
    expect(second.status, HttpStatus.conflict);
  });

  test('validates and writes uploaded zip file', () async {
    final temp = await Directory.systemTemp.createTemp('lan_module_zip_');
    final server = await LanModuleServer.start(
      cacheDirectory: temp,
      resolveAddresses: () async => ['127.0.0.1'],
      bindAddress: InternetAddress.loopbackIPv4,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final base = Uri.parse(server.urls.single);
    final auth = {
      HttpHeaders.cookieHeader: await _unlock(client, base, server.code),
    };
    final invalid = await _send(
      client,
      'POST',
      base.resolve('upload'),
      contentType: 'application/octet-stream',
      bytes: utf8.encode('not-a-zip'),
      headers: auth,
    );
    expect(invalid.status, HttpStatus.badRequest);

    final zipBytes = [0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4];
    final uploaded = await _send(
      client,
      'POST',
      base.resolve('upload'),
      contentType: 'application/octet-stream',
      bytes: zipBytes,
      headers: auth,
    );
    expect(uploaded.status, HttpStatus.ok);
    final payload = await server.received;
    expect(payload, isA<LanModuleFile>());
    final saved = File((payload as LanModuleFile).path);
    expect(await saved.exists(), isTrue);
    expect(await saved.readAsBytes(), zipBytes);
  });
}
