import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/lan_webdav_server.dart';
import 'package:duanju_app/webdav_sync_data.dart';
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

void main() {
  test('serves WebDAV form without leaking old password and validates config', () async {
    final server = await LanWebDavServer.start(
      initial: const WebDavConfig(
        url: 'https://dav.example.com/dav/',
        directory: 'guoapp',
        username: 'alice',
        password: 'existing-secret-password',
        autoSync: true,
      ),
      resolveAddresses: () async => ['127.0.0.1'],
      bindAddress: InternetAddress.loopbackIPv4,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
    });

    final base = Uri.parse(server.urls.single);
    expect(base.path, '/');
    final wrong = await _send(client, 'GET', base.replace(path: '/wrong/'));
    expect(wrong.status, HttpStatus.notFound);

    // 未验证只给填码页：不下发预填的原配置，提交接口直接拒。
    final lockedPage = await _send(client, 'GET', base);
    expect(lockedPage.status, HttpStatus.ok);
    expect(lockedPage.body, contains('请输入设备上显示的 6 位验证码'));
    expect(lockedPage.body, isNot(contains('dav.example.com')));
    expect(lockedPage.body, isNot(contains('alice')));
    final unauth = await _send(
      client,
      'POST',
      base.resolve('config'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(jsonEncode({'url': 'https://dav.example.com/dav/'})),
    );
    expect(unauth.status, HttpStatus.unauthorized);

    final unlock = await _send(
      client,
      'POST',
      base.resolve('unlock'),
      contentType: 'text/plain; charset=utf-8',
      bytes: utf8.encode(server.code),
    );
    expect(unlock.status, HttpStatus.ok);
    expect(unlock.cookie, contains('HttpOnly'));
    final auth = {
      HttpHeaders.cookieHeader: unlock.cookie!.split(';').first,
    };

    final page = await _send(client, 'GET', base, headers: auth);
    expect(page.status, HttpStatus.ok);
    expect(page.body, contains('局域网配置 WebDAV'));
    expect(page.body, contains('https://dav.example.com/dav/'));
    expect(page.body, isNot(contains('existing-secret-password')));

    // 跨站 Origin 即使带 Cookie 也拒。
    final crossOrigin = await _send(
      client,
      'POST',
      base.resolve('config'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(jsonEncode({'url': 'https://dav.example.com/dav/'})),
      headers: {...auth, HttpHeaders.originHeader: 'http://evil.example'},
    );
    expect(crossOrigin.status, HttpStatus.forbidden);

    final bad = await _send(
      client,
      'POST',
      base.resolve('config'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(jsonEncode({'url': 'ftp://bad.example.com'})),
      headers: auth,
    );
    expect(bad.status, HttpStatus.badRequest);

    final ok = await _send(
      client,
      'POST',
      base.resolve('config'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(
        jsonEncode({
          'url': 'https://dav.jianguoyun.com/dav/',
          'directory': 'xiaoguo',
          'username': 'bob',
          'password': '',
          'keepPassword': true,
        }),
      ),
      headers: {
        ...auth,
        HttpHeaders.originHeader: 'http://${base.authority}',
      },
    );
    expect(ok.status, HttpStatus.ok);
    final received = await server.received;
    expect(received.url, 'https://dav.jianguoyun.com/dav/');
    expect(received.directory, 'xiaoguo');
    expect(received.username, 'bob');
    expect(received.password, 'existing-secret-password');
  });
}
