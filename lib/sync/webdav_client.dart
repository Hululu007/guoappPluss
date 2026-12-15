import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../app_language.dart';
import '../lan_util.dart' show isPrivateIpv4;
import 'sync_envelope.dart';

/// 云端文件原文 + 服务器 ETag（没有则为空，退化为指纹裁决）。
class SyncRemoteData {
  const SyncRemoteData(this.content, {this.etag});
  final String content;
  final String? etag;
}

/// PUT 的 If-Match/If-None-Match 不成立（412）：云端在本次
/// 拉取之后已被别的设备改过，不能覆盖，按冲突处理。
class SyncPreconditionFailed implements Exception {
  const SyncPreconditionFailed();
  @override
  String toString() => tr('云端已被其他设备更新');
}

/// 同步被取消（退出超时等）：请求已中止，不算失败。
class SyncCancelled implements Exception {
  const SyncCancelled();
  @override
  String toString() => tr('同步已取消');
}

/// 同步传输抽象：WebDAV 实现，测试可注入内存实现。
abstract interface class SyncTransport {
  /// 拉取云端信封原文；云端还没有文件时返回 null。
  /// [cancelSignal] 完成时中止在途请求（抛 [SyncCancelled]）。
  Future<SyncRemoteData?> fetch({Future<void>? cancelSignal});

  /// 把信封原文写到云端（覆盖）。[ifMatch] 是拉取时拿到的
  /// ETag，带上做条件写；[createOnly] 表示云端应不存在
  /// （If-None-Match: *）。条件不成立抛 [SyncPreconditionFailed]。
  Future<void> store(
    String content, {
    String? ifMatch,
    bool createOnly = false,
    Future<void>? cancelSignal,
  });
}

/// WebDAV 同步文件客户端：只做单个 JSON 文件的 GET/PUT，
/// 目录不存在时 MKCOL 逐级补建。密码只进 Authorization 头，
/// 不进日志、不进备份、不落明文文件。
class WebDavSyncTransport implements SyncTransport {
  WebDavSyncTransport({
    required this.fileUri,
    required this.username,
    required this.password,
    this._httpClientFactory,
  });

  final Uri fileUri;
  final String username;
  final String password;
  final HttpClient Function()? _httpClientFactory;

  static const fileName = 'candy-sync.json';
  static const _timeout = Duration(seconds: 20);

  /// 解析用户填写的 WebDAV 地址为同步文件地址。
  ///
  /// - 以 `.json` 结尾：当作完整文件地址原样用；
  /// - 其他：当作目录，在其下放 [fileName]（坚果云填
  ///   `https://dav.jianguoyun.com/dav/` 或自建目录均可）。
  /// 地址里带账号密码（userinfo）直接拒绝，避免凭据进偏好/日志。
  static Uri resolveFileUri(String input) {
    final trimmed = input.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      throw FormatException(tr('WebDAV 地址无效，请填写 http(s) 地址'));
    }
    if (uri.userInfo.isNotEmpty) {
      throw FormatException(tr('地址里不要带账号密码，请填到下面的账号密码框'));
    }
    if (uri.path.toLowerCase().endsWith('.json')) {
      return uri.replace(query: null, fragment: null);
    }
    final directory = uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return uri.replace(
      path: '$directory$fileName',
      query: null,
      fragment: null,
    );
  }

  /// 明文 http 且不在局域网：密码会明文过网，界面要提醒。
  static bool isInsecureRemote(Uri uri) =>
      uri.scheme == 'http' &&
      !isPrivateIpv4(uri.host) &&
      uri.host != 'localhost' &&
      uri.host != '127.0.0.1';

  /// 重定向裁决（纯函数，可测）：返回目标与是否可带密码。
  ///
  /// - https→http 降级一律拒绝（同主机也不行，密码与同步
  ///   数据不能被降到明文）；
  /// - 跨源（主机或端口不同）只允许 GET 且不带密码、不带
  ///   body；PUT/MKCOL 跨源直接报错，绝不把同步数据与
  ///   密码转给第三方；跨源目标还必须是 https；
  /// - 非 GET 只跟 307/308（301/302/303 语义会改方法或
  ///   丢 body，写入请求不接受）。
  @visibleForTesting
  static ({Uri target, bool sendAuth}) resolveRedirect({
    required String method,
    required Uri from,
    required String location,
    required int statusCode,
  }) {
    final target = from.resolve(location);
    if (target.userInfo.isNotEmpty ||
        (target.scheme != 'https' && target.scheme != 'http') ||
        target.host.isEmpty) {
      throw StateError(tr('WebDAV 重定向到不安全地址，已拒绝'));
    }
    if (from.scheme == 'https' && target.scheme == 'http') {
      throw StateError(tr('WebDAV 重定向把 https 降级为 http，已拒绝'));
    }
    // 同主机 http→https 升级（默认端口 80→443）仍算同源，
    // 密码可带；其他端口变化按跨源处理，不带密码。
    final sameOrigin =
        target.host == from.host &&
        (target.port == from.port ||
            (from.scheme == 'http' &&
                target.scheme == 'https' &&
                from.port == 80 &&
                target.port == 443));
    if (method != 'GET' &&
        statusCode != HttpStatus.temporaryRedirect &&
        statusCode != 308) {
      throw StateError(tr('WebDAV 服务器拒绝写入（{0}）', [statusCode]));
    }
    if (!sameOrigin) {
      if (method != 'GET') {
        throw StateError(tr('WebDAV 把写入请求重定向到其他服务器，已拒绝'));
      }
      if (target.scheme != 'https') {
        throw StateError(tr('WebDAV 重定向到不安全地址，已拒绝'));
      }
      return (target: target, sendAuth: false);
    }
    return (target: target, sendAuth: true);
  }

  String get _authorization =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  HttpClient _client() =>
      (_httpClientFactory?.call() ?? HttpClient())
        ..connectionTimeout = const Duration(seconds: 10);

  /// 取消信号完成时强关客户端中止在途请求：PUT 带
  /// Content-Length，中途断开服务器按不完整请求丢弃，
  /// 尽量不留半截云端文件。返回是否已取消的探针。
  bool Function() _watchCancel(HttpClient client, Future<void>? signal) {
    var cancelled = false;
    if (signal != null) {
      unawaited(
        signal.then((_) {
          cancelled = true;
          client.close(force: true);
        }),
      );
    }
    return () => cancelled;
  }

  @override
  Future<SyncRemoteData?> fetch({Future<void>? cancelSignal}) async {
    final client = _client();
    final cancelled = _watchCancel(client, cancelSignal);
    try {
      final response = await _send(client, 'GET', fileUri);
      if (response.statusCode == HttpStatus.notFound) {
        await _drain(response);
        return null;
      }
      _requireOk(response, allowMissing: true);
      final etag = response.headers.value(HttpHeaders.etagHeader);
      final bytes = <int>[];
      await for (final chunk in response.timeout(_timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > SyncEnvelope.maxBytes) {
          throw StateError(tr('云端同步数据过大，已拒绝'));
        }
      }
      return SyncRemoteData(utf8.decode(bytes), etag: etag);
    } on SocketException {
      if (cancelled()) throw const SyncCancelled();
      throw StateError(tr('连不上 WebDAV 服务器，请检查地址和网络'));
    } on TimeoutException {
      if (cancelled()) throw const SyncCancelled();
      throw StateError(tr('WebDAV 连接超时，请稍后再试'));
    } on HttpException {
      if (cancelled()) throw const SyncCancelled();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> store(
    String content, {
    String? ifMatch,
    bool createOnly = false,
    Future<void>? cancelSignal,
  }) async {
    final client = _client();
    final cancelled = _watchCancel(client, cancelSignal);
    final headers = <String, String>{
      if (ifMatch != null && ifMatch.isNotEmpty)
        HttpHeaders.ifMatchHeader: ifMatch,
      if (createOnly) HttpHeaders.ifNoneMatchHeader: '*',
    };
    try {
      if (cancelled()) throw const SyncCancelled();
      var response = await _send(
        client,
        'PUT',
        fileUri,
        body: utf8.encode(content),
        headers: headers,
      );
      if (response.statusCode == HttpStatus.notFound ||
          response.statusCode == HttpStatus.conflict) {
        // 父目录不存在（坚果云新目录常见）：逐级 MKCOL 后重试一次。
        await _drain(response);
        await _ensureParentDirectories(client);
        if (cancelled()) throw const SyncCancelled();
        response = await _send(
          client,
          'PUT',
          fileUri,
          body: utf8.encode(content),
          headers: headers,
        );
      }
      _requireOk(response);
      await _drain(response);
    } on SocketException {
      if (cancelled()) throw const SyncCancelled();
      throw StateError(tr('连不上 WebDAV 服务器，请检查地址和网络'));
    } on TimeoutException {
      if (cancelled()) throw const SyncCancelled();
      throw StateError(tr('WebDAV 连接超时，请稍后再试'));
    } on HttpException {
      if (cancelled()) throw const SyncCancelled();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _ensureParentDirectories(HttpClient client) async {
    final segments = fileUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length < 2) return;
    var path = '';
    for (final segment in segments.sublist(0, segments.length - 1)) {
      path = '$path/$segment';
      final uri = fileUri.replace(path: '$path/');
      final response = await _send(client, 'MKCOL', uri);
      // 201 新建、405 已存在都算好；401/403 等在 _requireOk 报错。
      if (response.statusCode != HttpStatus.created &&
          response.statusCode != HttpStatus.methodNotAllowed &&
          response.statusCode != HttpStatus.ok) {
        _requireOk(response);
      }
      await _drain(response);
    }
  }

  /// 发请求并手动跟随重定向，裁决见 [resolveRedirect]：
  /// 降级/跨源写入拒绝，跨源 GET 不带密码与 body。
  Future<HttpClientResponse> _send(
    HttpClient client,
    String method,
    Uri uri, {
    List<int>? body,
    Map<String, String> headers = const {},
    bool sendAuth = true,
    int redirects = 0,
  }) async {
    final request = await client.openUrl(method, uri).timeout(_timeout);
    request.followRedirects = false;
    if (sendAuth && username.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, _authorization);
    }
    request.headers.set(HttpHeaders.userAgentHeader, 'CandySync/1');
    headers.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close().timeout(_timeout);
    final location = response.headers.value(HttpHeaders.locationHeader);
    final isRedirect =
        response.statusCode == HttpStatus.movedPermanently ||
        response.statusCode == HttpStatus.found ||
        response.statusCode == HttpStatus.seeOther ||
        response.statusCode == HttpStatus.temporaryRedirect ||
        response.statusCode == 308;
    if (!isRedirect || location == null) return response;
    await _drain(response);
    if (redirects >= 3) throw StateError(tr('WebDAV 重定向次数过多'));
    final decision = resolveRedirect(
      method: method,
      from: uri,
      location: location,
      statusCode: response.statusCode,
    );
    return _send(
      client,
      method,
      decision.target,
      // 跨源只可能是 GET，本就没有 body；同源才续带。
      body: decision.sendAuth ? body : null,
      headers: decision.sendAuth ? headers : const {},
      sendAuth: decision.sendAuth,
      redirects: redirects + 1,
    );
  }

  void _requireOk(HttpClientResponse response, {bool allowMissing = false}) {
    final code = response.statusCode;
    if (code >= 200 && code < 300) return;
    if (allowMissing && code == HttpStatus.notFound) return;
    if (code == HttpStatus.preconditionFailed) {
      throw const SyncPreconditionFailed();
    }
    if (code == HttpStatus.unauthorized || code == HttpStatus.forbidden) {
      throw StateError(tr('WebDAV 账号或密码不对'));
    }
    throw StateError(tr('WebDAV 请求失败（{0}）', [code]));
  }

  Future<void> _drain(HttpClientResponse response) async {
    try {
      await response.drain<void>().timeout(_timeout);
    } catch (_) {}
  }
}
