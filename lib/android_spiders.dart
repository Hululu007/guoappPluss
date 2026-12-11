import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'app_language.dart';
import 'models.dart';
import 'python_spider_host.dart';
import 'secret_vault.dart';
import 'source_modules.dart';
import 'web_sniff.dart';

/// 爬虫站点服务（FongMi .py 与 csp_ Java jar）。
///
/// JS（type3）与 type4 站点全端走 Go 核心；.py Python 爬虫安卓经
/// MethodChannel `com.guoapp/spider` 交 Chaquopy、PC（Windows/
/// macOS/Linux）交内置离线 Python 子进程宿主、iOS/iPad 同网借力
/// 安卓/PC 引擎服务（无引擎明确标注跳过）；csp_ Java jar 仅安卓
/// DexClassLoader。本服务负责下载脚本/jar（jar 按配置 md5 校验）、
/// 持久化站点记录与五入口分发。
///
/// 通道契约（与安卓侧约定，勿单方改）：
/// - method `validate`：args 与 `call` 相同（method/args 可空），
///   原生侧加载脚本并 init(ext) 成功即返回任意值，失败抛
///   PlatformException（message 为可读原因）。
/// - method `call`：args 为 {kind, siteId, scriptPath,
///   ext, method, args}（java 另带 api=csp_类名、configUrl），
///   返回 JSON 字符串（爬虫原始
///   返回值序列化）；method 取 homeContent/homeVideoContent/
///   categoryContent/detailContent/searchContent/playerContent，
///   args 分别为 [true]/[]/[tid, pg, true, extendMap]/[[id]]/
///   [key, false, pg]/[flag, id, []]。ext 为 JSON 字符串透传
///   （配置 ext 是字符串原样、是对象序列化），与 FongMi init 一致。
class AndroidSpiderFailure implements Exception {
  const AndroidSpiderFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

const androidSpiderChannelName = 'com.guoapp/spider';
const androidSpiderTokenPrefix = 'android-spider:';
const androidSpiderPythonRuntime = 'catvod-python';
const androidSpiderJavaRuntime = 'catvod-java';

/// 脚本 / 封面大小上限，防配置塞超大文件撑爆存储与内存。
const androidSpiderScriptMaxBytes = 4 << 20;

/// jar 上限：成品 jar 常带 .so 资产（如 yt-dlp 21MB），给 64MB。
const androidSpiderJarMaxBytes = 64 << 20;
const androidSpiderCoverMaxBytes = 8 << 20;

/// 接口导入 UA 轮换表（与 Go 核心 catvodUserAgents 对齐）：饭太硬/摸鱼/
/// 爸爸等接口只对影视类客户端下发配置，FongMi/TVBox 基于 OkHttp，
/// 默认 UA 为 okhttp/x.y.z，服务端多以此识别。依次尝试老 TVBox 的
/// OkHttp 3.12.11（首选）、新版 OkHttp、旧版 OkHttp、Dalvik、浏览器 UA。
const androidSpiderUserAgents = [
  'okhttp/3.12.11',
  'okhttp/4.12.0',
  'okhttp/3.12.13',
  'Dalvik/2.1.0 (Linux; U; Android 13; TV Build/TQ3A.230901.001)',
  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
];

/// 把接口返回体还原成配置 JSON 文本：明文 JSON、整段 base64、
/// 图片尾部拼接 base64（饭太硬式伪装）。无法识别返回 null。
/// 与 Go 核心 decodeCatvodConfig 行为对齐。
String? decodeAndroidSpiderConfig(List<int> bytes) {
  String? parse(String text) {
    for (final candidate in [
      text,
      // 参考服务器 FixJson：去掉整行 // 注释再试。
      text
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n'),
    ]) {
      try {
        final decoded = jsonDecode(candidate);
        if (decoded is Map &&
            decoded['sites'] is List &&
            (decoded['sites'] as List).isNotEmpty) {
          return candidate;
        }
      } catch (_) {}
    }
    return null;
  }

  final text = utf8.decode(bytes, allowMalformed: true).trim();
  final direct = parse(text);
  if (direct != null) return direct;
  final brace = text.indexOf('{');
  if (brace > 0) {
    final sliced = parse(text.substring(brace));
    if (sliced != null) return sliced;
  }
  final decrypted = decryptAndroidSpider2423(text);
  if (decrypted != null) {
    final restored = decodeAndroidSpiderConfig(utf8.encode(decrypted));
    if (restored != null) return restored;
  }
  String? longest;
  for (final match in RegExp(
    r'[A-Za-z0-9+/=_-]{200,}',
  ).allMatches(String.fromCharCodes(bytes.map((b) => b < 128 ? b : 32)))) {
    final run = match.group(0)!;
    if (longest == null || run.length > longest.length) longest = run;
  }
  if (longest == null) return null;
  var normalized = longest.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = normalized.length % 4;
  if (remainder != 0) normalized += '=' * (4 - remainder);
  try {
    return parse(utf8.decode(base64Decode(normalized)).trim());
  } catch (_) {
    return null;
  }
}

/// 中文 URL 逐段编码：路径/查询逐段 percent-encode，已编码 %XX
/// 原样保留防双重编码。
String normalizeAndroidSpiderUrl(String url) {
  final uri = Uri.tryParse(url.replaceAll(RegExp(r'\s+'), ''));
  if (uri == null || uri.host.isEmpty) return url;
  String escape(String segment) {
    final buffer = StringBuffer();
    final bytes = utf8.encode(segment);
    for (var i = 0; i < bytes.length; i++) {
      final byte = bytes[i];
      if (byte == 0x25 &&
          i + 2 < bytes.length &&
          _isHexByte(bytes[i + 1]) &&
          _isHexByte(bytes[i + 2])) {
        buffer.write(String.fromCharCodes(bytes.sublist(i, i + 3)));
        i += 2;
      } else if (byte < 128) {
        buffer.writeCharCode(byte);
      } else {
        buffer.write(
          '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}',
        );
      }
    }
    return buffer.toString();
  }

  final path = uri.pathSegments.map(escape).join('/');
  final query = uri.hasQuery ? '?${escape(uri.query)}' : '';
  final fragment = uri.hasFragment ? '#${escape(uri.fragment)}' : '';
  return '${uri.scheme}://${uri.authority}/$path$query$fragment';
}

bool _isHexByte(int byte) =>
    byte >= 0x30 && byte <= 0x39 ||
    byte >= 0x61 && byte <= 0x66 ||
    byte >= 0x41 && byte <= 0x46;

/// AES 型 TVBox 配置还原（2423/2324 前缀，自写实现）：可选
/// "[8位]**"+base64 外层；2423..2324 间为密钥 hex，2324 后密文
/// hex，末尾 26 位 hex 为 IV；密钥/IV 不足 16 字节以 '0' 右补。
/// AES-128-CBC + PKCS7。不是该格式返回 null。
String? decryptAndroidSpider2423(String raw) {
  var text = raw.replaceAll('\n', '');
  final bs = RegExp(r'[A-Za-z0-9]{8}\*\*(.*)').firstMatch(text);
  if (bs != null) {
    try {
      text = utf8.decode(base64Decode(bs.group(1)!.trim()));
    } catch (_) {}
  }
  text = text.trim();
  if (!text.startsWith('2423')) return null;
  final split = text.indexOf('2324');
  if (split < 0) return null;
  final rest = text.substring(split + 4);
  if (rest.length <= 26) return null;
  List<int>? hex(String value) {
    if (value.length.isOdd) return null;
    final out = <int>[];
    for (var i = 0; i < value.length; i += 2) {
      final byte = int.tryParse(value.substring(i, i + 2), radix: 16);
      if (byte == null) return null;
      out.add(byte);
    }
    return out;
  }

  List<int> pad(List<int> value) => value.length >= 16
      ? value.sublist(0, 16)
      : [...value, ...List.filled(16 - value.length, 0x30)];

  final data = hex(rest.substring(0, rest.length - 26));
  final iv = hex(text.substring(text.length - 26));
  final keyHex = text
      .substring(0, split)
      .substring(text.substring(0, split).lastIndexOf('2423') + 4);
  final key = hex(keyHex);
  if (data == null || iv == null || key == null) return null;
  if (data.isEmpty || data.length % 16 != 0) return null;
  final plain = _aes128CbcDecrypt(data, pad(key), pad(iv));
  if (plain == null) return null;
  try {
    return utf8.decode(plain);
  } catch (_) {
    return null;
  }
}

// 纯 Dart AES-128-CBC 解密（无第三方依赖，S 盒由 GF(2^8) 求逆生成）。
List<int>? _aes128CbcDecrypt(List<int> data, List<int> key, List<int> iv) {
  int gfMul(int a, int b) {
    var result = 0;
    while (b != 0) {
      if (b & 1 != 0) result ^= a;
      a = (a << 1) ^ (a & 0x80 != 0 ? 0x11b : 0);
      b >>= 1;
    }
    return result & 0xff;
  }

  int gfInv(int a) {
    if (a == 0) return 0;
    var result = 1;
    for (var i = 0; i < 254; i++) {
      result = gfMul(result, a);
    }
    return result;
  }

  int rotl8(int v, int n) => ((v << n) | (v >> (8 - n))) & 0xff;
  final sbox = List<int>.generate(256, (i) {
    final inv = gfInv(i);
    return (inv ^
            rotl8(inv, 1) ^
            rotl8(inv, 2) ^
            rotl8(inv, 3) ^
            rotl8(inv, 4) ^
            0x63) &
        0xff;
  });
  final invSbox = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    invSbox[sbox[i]] = i;
  }
  // 密钥扩展 44 字。
  final words = List<List<int>>.generate(
    4,
    (i) => key.sublist(i * 4, i * 4 + 4),
  );
  var rcon = 1;
  for (var i = 4; i < 44; i++) {
    var temp = List<int>.from(words[i - 1]);
    if (i % 4 == 0) {
      temp = [
        sbox[temp[1]] ^ rcon,
        sbox[temp[2]],
        sbox[temp[3]],
        sbox[temp[0]],
      ];
      rcon = gfMul(rcon, 2);
    }
    words.add([for (var j = 0; j < 4; j++) words[i - 4][j] ^ temp[j]]);
  }
  List<int> roundKey(int round) => [
    for (var c = 0; c < 4; c++) ...words[round * 4 + c],
  ];
  List<int> decryptBlock(List<int> block) {
    // state 按列主序：state[r + 4c]。
    var state = List<int>.from(block);
    void addRoundKey(int round) {
      final rk = roundKey(round);
      for (var i = 0; i < 16; i++) {
        state[i] ^= rk[i];
      }
    }

    void invShiftRows() {
      final old = List<int>.from(state);
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 4; c++) {
          state[r + 4 * c] = old[r + 4 * ((c - r) % 4)];
        }
      }
    }

    void invSubBytes() {
      for (var i = 0; i < 16; i++) {
        state[i] = invSbox[state[i]];
      }
    }

    void invMixColumns() {
      for (var c = 0; c < 4; c++) {
        final a = state.sublist(c * 4, c * 4 + 4);
        state[c * 4] =
            gfMul(a[0], 14) ^
            gfMul(a[1], 11) ^
            gfMul(a[2], 13) ^
            gfMul(a[3], 9);
        state[c * 4 + 1] =
            gfMul(a[0], 9) ^
            gfMul(a[1], 14) ^
            gfMul(a[2], 11) ^
            gfMul(a[3], 13);
        state[c * 4 + 2] =
            gfMul(a[0], 13) ^
            gfMul(a[1], 9) ^
            gfMul(a[2], 14) ^
            gfMul(a[3], 11);
        state[c * 4 + 3] =
            gfMul(a[0], 11) ^
            gfMul(a[1], 13) ^
            gfMul(a[2], 9) ^
            gfMul(a[3], 14);
      }
    }

    addRoundKey(10);
    for (var round = 9; round >= 1; round--) {
      invShiftRows();
      invSubBytes();
      addRoundKey(round);
      invMixColumns();
    }
    invShiftRows();
    invSubBytes();
    addRoundKey(0);
    return state;
  }

  final plain = <int>[];
  var previous = iv;
  for (var offset = 0; offset < data.length; offset += 16) {
    final block = data.sublist(offset, offset + 16);
    final decrypted = decryptBlock(block);
    plain.addAll([for (var i = 0; i < 16; i++) decrypted[i] ^ previous[i]]);
    previous = block;
  }
  if (plain.isEmpty) return null;
  final padding = plain.last;
  if (padding == 0 || padding > 16 || padding > plain.length) return null;
  for (var i = plain.length - padding; i < plain.length; i++) {
    if (plain[i] != padding) return null;
  }
  return plain.sublist(0, plain.length - padding);
}

/// 站点种类：'java'（csp_*，安卓 jar 引擎）/ 'python'（.py）/
/// ''（非安卓爬虫）。与 Go 核心 catvodSiteKind 对齐。
String androidSpiderKindOf(Map<String, dynamic> raw) {
  final api = '${raw['api'] ?? ''}'.trim();
  if (api.startsWith('csp_')) return 'java';
  final path = api.split('?').first.toLowerCase();
  if (path.endsWith('.py') ||
      ((path.contains('/py/') || path.startsWith('py/')) &&
          path.endsWith('.txt')))
    return 'python';
  return '';
}

/// jar 规格解析（url;md5;hash / url;hash / 纯 url），相对地址按
/// 配置地址补全。与 Go parseCatvodJarSpec 对齐，Dart 刷新路径用。
({String url, String md5}) parseJarSpec(String spec, String configUrl) {
  final parts = spec.split(';');
  if (parts.isEmpty || parts.first.trim().isEmpty) return (url: '', md5: '');
  var url = parts.first.trim();
  if (!url.contains('://')) {
    final localPath = androidSpiderLocalPath(configUrl);
    final base = localPath != null
        ? Uri.file(localPath)
        : Uri.tryParse(configUrl);
    if (base != null) {
      final resolved = base.resolve(url);
      url = resolved.scheme == 'file'
          ? resolved.toFilePath()
          : resolved.toString();
    }
  }
  var md5Value = '';
  for (final part in parts.skip(1)) {
    final value = part.trim().toLowerCase();
    if (RegExp(r'^[0-9a-f]{32}$').hasMatch(value)) md5Value = value;
  }
  return (url: url, md5: md5Value);
}

/// 是否安卓爬虫站点（导入分流用，与平台无关）。
bool isAndroidSpiderSite(Map<String, dynamic> raw) =>
    androidSpiderKindOf(raw).isNotEmpty;

/// 站点 id：与 Go catvodModuleID 同规则（catvod-<key 归一>，≤32），
/// 保证同一站点 JS/Python 形态切换时 id 不变、记录可延续。
/// 非 ASCII key（摸鱼等配置大量中文 key）归一后全是 '-'，旧规则
/// 全部撞成 catvod-site：批量并发 prepare 共用同一 token 互相覆盖，
/// install 消费后其余报「安装已过期」，且装上的也只剩最后一个。
/// 故归一有损（非 ASCII / 超长截断 / 归一为空）时追加原 key 的
/// FNV-1a 哈希后缀区分；纯 ASCII 且不超长的 key 保持旧 id 不变。
String androidSpiderSiteId(String siteKey) {
  if (siteKey.isEmpty) return 'catvod-site';
  final buffer = StringBuffer('catvod-');
  var lossy = false;
  for (final rune in siteKey.toLowerCase().runes) {
    final keep =
        (rune >= 0x61 && rune <= 0x7a) ||
        (rune >= 0x30 && rune <= 0x39) ||
        rune == 0x5f ||
        rune == 0x2d;
    if (rune > 0x7f) lossy = true;
    buffer.write(keep ? String.fromCharCode(rune) : '-');
  }
  var id = buffer.toString().replaceAll(RegExp(r'^-+|-+$'), '');
  if (id.length > 32) lossy = true;
  if (!lossy && id != 'catvod') return id;
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(siteKey)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  var base = id == 'catvod' ? 'catvod-site' : id;
  if (base.length > 23) {
    base = base.substring(0, 23).replaceAll(RegExp(r'-+$'), '');
  }
  return '$base-${hash.toRadixString(16).padLeft(8, '0')}';
}

/// ext 透传形态：字符串原样、对象/数组序列化、缺失为空串。
/// FongMi init(extend) 永远收到字符串，与 Go shim 对齐。
String spiderExtText(Object? ext) {
  if (ext == null) return '';
  if (ext is String) return ext;
  return jsonEncode(ext);
}

/// ext 是否明确的相对路径（./ ../ / 开头，或无特殊字符的
/// .json/.txt/.xml/.php 文件路径）。ext 多数是加密串/token/域名/
/// JSON 文本，必须原样透传给爬虫 init；只有相对路径才按配置
/// 地址补全，与 Go resolveCatvodExt 对齐。
bool isRelativeSpiderExtPath(String ext) {
  final text = ext.trim();
  if (text.isEmpty || text.contains('://')) return false;
  if (text.startsWith('./') || text.startsWith('../') || text.startsWith('/')) {
    return true;
  }
  if (RegExp(r'''[\s+=&;:@#" '<>\\{}\[\](),|^`]''').hasMatch(text)) {
    return false;
  }
  final path = text.split('?').first.toLowerCase();
  for (final suffix in const ['.json', '.txt', '.xml', '.php']) {
    if (path.endsWith(suffix) && path.length > suffix.length) return true;
  }
  return false;
}

/// 本地文件地址（file:// 或本机路径）转文件系统路径；非本地返回 null。
/// 本地影视配置的相对 api/ext 以配置文件所在目录为基准解析后，
/// Python 脚本地址是 file://，下载环节直接读本机文件。
String? androidSpiderLocalPath(String address) {
  final text = address.trim();
  if (text.startsWith('file://')) {
    final uri = Uri.tryParse(text);
    if (uri == null || uri.path.isEmpty) return null;
    try {
      return uri.toFilePath();
    } catch (_) {
      return null;
    }
  }
  if (text.startsWith('/') ||
      text.startsWith('./') ||
      text.startsWith('../') ||
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text)) {
    return text;
  }
  return null;
}

/// ext 对象/数组里明确的相对路径字符串（./ ../ / 开头）按配置
/// 基准解析，与 Go resolveCatvodExt 对齐；其余字符串不动。
Object? resolveSpiderExtRelative(Object? ext, Uri base) {
  if (ext is String) {
    final text = ext.trim();
    if (text.startsWith('./') ||
        text.startsWith('../') ||
        (text.startsWith('/') && !text.startsWith('//'))) {
      final resolved = base.resolve(text);
      // 本地基准给爬虫文件系统绝对路径，可直接 open。
      return resolved.scheme == 'file'
          ? resolved.toFilePath()
          : resolved.toString();
    }
    return ext;
  }
  if (ext is Map) {
    return {
      for (final entry in ext.entries)
        entry.key: resolveSpiderExtRelative(entry.value, base),
    };
  }
  if (ext is List) {
    return [for (final item in ext) resolveSpiderExtRelative(item, base)];
  }
  return ext;
}

/// 分类 id 里的筛选编码解码：基础分类~f~base64url(JSON)。
/// 与 explore_feed 编码、catvod_shim catalogPage 解码对齐。
({String tid, Map<String, String> extend}) decodeSpiderCategory(
  String category,
) {
  final at = category.indexOf('~f~');
  if (at < 0) return (tid: category, extend: const {});
  var encoded = category.substring(at + 3);
  encoded = encoded.padRight(
    encoded.length + (4 - encoded.length % 4) % 4,
    '=',
  );
  try {
    final decoded = jsonDecode(utf8.decode(base64Url.decode(encoded)));
    if (decoded is Map) {
      return (
        tid: category.substring(0, at),
        extend: {
          for (final entry in decoded.entries)
            '${entry.key}': '${entry.value ?? ''}',
        },
      );
    }
  } catch (_) {}
  return (tid: category.substring(0, at), extend: const {});
}

String _text(Object? value) => value == null ? '' : '$value';

String _stripHtml(String text) =>
    text.replaceAll(RegExp(r'<[^>]*>'), '').trim();

/// vod → Drama，仿 catvod_shim.js __cvDrama：
/// id 为 `<source>:<vod_id>`，字段逐项对应。
Drama spiderDrama(String source, Map<String, dynamic> vod) {
  final sourceId = _text(vod['vod_id']);
  return Drama(
    id: '$source:$sourceId',
    source: source,
    sourceId: sourceId,
    title: _stripHtml(_text(vod['vod_name'])),
    cover: _text(vod['vod_pic']),
    badge: _text(vod['vod_remarks']),
    category: _text(vod['vod_class']).isNotEmpty
        ? _text(vod['vod_class'])
        : _text(vod['type_name']),
    description: _stripHtml(_text(vod['vod_content'])),
    score: _text(vod['vod_score']),
    onlineDate: _text(vod['vod_year']),
    episodes: intValue(vod['vod_total']),
  );
}

/// 爬虫分页结果 → CatalogPage，仿 catvod_shim.js __cvPageResult：
/// 过滤无 id/无标题项；pagecount>0 按页码判 hasMore，
/// 否则按本页条数是否达到 limit（缺省 20）。
CatalogPage spiderPageResult(
  String source,
  Map<String, dynamic> result,
  int pg,
) {
  final list = result['list'] is List ? result['list'] as List : const [];
  final items = [
    for (final row in list)
      if (row is Map) spiderDrama(source, Map<String, dynamic>.from(row)),
  ].where((item) => item.sourceId.isNotEmpty && item.title.isNotEmpty).toList();
  final current = intValue(result['page']) > 0 ? intValue(result['page']) : pg;
  final pageCount = intValue(result['pagecount']);
  final limit = intValue(result['limit']) > 0 ? intValue(result['limit']) : 20;
  return CatalogPage(
    items,
    hasMore: pageCount > 0 ? current < pageCount : list.length >= limit,
    page: current,
    fresh: true,
  );
}

/// homeContent 结果 → 分类列表（含筛选组），仿 shim categories：
/// class[] 的 type_id/type_name + filters[type_id] 的 key/name/value[{n,v}]。
List<CatalogCategory> spiderCategories(Map<String, dynamic> result) {
  final classes = result['class'] is List ? result['class'] as List : const [];
  final allFilters = result['filters'] is Map
      ? Map<String, dynamic>.from(result['filters'] as Map)
      : const <String, dynamic>{};
  final categories = <CatalogCategory>[];
  for (final row in classes) {
    if (row is! Map) continue;
    final item = Map<String, dynamic>.from(row);
    final id = _text(item['type_id']);
    final name = _text(item['type_name']);
    if (id.isEmpty || name.isEmpty) continue;
    final groups = allFilters[id] is List ? allFilters[id] as List : const [];
    final filters = <CategoryFilter>[];
    for (final groupRow in groups) {
      if (groupRow is! Map) continue;
      final group = Map<String, dynamic>.from(groupRow);
      final values = <CategoryFilterValue>[];
      // value 形态异常（Map/字符串）时跳过该筛选组，不整站抛错。
      final rawValues = group['value'];
      for (final valueRow in rawValues is List ? rawValues : const []) {
        if (valueRow is! Map) continue;
        final value = Map<String, dynamic>.from(valueRow);
        final valueName = _text(value['n']);
        if (valueName.isEmpty) continue;
        values.add(CategoryFilterValue(valueName, _text(value['v'])));
      }
      final key = _text(group['key']);
      if (key.isEmpty || values.isEmpty) continue;
      filters.add(CategoryFilter(key, _text(group['name']), values));
    }
    categories.add(CatalogCategory(id, name, filters: filters));
  }
  return categories;
}

/// detailContent 结果 → DramaDetail（多线路 PlayLine），仿 shim detail：
/// vod_play_from/vod_play_url 按 $$$ 分线路、# 分集、$ 分标题与播放 id，
/// 播放 id 以 JSON {flag,id} 存进 Episode.raw['videoUrl']，resolve 时取出。
DramaDetail spiderDetail(
  String source,
  String sourceId,
  Map<String, dynamic> result,
) {
  final list = result['list'] is List ? result['list'] as List : const [];
  if (list.isEmpty || list.first is! Map) {
    final message = _text(result['msg']);
    throw AndroidSpiderFailure(message.isEmpty ? tr('站源未返回详情') : message);
  }
  final vod = Map<String, dynamic>.from(list.first as Map);
  var drama = spiderDrama(source, vod);
  if (drama.sourceId.isEmpty) {
    drama = Drama(
      id: '$source:$sourceId',
      source: source,
      sourceId: sourceId,
      title: drama.title,
      cover: drama.cover,
      badge: drama.badge,
      category: drama.category,
      description: drama.description,
      score: drama.score,
      onlineDate: drama.onlineDate,
      episodes: drama.episodes,
    );
  }
  final flags = _text(vod['vod_play_from']).split(r'$$$');
  final rawLines = _text(vod['vod_play_url']).split(r'$$$');
  final lines = <PlayLine>[];
  for (var i = 0; i < rawLines.length; i++) {
    if (rawLines[i].trim().isEmpty) continue;
    final flag = i < flags.length ? flags[i].trim() : '';
    final parts = rawLines[i]
        .split('#')
        .where((part) => part.trim().isNotEmpty)
        .toList();
    final episodes = <Episode>[];
    for (var index = 0; index < parts.length; index++) {
      final part = parts[index];
      final at = part.indexOf(r'$');
      final title = at < 0
          ? tr('第{0}集', [index + 1])
          : part.substring(0, at).trim();
      final playId = at < 0 ? part.trim() : part.substring(at + 1).trim();
      episodes.add(
        Episode({
          'id': '$source:${drama.sourceId}:$flag|$playId',
          'title': title.isEmpty ? tr('第{0}集', [index + 1]) : title,
          'videoUrl': jsonEncode({'flag': flag, 'id': playId}),
          'currentEpisode': index + 1,
        }, index + 1),
      );
    }
    if (episodes.isEmpty) continue;
    lines.add(
      PlayLine(
        id: flag.isEmpty ? 'line-${lines.length + 1}' : flag,
        name: flag.isEmpty ? tr('线路{0}', [lines.length + 1]) : flag,
        episodes: episodes,
      ),
    );
  }
  final episodes = lines.isEmpty ? const <Episode>[] : lines.first.episodes;
  drama = Drama(
    id: drama.id,
    source: drama.source,
    sourceId: drama.sourceId,
    title: drama.title,
    cover: drama.cover,
    badge: drama.badge,
    category: drama.category,
    description: drama.description,
    score: drama.score,
    onlineDate: drama.onlineDate,
    episodes: episodes.length,
  );
  return DramaDetail(
    drama,
    episodes,
    playLines: lines.length > 1 ? lines : const [],
    lineId: lines.isEmpty ? '' : lines.first.id,
  );
}

/// 是否指向不存在的旧本地代理（无端口回环 /proxy）。
/// Python/JS 爬虫经 getProxyUrl/proxyUrl 起随机端口真代理，
/// Java jar 引擎在 9978 起本地代理服务（FongMi 约定端口），
/// 带端口的回环 /proxy 都是活服务，放行播放/封面；
/// 只有无端口（默认 80，无服务）才是死地址，明确报错降级。
bool isRemovedLocalProxyAddress(String address) {
  final uri = Uri.tryParse(address.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  return (host == '127.0.0.1' || host == 'localhost') &&
      (uri.path == '/proxy' || uri.path.startsWith('/proxy/')) &&
      !uri.hasPort;
}

/// playerContent 结果拆解：播放地址 + header + 是否需网页嗅探。
/// parse=1 且非直链时 address 是播放网页，需嗅探出直链（见 web_sniff）；
/// url 可能是 {values,position} 形态；header 透传
/// （Referer/Cookie/User-Agent/Origin 及其余键）。
({String address, Map<String, String> headers, bool needsSniff})
spiderPlaybackTarget(Map<String, dynamic> result) {
  var url = result['url'];
  if (url is Map) {
    final values = url['values'] is List ? url['values'] as List : const [];
    final position = intValue(url['position']);
    final chosen = values.isEmpty
        ? null
        : values[position >= 0 && position < values.length ? position : 0];
    url = chosen is Map ? (chosen['v'] ?? chosen['url'] ?? '') : '';
  }
  final address = _text(url);
  if (address.isEmpty) {
    final message = _text(result['msg']);
    throw AndroidSpiderFailure(message.isEmpty ? tr('站源未返回播放地址') : message);
  }
  if (isRemovedLocalProxyAddress(address)) {
    // 脚本硬编码旧本地代理地址（不经 getProxyUrl 降级）：
    // 明确报错，不拿指向不存在服务的地址去播。
    throw AndroidSpiderFailure(tr('该站点播放地址依赖旧本地代理，暂不支持'));
  }
  final headers = <String, String>{};
  // header/headers 对象与 "Key: Value" 多行文本都全量透传
  // （Authorization/自定义 token 不丢，与 Go 核心同一口径）。
  for (final raw in [result['header'], result['headers']]) {
    if (raw is Map) {
      for (final entry in raw.entries) {
        final value = _text(entry.value);
        if (value.isNotEmpty) headers['${entry.key}'] = value;
      }
    } else if (raw is String) {
      for (final line in raw.split(RegExp(r'\r?\n'))) {
        final at = line.indexOf(':');
        if (at > 0) {
          final value = line.substring(at + 1).trim();
          if (value.isNotEmpty) headers[line.substring(0, at).trim()] = value;
        }
      }
    }
  }
  return (
    address: address,
    headers: headers,
    // .ts 直链不嗅探（嗅探命中判定排除分片，但站源明确给的 ts 是直链）。
    needsSniff:
        intValue(result['parse']) == 1 &&
        !isSniffMediaUrl(address) &&
        !RegExp(r'\.ts(\?|$)', caseSensitive: false).hasMatch(address),
  );
}

/// playerContent 结果 → PlaybackPlan（直链形态；需嗅探时报错，
/// 嗅探在 AndroidSpiderService.resolve 里异步完成）。
PlaybackPlan spiderPlayback(Map<String, dynamic> result) {
  final target = spiderPlaybackTarget(result);
  if (target.needsSniff) {
    throw AndroidSpiderFailure(tr('网页嗅探未找到播放地址，请重试或换线路'));
  }
  return PlaybackPlan(url: target.address, headers: target.headers);
}

/// 一个已装（或暂存待确认）的安卓 Python 爬虫站点记录，持久化到
/// support/android-spiders.json，脚本文件在 support/android-spiders/。
class AndroidSpiderSite {
  const AndroidSpiderSite({
    required this.id,
    required this.siteKey,
    required this.name,
    required this.kind,
    required this.api,
    this.ext,
    this.searchable = 1,
    this.quickSearch = 0,
    this.filterable = 1,
    this.playUrl = '',
    this.categories = const [],
    this.scriptPath = '',
    this.configUrl = '',
    this.updatedAt = '',
    this.failure = '',
    this.jarUrl = '',
    this.jarMd5 = '',
  });

  /// 站源 id（catvod-<key>），与 Go 模块 id 同规则。
  final String id;
  final String siteKey;
  final String name;

  /// 'python'（.py）或 'java'（csp_ jar）。
  final String kind;

  /// .py 地址，或 csp_类名（java）。
  final String api;
  final Object? ext;
  final int searchable;
  final int quickSearch;
  final int filterable;
  final String playUrl;
  final List<String> categories;

  /// 已下载的 .py / .jar 本地绝对路径。
  final String scriptPath;

  /// java 站点的 jar 下载地址与配置声明的 md5（刷新/自愈用）。
  final String jarUrl;
  final String jarMd5;
  final String configUrl;
  final String updatedAt;

  /// 校验失败原因（空=正常，保留字段兼容旧记录）。
  final String failure;

  String get runtime =>
      kind == 'java' ? androidSpiderJavaRuntime : androidSpiderPythonRuntime;

  SourceSite get site => SourceSite(
    id,
    name,
    [
      kind == 'java'
          ? tr('FongMi Java 爬虫 · {0}', [api])
          : tr('FongMi Python 爬虫 · {0}', [api]),
      if (failure.isNotEmpty) tr('校验失败：{0}', [failure]),
    ].join(' · '),
    group: 'catvod-android',
    groupLabel: tr('爬虫站源'),
    pagedSearch: searchable != 0,
    quickSearch: quickSearch != 0,
    recommends: true,
    vipPrompt: false,
  );

  SourceModule module({bool installed = true, String token = ''}) =>
      SourceModule(
        id: id,
        name: name,
        version: '1.0.0',
        description: [
          kind == 'java'
              ? tr('FongMi Java 爬虫（安卓 jar 通道）。第三方代码可访问网络与本机文件，仅装信任来源。')
              : tr('FongMi Python 爬虫（安卓 Python 通道）。第三方代码可访问网络与本机文件，仅装信任来源。'),
          if (failure.isNotEmpty) tr('校验失败：{0}', [failure]),
        ].join(' '),
        error: failure,
        capabilities: [if (searchable != 0) 'search', 'recommendations'],
        installed: installed,
        previous: installed ? '1.0.0' : '',
        token: token,
        runtime: runtime,
        configUrl: configUrl,
      );

  AndroidSpiderSite copyWith({
    String? name,
    Object? ext,
    int? searchable,
    int? quickSearch,
    int? filterable,
    String? playUrl,
    List<String>? categories,
    String? scriptPath,
    String? configUrl,
    String? api,
    String? updatedAt,
    String? failure,
    String? jarUrl,
    String? jarMd5,
  }) => AndroidSpiderSite(
    id: id,
    siteKey: siteKey,
    name: name ?? this.name,
    kind: kind,
    api: api ?? this.api,
    ext: ext ?? this.ext,
    searchable: searchable ?? this.searchable,
    quickSearch: quickSearch ?? this.quickSearch,
    filterable: filterable ?? this.filterable,
    playUrl: playUrl ?? this.playUrl,
    categories: categories ?? this.categories,
    scriptPath: scriptPath ?? this.scriptPath,
    configUrl: configUrl ?? this.configUrl,
    updatedAt: updatedAt ?? this.updatedAt,
    failure: failure ?? this.failure,
    jarUrl: jarUrl ?? this.jarUrl,
    jarMd5: jarMd5 ?? this.jarMd5,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'siteKey': siteKey,
    'name': name,
    'kind': kind,
    'api': api,
    'ext': ext,
    'searchable': searchable,
    'quickSearch': quickSearch,
    'filterable': filterable,
    'playUrl': playUrl,
    'categories': categories,
    'scriptPath': scriptPath,
    'configUrl': configUrl,
    'updatedAt': updatedAt,
    'failure': failure,
    'jarUrl': jarUrl,
    'jarMd5': jarMd5,
  };

  factory AndroidSpiderSite.fromJson(Map<String, dynamic> json) =>
      AndroidSpiderSite(
        id: _text(json['id']),
        siteKey: _text(json['siteKey']),
        name: _text(json['name']),
        kind: _text(json['kind']),
        api: _text(json['api']),
        ext: json['ext'],
        searchable: intValue(json['searchable']),
        quickSearch: intValue(json['quickSearch']),
        filterable: intValue(json['filterable']),
        playUrl: _text(json['playUrl']),
        categories: (json['categories'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        scriptPath: _text(json['scriptPath']),
        configUrl: _text(json['configUrl']),
        updatedAt: _text(json['updatedAt']),
        failure: _text(json['failure']),
        jarUrl: _text(json['jarUrl']),
        jarMd5: _text(json['jarMd5']),
      );
}

class AndroidSpiderService {
  AndroidSpiderService({
    MethodChannel? channel,
    bool? android,
    bool? desktop,
    bool? appleMobile,
    DesktopPythonSpiderHost? desktopHost,
    PythonEngineBorrowClient? borrowClient,
    SecretVault? secretVault,
    Future<List<int>> Function(String url, int maxBytes)? downloader,
    Future<String?> Function(String url, Map<String, String> headers)? sniffer,
  }) : _channel = channel ?? const MethodChannel(androidSpiderChannelName),
       _android = android ?? Platform.isAndroid,
       _desktop = desktop ?? isDesktopPlatform,
       _appleMobile = appleMobile ?? isAppleMobilePlatform,
       _desktopHost = desktopHost,
       _borrowClient = borrowClient,
       _secretVault = secretVault ?? const SystemSecretVault(),
       _downloader = downloader,
       _sniffer = sniffer;

  final MethodChannel _channel;
  final bool _android;
  final bool _desktop;
  final bool _appleMobile;
  DesktopPythonSpiderHost? _desktopHost;
  PythonEngineBorrowClient? _borrowClient;
  final SecretVault _secretVault;
  String? _supportDirectory;

  /// 借力长 token 在凭据库的键（客户端配对所得 / 服务端已发清单）。
  static const _borrowTokenVaultKey = 'python-borrow-long-token';
  static const _engineTokensVaultKey = 'python-engine-issued-tokens';

  String _borrowCode = '';
  var _borrowRestored = false;

  /// iOS/iPad 借力配对短码设置后注入客户端。短码只用于首次配对
  /// 换长 token（存凭据库）；启动恢复时若凭据库已有长 token 直接
  /// 用，运行中改填新短码则作废旧长 token、重新配对；清空短码
  /// 同时删长 token。凭据库不可用（Linux 无 Secret Service 等）
  /// 时长 token 只留内存，重启后用短码自动重新配对。
  set borrowToken(String token) {
    final code = token.trim();
    final changed = _borrowRestored && code != _borrowCode;
    _borrowRestored = true;
    _borrowCode = code;
    if (code.isEmpty) {
      _borrowClient = null;
      unawaited(_vaultDelete(_borrowTokenVaultKey));
      return;
    }
    unawaited(() async {
      var longToken = '';
      if (changed) {
        await _vaultDelete(_borrowTokenVaultKey);
      } else {
        longToken = await _vaultRead(_borrowTokenVaultKey) ?? '';
      }
      // 异步期间用户又改了码，以最新一次为准。
      if (_borrowCode != code) return;
      _borrowClient = PythonEngineBorrowClient(
        pairingCode: code,
        longToken: longToken,
        onPaired: (issued) =>
            unawaited(_vaultWrite(_borrowTokenVaultKey, issued)),
      );
    }());
  }

  Future<String?> _vaultRead(String key) async {
    try {
      return await _secretVault.read(key).timeout(const Duration(seconds: 5));
    } catch (_) {
      return null;
    }
  }

  Future<void> _vaultWrite(String key, String value) async {
    try {
      await _secretVault.write(key, value).timeout(const Duration(seconds: 5));
    } catch (_) {
      // 凭据库不可用：长 token 只留内存，不明文落 settings。
    }
  }

  Future<void> _vaultDelete(String key) async {
    try {
      await _secretVault.delete(key).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  // --- 借力引擎服务端（安卓/PC 供 iOS/iPad 同网借力） ---

  PythonEngineServer? _engineServer;
  String _engineToken = '';
  var _engineDevices = <PythonEnginePairedDevice>[];
  var _enginePairingFrozen = false;
  DateTime? _enginePairingOpenUntil;
  Timer? _enginePairingTimer;
  final _engineRecentCalls = <PythonEngineCallRecord>[];

  /// 最近调用记录回调（设置页持久化展示，机主自查）。
  void Function(PythonEngineCallRecord record)? onEngineCall;

  /// 配对冻结/窗口截止变化回调（落本机设置，重启恢复剩余）。
  void Function(bool frozen, DateTime? openUntil)? onEnginePairingFrozenChanged;

  /// 本机能否作借力引擎：安卓走 Chaquopy 通道、PC 走子进程宿主；
  /// iOS/iPad 无 Python 运行时，只能作借力客户端。
  bool get canServeEngine => _android || _desktop;
  bool get engineRunning => _engineServer != null;
  String get engineToken => _engineToken;
  int? get enginePort => _engineServer?.port;
  List<String> get engineAddresses => _engineServer?.addresses ?? const [];

  /// 已配对设备数（已发长 token 数，不暴露 token 本身）。
  int get enginePairedCount => _engineDevices.length;

  /// 已配对设备列表（最新配对在前，设置页逐台撤销用）。
  List<PythonEnginePairedDevice> get enginePairedDevices =>
      List.unmodifiable(_engineDevices);

  /// 短码是否冻结（解冻窗口到期自动冻结，手动解冻再配）。
  bool get enginePairingFrozen {
    final server = _engineServer;
    if (server != null) return server.pairingFrozen;
    if (!_enginePairingFrozen &&
        _enginePairingOpenUntil != null &&
        !_enginePairingOpenUntil!.isAfter(DateTime.now())) {
      _enginePairingFrozen = true;
      _enginePairingOpenUntil = null;
    }
    return _enginePairingFrozen;
  }

  /// 配对窗口截止时间；冻结时为 null，设置页显示剩余时间。
  DateTime? get enginePairingOpenUntil => enginePairingFrozen
      ? null
      : _engineServer?.pairingOpenUntil ?? _enginePairingOpenUntil;

  /// 引擎未运行时也把已配对清单从凭据库读出来供设置页展示/撤销。
  Future<void> loadEnginePairedDevices(String code) async {
    if (_engineServer != null || code.trim().isEmpty) return;
    if (_engineToken == code.trim() && _engineDevices.isNotEmpty) return;
    _engineToken = code.trim();
    await _loadEngineIssuedTokens(code.trim());
  }

  /// 手动冻结/解冻短码：解冻开启 5 分钟窗口，窗口内可多次
  /// 配对，到期自动冻结。引擎未运行时本机计时，下次启动按
  /// 剩余截止恢复；[openUntil] 给定则按该截止恢复（不重置）。
  void setEnginePairingFrozen(bool frozen, {DateTime? openUntil}) {
    final server = _engineServer;
    if (server != null) {
      server.setPairingFrozen(frozen, openUntil: openUntil);
      return;
    }
    _enginePairingTimer?.cancel();
    _enginePairingTimer = null;
    _enginePairingFrozen = frozen;
    _enginePairingOpenUntil = frozen
        ? null
        : openUntil ?? DateTime.now().add(pythonEnginePairingWindow);
    if (!frozen) {
      final delay = _enginePairingOpenUntil!.difference(DateTime.now());
      if (delay <= Duration.zero) {
        _enginePairingFrozen = true;
        _enginePairingOpenUntil = null;
      } else {
        _enginePairingTimer = Timer(delay, () {
          _enginePairingFrozen = true;
          _enginePairingOpenUntil = null;
          onEnginePairingFrozenChanged?.call(true, null);
        });
      }
    }
    onEnginePairingFrozenChanged?.call(
      _enginePairingFrozen,
      _enginePairingOpenUntil,
    );
  }

  /// 单独撤销一台已配对设备，立即失效并落盘；撤销成功连带
  /// 冻结短码，防被撤销设备拿短码自动重配绕回（引擎运行时
  /// 由服务端 revokeDevice 冻结并经回调落盘，未运行时这里补）。
  Future<bool> revokeEngineDevice(String id) async {
    final server = _engineServer;
    if (server != null) return server.revokeDevice(id);
    final before = _engineDevices.length;
    _engineDevices = [
      for (final device in _engineDevices)
        if (device.id != id) device,
    ];
    if (_engineDevices.length == before) return false;
    await _persistEngineIssuedTokens();
    _enginePairingTimer?.cancel();
    _enginePairingTimer = null;
    _enginePairingFrozen = true;
    _enginePairingOpenUntil = null;
    onEnginePairingFrozenChanged?.call(true, null);
    return true;
  }

  /// 本次运行最近借力调用（最新在前，最多 20 条）。
  List<PythonEngineCallRecord> get engineRecentCalls =>
      List.unmodifiable(_engineRecentCalls);

  /// 开关借力引擎。开启时 token 为空自动生成 6 位配对短码；
  /// 重复开启且短码不变时不重启。短码只用于首次配对换长 token，
  /// 已发长 token 清单存凭据库，重启/开关后已配对设备不用重填；
  /// 换短码即撤销全部已发长 token，旧设备必须用新码重新配对。
  /// [pairingFrozen]/[pairingOpenUntil] 为本机保存的冻结状态与
  /// 窗口截止；换码时传 false 解冻（新开一个窗口）。
  /// 返回当前配对短码（关闭时返回原码）。
  Future<String> setEngineEnabled(
    bool enabled, {
    String token = '',
    bool? pairingFrozen,
    DateTime? pairingOpenUntil,
  }) async {
    if (pairingFrozen != null) {
      _enginePairingFrozen = pairingFrozen;
      _enginePairingOpenUntil = pairingFrozen ? null : pairingOpenUntil;
    }
    if (!enabled) {
      await _engineServer?.close();
      _engineServer = null;
      return _engineToken;
    }
    if (!canServeEngine) {
      throw AndroidSpiderFailure(tr('本机没有 Python 运行时，不能作借力引擎'));
    }
    final code = token.trim().isEmpty ? newPythonEngineToken() : token.trim();
    if (_engineServer != null && code == _engineToken) {
      if (pairingFrozen != null) {
        // 同码重复开启不重置窗口剩余：按保存的截止恢复。
        _engineServer!.setPairingFrozen(
          pairingFrozen,
          openUntil: pairingFrozen
              ? null
              : pairingOpenUntil ?? _engineServer!.pairingOpenUntil,
        );
      }
      return code;
    }
    await _engineServer?.close();
    _engineServer = null;
    await _loadEngineIssuedTokens(code);
    if (pairingFrozen == null) {
      // 升级迁移/首次启动未保存过冻结状态：已有已配对设备就
      // 默认冻结短码，没有设备才开放首次配对。
      _enginePairingFrozen = _engineDevices.isNotEmpty;
      _enginePairingOpenUntil = null;
      onEnginePairingFrozenChanged?.call(_enginePairingFrozen, null);
    }
    // 先记当前短码：配对回调落盘清单时要绑这个码。
    _engineToken = code;
    try {
      _engineServer = await PythonEngineServer.start(
        pairingCode: code,
        issuedDevices: _engineDevices,
        pairingFrozen: _enginePairingFrozen,
        pairingOpenUntil: _enginePairingOpenUntil,
        onDevicesChanged: (devices) {
          _engineDevices = devices;
          unawaited(_persistEngineIssuedTokens());
        },
        onPairingFrozenChanged: (frozen, openUntil) {
          _enginePairingFrozen = frozen;
          _enginePairingOpenUntil = openUntil;
          _enginePairingTimer?.cancel();
          _enginePairingTimer = null;
          onEnginePairingFrozenChanged?.call(frozen, openUntil);
        },
        onCall: _recordEngineCall,
        executor: _executeEngineCall,
        scriptResolver: _resolveEngineScript,
      );
    } on PythonSpiderHostFailure catch (failure) {
      throw AndroidSpiderFailure(failure.message);
    } catch (_) {
      throw AndroidSpiderFailure(tr('借力引擎启动失败，请检查局域网后重试'));
    }
    return code;
  }

  /// 从凭据库恢复已配对设备；清单绑定的短码与当前不一致
  /// （机主换过码）时整表撤销。凭据库不可用时只留内存清单，
  /// 重启后已配对设备需机主解冻后用短码重新配对。
  Future<void> _loadEngineIssuedTokens(String code) async {
    _engineDevices = [];
    final raw = await _vaultRead(_engineTokensVaultKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['code'] == code) {
          final devices = decoded['devices'];
          if (devices is List) {
            _engineDevices = [
              for (final item in devices)
                if (PythonEnginePairedDevice.fromJson(item) case final d?) d,
            ];
          } else {
            // 旧清单只有 token 数组：迁移成设备记录（无名称/时间，
            // 设置页按来源未知展示），仍可逐台撤销。
            final tokens = decoded['tokens'];
            if (tokens is List) {
              _engineDevices = [
                for (final token in tokens.whereType<String>())
                  if (PythonEnginePairedDevice.fromJson({'token': token})
                      case final d?)
                    d,
              ];
            }
          }
          _engineDevices.sort((a, b) => b.pairedAt.compareTo(a.pairedAt));
          return;
        }
      } catch (_) {}
    }
    // 首次启用或换码：旧清单作废，按当前短码重写。
    await _persistEngineIssuedTokens(code: code);
  }

  Future<void> _persistEngineIssuedTokens({String? code}) => _vaultWrite(
    _engineTokensVaultKey,
    jsonEncode({
      'code': code ?? _engineToken,
      'devices': [for (final device in _engineDevices) device.toJson()],
    }),
  );

  void _recordEngineCall(String siteKey, String remote, bool ok) {
    final record = PythonEngineCallRecord(
      module: _pythonSiteByKey(siteKey)?.name ?? siteKey,
      siteKey: siteKey,
      at: DateTime.now(),
      remote: remote,
      ok: ok,
    );
    _engineRecentCalls.insert(0, record);
    if (_engineRecentCalls.length > 20) {
      _engineRecentCalls.removeRange(20, _engineRecentCalls.length);
    }
    onEngineCall?.call(record);
  }

  /// 只按 siteKey 映射本机已装 Python 站点，不按路径拼文件名、
  /// 不接受请求方给的任何路径/脚本；未装返回 null（服务端回 404）。
  AndroidSpiderSite? _pythonSiteByKey(String siteKey) => _sites
      .where((site) => site.kind == 'python' && site.siteKey == siteKey)
      .firstOrNull;

  Future<String?> _resolveEngineScript(String siteKey) async {
    final site = _pythonSiteByKey(siteKey);
    if (site == null) return null;
    final healed = await _healSiteFile(site);
    final script = await File(healed.scriptPath).readAsString();
    return script.isEmpty ? null : script;
  }

  /// 借力执行：脚本/ext 一律用本机已装站点的记录，请求方只决定
  /// 调哪个已装模块的哪个入口；validate 只校验不返回内容。
  Future<String> _executeEngineCall({
    required String op,
    required String script,
    required String ext,
    required String method,
    required List<Object?> args,
    required String siteKey,
  }) async {
    final site = _pythonSiteByKey(siteKey);
    if (site == null) {
      throw AndroidSpiderFailure(tr('本机未安装该 Python 模块'));
    }
    if (op == 'validate') {
      await _validate(site);
      return '';
    }
    if (op != 'call') {
      throw AndroidSpiderFailure(tr('借力引擎不支持该操作'));
    }
    return jsonEncode(await _call(site, method, args));
  }

  DesktopPythonSpiderHost get _host => _desktopHost ??= DesktopPythonSpiderHost(
    supportDirectory: _supportDirectory,
  );
  final Future<List<int>> Function(String url, int maxBytes)? _downloader;
  final Future<String?> Function(String url, Map<String, String> headers)?
  _sniffer;

  File? _file;
  Directory? _directory;
  List<AndroidSpiderSite> _sites = const [];

  /// prepare 暂存待确认安装的站点，install(token) 后落盘。
  final _pending = <String, AndroidSpiderSite>{};

  /// token 序号：同一站点被并发 prepare 两次（配置里 key 重复等）
  /// 时 token 也必须唯一，否则后者覆盖前者、前者 install 时
  /// 暂存已被消费，误报「安装已过期」。
  var _pendingSeq = 0;

  /// install 串行锁：并发批量安装时 _sites/_save(.tmp 同名)/_pruneFiles
  /// 不能交错，否则落盘互相覆盖。
  Future<void> _installChain = Future.value();

  bool get isAndroid => _android;
  List<AndroidSpiderSite> get installed => List.unmodifiable(_sites);
  List<SourceSite> get sites => [for (final site in _sites) site.site];
  List<SourceModule> get modules => [for (final site in _sites) site.module()];
  bool isAndroidSource(String source) =>
      _sites.any((site) => site.id == source);

  AndroidSpiderSite siteForSource(String source) {
    final site = _sites.where((item) => item.id == source).firstOrNull;
    if (site == null) {
      throw AndroidSpiderFailure(tr('爬虫站源不存在或已被卸载'));
    }
    return site;
  }

  Future<void> load(Directory supportDirectory) async {
    _supportDirectory = supportDirectory.path;
    _file = File('${supportDirectory.path}/android-spiders.json');
    _directory = Directory('${supportDirectory.path}/android-spiders');
    try {
      final file = _file!;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      final rows = decoded is Map ? decoded['sites'] : decoded;
      final loaded = [
        for (final row in rows as List? ?? const [])
          if (row is Map)
            AndroidSpiderSite.fromJson(Map<String, dynamic>.from(row)),
      ];
      // 保留 Python 与 Java jar 站点；旧版无 jar 地址的 Java 记录
      // （jar 引擎删除期遗留）滤掉，落盘并回收其文件，不留死站。
      _sites = loaded
          .where(
            (site) =>
                site.id.isNotEmpty &&
                (site.kind == 'python' ||
                    (site.kind == 'java' && site.jarUrl.isNotEmpty)),
          )
          .toList();
      if (_sites.length != loaded.length) {
        await _save();
        await _pruneFiles();
      }
    } catch (_) {
      _sites = const [];
    }
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null) {
      throw AndroidSpiderFailure(tr('安卓爬虫配置尚未初始化'));
    }
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'sites': [for (final site in _sites) site.toJson()],
      }),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  /// 导入单个站点（raw 为 Go catvodSites 下发的站点 JSON）：
  /// 下载 .py（上限 4MB）或 jar（上限 64MB，md5 校验），存
  /// support/android-spiders/，经通道 validate 校验后暂存，返回
  /// 带 token 的 SourceModule 待用户确认 install。非安卓直接报错
  /// 说明跳过。
  Future<SourceModule> prepare(Map<String, dynamic> raw) async {
    final kind = androidSpiderKindOf(raw);
    if (kind.isEmpty) {
      throw AndroidSpiderFailure(tr('不是 Python/Java 爬虫站点'));
    }
    if (kind == 'java' && !_android) {
      throw AndroidSpiderFailure(tr('Java 爬虫仅安卓支持，本机跳过'));
    }
    if (kind == 'python' && !_android && !_desktop && !_appleMobile) {
      throw AndroidSpiderFailure(tr('Python 爬虫仅安卓支持，本机跳过'));
    }
    if (kind == 'python' && _desktop && !_host.available) {
      throw AndroidSpiderFailure(tr('本机缺少 Python 运行时，请在模块中心安装 Python 运行时后重试'));
    }
    final site = await _download(raw);
    await _validate(site);
    final token = '$androidSpiderTokenPrefix${site.id}:${_pendingSeq++}';
    _pending[token] = site;
    final existing = _sites.any((item) => item.id == site.id);
    return site.module(installed: existing, token: token);
  }

  /// 确认安装暂存站点：落盘注册（同 id 覆盖），返回站源 id。
  /// 批量并发调用时内部串行落盘，prepare/下载仍可并发。
  Future<String> install(String token) {
    final result = _installChain.then((_) => _installNow(token));
    _installChain = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<String> _installNow(String token) async {
    final site = _pending.remove(token);
    if (site == null) {
      throw AndroidSpiderFailure(tr('安装已过期，请重新导入该站点'));
    }
    _sites = [
      for (final item in _sites)
        // 同 id 覆盖；同 siteKey 的旧 id（如中文 key 旧版撞成的
        // catvod-site）一并清掉，重导入后不残留重复站点。
        if (item.id != site.id &&
            (site.siteKey.isEmpty || item.siteKey != site.siteKey))
          item,
      site,
    ];
    await _save();
    await _pruneFiles();
    return site.id;
  }

  Future<void> uninstall(String id) async {
    _sites = [
      for (final site in _sites)
        if (site.id != id) site,
    ];
    _pending.removeWhere((_, site) => site.id == id);
    await _save();
    await _pruneFiles();
  }

  Future<void> clear() async {
    await setEngineEnabled(false);
    _sites = const [];
    _pending.clear();
    final file = _file;
    if (file != null && await file.exists()) await file.delete();
    final directory = _directory;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  /// 删除不再被任何已装/暂存站点引用的脚本文件（旧版遗留文件一并回收）。
  Future<void> _pruneFiles() async {
    final directory = _directory;
    if (directory == null || !await directory.exists()) return;
    final referenced = <String>{
      for (final site in [..._sites, ..._pending.values])
        if (site.scriptPath.isNotEmpty) site.scriptPath,
    };
    try {
      await for (final entry in directory.list()) {
        if (entry is File && !referenced.contains(entry.path)) {
          await entry.delete();
        }
      }
    } catch (_) {}
  }

  Future<AndroidSpiderSite> _download(Map<String, dynamic> raw) async {
    final directory = _directory;
    if (directory == null) {
      throw AndroidSpiderFailure(tr('安卓爬虫配置尚未初始化'));
    }
    await directory.create(recursive: true);
    final siteKey = _text(raw['key']);
    final id = androidSpiderSiteId(siteKey);
    final kind = androidSpiderKindOf(raw);
    final isJava = kind == 'java';
    // java 站点 api 是 csp_类名，下载地址在 jarUrl（Go 分类透传）；
    // 刷新路径 raw 由 _rawOf 组装，同样带 jarUrl/jarMd5。
    final url = isJava ? _text(raw['jarUrl']).trim() : _text(raw['api']).trim();
    if (isJava && url.isEmpty) {
      throw AndroidSpiderFailure(
        tr('Java 爬虫（csp_）缺少 jar 地址（配置顶层 spider 或站点 jar 字段），已跳过'),
      );
    }
    final uri = Uri.tryParse(url);
    final localPath = androidSpiderLocalPath(url);
    // file:// 只许来自本地文件配置，远程配置塞 file:// 读本机
    // 文件一律拒绝（与 Go classify 对齐）。
    final fromLocalConfig =
        androidSpiderLocalPath(_text(raw['configUrl'])) != null;
    if (localPath == null &&
        (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            uri.host.isEmpty)) {
      throw AndroidSpiderFailure(
        isJava
            ? tr('Java 爬虫 jar 地址不是 http(s) 链接（相对路径需从接口地址或本地文件导入）')
            : tr('Python 爬虫地址不是 http(s) 链接（相对路径需从接口地址或本地文件导入）'),
      );
    }
    if (localPath != null && !fromLocalConfig) {
      throw AndroidSpiderFailure(tr('远程接口不能读取本机文件，已拒绝该站点'));
    }
    final maxBytes = isJava
        ? androidSpiderJarMaxBytes
        : androidSpiderScriptMaxBytes;
    final bytes = localPath != null
        ? await _readLocal(localPath, maxBytes)
        : await _fetch(url, maxBytes);
    final jarMd5 = isJava ? _text(raw['jarMd5']).trim().toLowerCase() : '';
    if (jarMd5.isNotEmpty && md5.convert(bytes).toString() != jarMd5) {
      throw AndroidSpiderFailure(tr('jar 文件校验失败（md5 不符），已拒绝安装'));
    }
    if (!isJava) {
      final head = String.fromCharCodes(bytes.take(4096));
      if (head.contains('secspider/') || head.contains('payload.base64:')) {
        throw AndroidSpiderFailure(
          tr('该模块为加密形态（secspider），需 alist-tvbox 服务端解密，客户端不能直接安装'),
        );
      }
    }
    if (isJava && (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4b)) {
      throw AndroidSpiderFailure(tr('jar 文件无效（不是 zip/dex 包），已拒绝安装'));
    }
    final digest = sha256.convert(bytes).toString().substring(0, 32);
    // jar 按内容命名多站共用同一文件（同一接口几十个 csp_ 站
    // 共用一个 jar，不重复下载落盘）；.py 按站点命名。
    final file = File(
      isJava
          ? '${directory.path}/jar-$digest.jar'
          : '${directory.path}/$id-$digest.py',
    );
    if (!await file.exists() || await file.length() == 0) {
      await file.writeAsBytes(bytes, flush: true);
    }
    int flag(String key, int fallback) =>
        raw[key] is num ? (raw[key] as num).toInt() : fallback;
    return AndroidSpiderSite(
      id: id,
      siteKey: siteKey,
      name: _text(raw['name']).isEmpty ? siteKey : _text(raw['name']),
      kind: isJava ? 'java' : 'python',
      api: _text(raw['api']).trim(),
      ext: _rewriteLocalFileExt(raw['ext'], _text(raw['configUrl'])),
      // FongMi 缺省 searchable/filterable 为 1（与 JS 站点缺省不同）。
      searchable: flag('searchable', 1),
      quickSearch: flag('quickSearch', 0),
      filterable: flag('filterable', 1),
      playUrl: _text(raw['playUrl']),
      categories: (raw['categories'] as List? ?? const [])
          .whereType<String>()
          .toList(),
      scriptPath: file.path,
      configUrl: _text(raw['configUrl']),
      updatedAt: DateTime.now().toUtc().toIso8601String(),
      jarUrl: isJava ? url : '',
      jarMd5: jarMd5,
    );
  }

  /// ext 里 FongMi 本地服务文件地址（127.0.0.1:9978/file/<path>）
  /// 重写为本机文件路径：成品包本地导入时按配置文件目录及其上级
  /// 查找（包根/lz/xxx 形态），找到才重写，找不到原样透传由
  /// 爬虫报错。远程配置不重写（本机无此文件）。
  Object? _rewriteLocalFileExt(Object? ext, String configUrl) {
    final configPath = androidSpiderLocalPath(configUrl);
    if (configPath == null) return ext;
    final configDir = File(configPath).parent.path;
    Object? rewrite(Object? value) {
      if (value is String) {
        final match = RegExp(
          r'^https?://(?:127\.0\.0\.1|localhost):9978/file/(.+)$',
        ).firstMatch(value.trim());
        if (match == null) return value;
        final relative = Uri.decodeComponent(match.group(1)!);
        for (final root in [configDir, File(configDir).parent.path]) {
          final candidate = File('$root/$relative');
          if (candidate.existsSync()) return candidate.path;
        }
        return value;
      }
      if (value is Map) {
        return {
          for (final entry in value.entries) entry.key: rewrite(entry.value),
        };
      }
      if (value is List) return [for (final item in value) rewrite(item)];
      return value;
    }

    return rewrite(ext);
  }

  Future<List<int>> _readLocal(String path, int maxBytes) async {
    final file = File(path);
    try {
      final length = await file.length();
      if (length > maxBytes) {
        throw AndroidSpiderFailure(tr('下载文件超过大小上限，已拒绝安装'));
      }
      return await file.readAsBytes();
    } on AndroidSpiderFailure {
      rethrow;
    } catch (_) {
      throw AndroidSpiderFailure(tr('读取本地文件失败：{0}', [path]));
    }
  }

  Future<List<int>> _fetch(String url, int maxBytes) async {
    final downloader = _downloader;
    if (downloader != null) {
      final bytes = await downloader(url, maxBytes);
      if (bytes.length > maxBytes) {
        throw AndroidSpiderFailure(tr('下载文件超过大小上限，已拒绝安装'));
      }
      return bytes;
    }
    // 多 UA 轮换：接口站常按影视类 UA 下发配置/脚本，
    // 某个 UA 被拒（非 2xx/连接失败）就换下一个，全失败才报错。
    AndroidSpiderFailure? lastFailure;
    // 总时限 90 秒：UA 轮换不能每换一个就重新等满，
    // 否则死站单站能拖数分钟，批量导入看起来像一直安装中。
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    for (final userAgent in androidSpiderUserAgents) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= const Duration(seconds: 5)) break;
      final attempt = remaining < const Duration(seconds: 30)
          ? remaining
          : const Duration(seconds: 30);
      final client = HttpClient()..connectionTimeout = attempt;
      try {
        final request = await client
            .getUrl(Uri.parse(normalizeAndroidSpiderUrl(url)))
            .timeout(attempt);
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
        final response = await request.close().timeout(attempt);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await response.drain<void>().catchError((_) {});
          lastFailure = AndroidSpiderFailure(
            tr('下载失败（HTTP {0}）', [response.statusCode]),
          );
          continue;
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(attempt)) {
          builder.add(chunk);
          if (builder.length > maxBytes) {
            throw AndroidSpiderFailure(tr('下载文件超过大小上限，已拒绝安装'));
          }
        }
        return builder.takeBytes();
      } on AndroidSpiderFailure {
        rethrow;
      } on TimeoutException {
        lastFailure = AndroidSpiderFailure(tr('下载超时，请检查网络后重试'));
      } on SocketException {
        lastFailure = AndroidSpiderFailure(tr('无法连接下载地址，请检查网络'));
      } finally {
        client.close(force: true);
      }
    }
    throw lastFailure ?? AndroidSpiderFailure(tr('下载失败，请检查网络后重试'));
  }

  Map<String, Object?> _channelArgs(
    AndroidSpiderSite site, {
    String method = '',
    List<Object?> args = const [],
  }) => {
    'kind': site.kind,
    'siteId': site.id,
    // 配置里的站点 key：Python 侧注入 siteKey（缓存隔离），
    // Java 侧作代理分发 siteKey。
    'siteKey': site.siteKey,
    'scriptPath': site.scriptPath,
    // java 站点 api 是 csp_类名，原生侧据此定位 Spider 子类。
    if (site.kind == 'java') 'api': site.api,
    if (site.kind == 'java') 'configUrl': site.configUrl,
    'ext': spiderExtText(site.ext),
    'method': method,
    'args': args,
  };

  Future<void> _validate(AndroidSpiderSite site) async {
    if (site.kind == 'python' && !_android) {
      try {
        if (_desktop) {
          await _host.validate(site.scriptPath);
        } else {
          await _borrowCall(site, 'validate', '', const []);
        }
      } on PythonSpiderHostFailure catch (failure) {
        throw AndroidSpiderFailure(failure.message);
      }
      return;
    }
    try {
      // 原生侧单次 60 秒超时；Dart 侧再兜一层，通道无响应时
      // 该站按失败跳过，不拖住整批安装。
      await _channel
          .invokeMethod<Object?>('validate', _channelArgs(site))
          .timeout(const Duration(seconds: 75));
    } on TimeoutException {
      throw AndroidSpiderFailure(tr('爬虫校验超时，已跳过该站点'));
    } on PlatformException catch (failure) {
      throw AndroidSpiderFailure(
        failure.message?.isNotEmpty == true
            ? failure.message!
            : tr('爬虫校验失败，该站点无法加载'),
      );
    } on MissingPluginException {
      throw AndroidSpiderFailure(tr('当前版本缺少安卓爬虫通道，无法安装该站点'));
    }
  }

  /// 脚本文件缺失自愈：文件被清缓存、刷新竞态删掉或记录路径
  /// 失效时，按站点记录的 api 地址自动重下载并更新记录，
  /// 不让用户看到「Python 脚本不存在」后手动重导入。force 时不查
  /// 现有文件直接重下（调用已报文件不存在时）。
  Future<AndroidSpiderSite> _healSiteFile(
    AndroidSpiderSite site, {
    bool force = false,
  }) async {
    final path = site.scriptPath;
    if (!force && path.isNotEmpty) {
      final file = File(path);
      if (await file.exists() && await file.length() > 0) return site;
    }
    final refreshed = await _download(_rawOf(site));
    if (_sites.any((item) => item.id == site.id)) {
      _sites = [
        for (final item in _sites)
          if (item.id == site.id) refreshed else item,
      ];
      await _save();
      await _pruneFiles();
    }
    return refreshed;
  }

  bool _isMissingFileFailure(AndroidSpiderFailure failure) {
    final message = failure.message;
    return message.contains('脚本不存在') || message.contains('No such file');
  }

  /// 经通道调用爬虫五入口，返回解析后的 JSON 对象。
  /// 调用前自检脚本文件，缺失自动重下载；调用中报文件不存在
  /// （检查后被删等竞态）强制重下载后重试一次。
  Future<Map<String, dynamic>> _call(
    AndroidSpiderSite site,
    String method,
    List<Object?> args,
  ) async {
    final current = await _healSiteFile(site);
    try {
      final result = await _callOnce(current, method, args);
      if (current.failure.isNotEmpty &&
          _sites.any((item) => item.id == current.id)) {
        _sites = [
          for (final item in _sites)
            if (item.id == current.id) item.copyWith(failure: '') else item,
        ];
        await _save();
      }
      return result;
    } on AndroidSpiderFailure catch (failure) {
      if (!_isMissingFileFailure(failure)) rethrow;
      final healed = await _healSiteFile(current, force: true);
      return _callOnce(healed, method, args);
    }
  }

  /// iOS/iPad 借力：只带 siteKey，同网引擎用其本机已装模块执行。
  Future<String> _borrowCall(
    AndroidSpiderSite site,
    String op,
    String method,
    List<Object?> args,
  ) async {
    final client = _borrowClient;
    if (client == null) {
      throw AndroidSpiderFailure(
        tr('未发现同网 Python 引擎：请在安卓/PC 糖果开启借力引擎并保持同一局域网，或本机跳过该站点'),
      );
    }
    try {
      return await client.call(
        op: op,
        ext: spiderExtText(site.ext),
        method: method,
        args: args,
        siteKey: site.siteKey,
      );
    } on PythonSpiderHostFailure catch (failure) {
      throw AndroidSpiderFailure(failure.message);
    }
  }

  Future<Map<String, dynamic>> _callOnce(
    AndroidSpiderSite site,
    String method,
    List<Object?> args,
  ) async {
    final String? raw;
    if (site.kind == 'python' && !_android) {
      try {
        raw = _desktop
            ? await _host.call(
                site.scriptPath,
                ext: spiderExtText(site.ext),
                method: method,
                args: args,
                siteKey: site.siteKey,
              )
            : await _borrowCall(site, 'call', method, args);
      } on PythonSpiderHostFailure catch (failure) {
        throw AndroidSpiderFailure(failure.message);
      }
      return _decodeCallResult(raw);
    }
    try {
      raw = await _channel.invokeMethod<String>(
        'call',
        _channelArgs(site, method: method, args: args),
      );
    } on PlatformException catch (failure) {
      throw AndroidSpiderFailure(
        failure.message?.isNotEmpty == true
            ? failure.message!
            : tr('爬虫调用失败，请重试'),
      );
    } on MissingPluginException {
      throw AndroidSpiderFailure(tr('当前版本缺少安卓爬虫通道'));
    }
    return _decodeCallResult(raw);
  }

  Map<String, dynamic> _decodeCallResult(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw AndroidSpiderFailure(tr('爬虫返回了无法识别的数据'));
    }
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    if (decoded is List) return {'list': decoded};
    return const {};
  }

  Future<List<CatalogCategory>> categories(String source) async {
    final site = siteForSource(source);
    final result = await _call(site, 'homeContent', [true]);
    return [CatalogCategory.all, ...spiderCategories(result)];
  }

  /// 目录：query 非空走 searchContent，否则 categoryContent；
  /// category 里的 ~f~ 筛选编码解码为 extend 透传。
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
  }) async {
    final site = siteForSource(source);
    final pg = page < 1 ? 1 : page;
    if (query.trim().isNotEmpty) {
      final result = await _call(site, 'searchContent', [
        query.trim(),
        false,
        '$pg',
      ]);
      return spiderPageResult(source, result, pg);
    }
    final decoded = decodeSpiderCategory(category);
    final result = await _call(site, 'categoryContent', [
      decoded.tid,
      '$pg',
      true,
      decoded.extend,
    ]);
    return spiderPageResult(source, result, pg);
  }

  /// 推荐：优先 homeVideoContent，无可用列表时回退 homeContent 的
  /// list；贝乐虎这类站 home 只返回分类、list 为空，再回退靠前
  /// 分类（categoryContent）首屏，否则首页 Hero 永远空白转圈。
  /// 任一步抛错不中断回退链；全部失败才把首个错误抛出。
  /// 爬虫推荐无分页概念，more 时返回空页结束加载。
  Future<CatalogPage> recommendations(
    String source, {
    bool more = false,
    bool force = false,
  }) async {
    final site = siteForSource(source);
    if (more) return CatalogPage(const [], fresh: true);
    bool usable(CatalogPage page) =>
        page.items.any((item) => item.cover.isNotEmpty);
    Object? failure;
    CatalogPage? fallback;
    try {
      final result = await _call(site, 'homeVideoContent', const []);
      final page = spiderPageResult(source, result, 1);
      if (usable(page)) {
        return CatalogPage(page.items, hasMore: false, fresh: true);
      }
      if (page.items.isNotEmpty) fallback = page;
    } catch (error) {
      failure = error;
    }
    var categories = const <CatalogCategory>[];
    try {
      final result = await _call(site, 'homeContent', [true]);
      // 先取 list 再解析分类：分类形态异常抛错时不能连带丢掉
      // 已经可用的推荐列表、也不能中断后面的分类回退。
      final page = spiderPageResult(source, result, 1);
      if (usable(page)) {
        return CatalogPage(page.items, hasMore: false, fresh: true);
      }
      if (page.items.isNotEmpty) fallback ??= page;
      categories = spiderCategories(result);
    } catch (error) {
      failure ??= error;
    }
    for (final category in categories.take(3)) {
      try {
        final result = await _call(site, 'categoryContent', [
          category.id,
          '1',
          true,
          const <String, String>{},
        ]);
        final page = spiderPageResult(source, result, 1);
        if (usable(page)) {
          return CatalogPage(page.items, hasMore: false, fresh: true);
        }
        if (page.items.isNotEmpty) fallback ??= page;
      } catch (error) {
        failure ??= error;
      }
    }
    if (fallback != null) {
      return CatalogPage(fallback.items, hasMore: false, fresh: true);
    }
    if (failure != null) throw failure;
    return CatalogPage(const [], hasMore: false, fresh: true);
  }

  Future<List<String>> suggestions(String source, String query) async {
    if (query.trim().isEmpty) return const [];
    final page = await catalog(source, query: query.trim());
    return page.items.map((item) => item.title).take(10).toList();
  }

  Future<DramaDetail> detail(Drama drama) async {
    final site = siteForSource(drama.source);
    final result = await _call(site, 'detailContent', [
      [drama.sourceId],
    ]);
    return spiderDetail(drama.source, drama.sourceId, result);
  }

  Future<PlaybackPlan> resolve(Drama drama, Episode episode) async {
    final site = siteForSource(drama.source);
    var flag = '';
    var playId = _text(episode.raw['videoUrl']);
    try {
      final parsed = jsonDecode(playId);
      if (parsed is Map) {
        flag = _text(parsed['flag']);
        playId = _text(parsed['id']);
      }
    } catch (_) {}
    final result = await _call(site, 'playerContent', [
      flag,
      playId,
      const <String>[],
    ]);
    final target = spiderPlaybackTarget(result);
    if (!target.needsSniff) {
      return PlaybackPlan(url: target.address, headers: target.headers);
    }
    // parse=1 网页嗅探：静态提取 + 安卓 WebView 真加载找直链。
    final sniffed =
        await (_sniffer?.call(target.address, target.headers) ??
            sniffMediaUrl(
              target.address,
              target.headers,
              channel: _channel,
              android: _android,
            ));
    if (sniffed == null || sniffed.isEmpty) {
      throw AndroidSpiderFailure(tr('网页嗅探未找到播放地址，请重试或换线路'));
    }
    final headers = {...target.headers};
    headers.putIfAbsent('Referer', () => target.address);
    return PlaybackPlan(url: sniffed, headers: headers);
  }

  /// 封面直链下载（限大小）；非 http(s) 封面直接报错。
  Future<List<int>> coverBytes(Drama drama) async {
    siteForSource(drama.source);
    if (isRemovedLocalProxyAddress(drama.cover)) {
      throw AndroidSpiderFailure(tr('海报暂不可用'));
    }
    final uri = Uri.tryParse(drama.cover);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw AndroidSpiderFailure(tr('海报暂不可用'));
    }
    return _fetch(drama.cover, androidSpiderCoverMaxBytes);
  }

  /// 刷新全部已装安卓爬虫：重拉订阅配置更新 ext/api 并
  /// 重下载校验，失败保留旧版。force=false 时 24 小时内更新过的
  /// 跳过（与 Go catvodRefresh 节流对齐）。返回与 Go 相同形态的
  /// 结果行 {id,name,updated,skipped?,error?}。
  Future<List<Map<String, dynamic>>> refresh({bool force = false}) async {
    final results = <Map<String, dynamic>>[];
    for (final site in List.of(_sites)) {
      final result = <String, dynamic>{
        'id': site.id,
        'name': site.name,
        'updated': false,
      };
      try {
        final updated = await _refreshSite(site, force: force);
        if (updated == null) {
          result['skipped'] = true;
        } else {
          result['updated'] = updated;
          result['name'] = siteForSource(site.id).name;
        }
      } catch (failure) {
        result['error'] = '$failure';
      }
      results.add(result);
    }
    return results;
  }

  /// 返回是否实际更新；null 表示节流跳过。
  Future<bool?> _refreshSite(
    AndroidSpiderSite site, {
    required bool force,
  }) async {
    if (!force) {
      final updatedAt = DateTime.tryParse(site.updatedAt);
      if (updatedAt != null &&
          DateTime.now().toUtc().difference(updatedAt) <
              const Duration(hours: 24)) {
        return null;
      }
    }
    if (site.configUrl.isEmpty) {
      // 无订阅地址：只重下载校验现有脚本，确认仍可用。
      final refreshed = await _download(_rawOf(site));
      await _validate(refreshed);
      return _replace(site, refreshed);
    }
    final localConfig = androidSpiderLocalPath(site.configUrl);
    final bytes = localConfig != null
        ? await _readLocal(localConfig, 4 << 20)
        : await _fetch(site.configUrl, 4 << 20);
    final Object? decoded;
    try {
      // 订阅配置可能是 base64/图片伪装格式，统一还原后再解析。
      final text = decodeAndroidSpiderConfig(bytes);
      if (text == null) throw const FormatException('not a config');
      decoded = jsonDecode(text);
    } catch (_) {
      throw AndroidSpiderFailure(tr('订阅配置不是有效的 JSON，保留现有版本'));
    }
    if (decoded is! Map) {
      throw AndroidSpiderFailure(tr('订阅配置不是有效的 JSON，保留现有版本'));
    }
    final config = Map<String, dynamic>.from(decoded);
    final rows = config['sites'] is List ? config['sites'] as List : const [];
    Map<String, dynamic>? matched;
    for (final row in rows) {
      if (row is Map && _text(row['key']) == site.siteKey) {
        matched = Map<String, dynamic>.from(row);
        break;
      }
    }
    if (matched == null) {
      throw AndroidSpiderFailure(tr('订阅配置里已没有该站点，保留现有版本'));
    }
    matched['configUrl'] = site.configUrl;
    final kind = androidSpiderKindOf(matched);
    if (kind != site.kind) {
      throw AndroidSpiderFailure(tr('订阅里该站点类型已变化，保留现有版本'));
    }
    if (kind == 'java') {
      // jar 规格：站点 jar 字段优先，缺失用顶层 spider。
      final spec = _text(matched['jar']).trim().isNotEmpty
          ? _text(matched['jar'])
          : _text(config['spider']);
      final parsed = parseJarSpec(spec, site.configUrl);
      matched['jarUrl'] = parsed.url;
      matched['jarMd5'] = parsed.md5;
    }
    _resolveRelative(matched, site.configUrl);
    final refreshed = await _download(matched);
    await _validate(refreshed);
    return _replace(site, refreshed);
  }

  Map<String, dynamic> _rawOf(AndroidSpiderSite site) => {
    'key': site.siteKey,
    'name': site.name,
    'api': site.api,
    'ext': site.ext,
    'searchable': site.searchable,
    'quickSearch': site.quickSearch,
    'filterable': site.filterable,
    'playUrl': site.playUrl,
    'categories': site.categories,
    'configUrl': site.configUrl,
    'jarUrl': site.jarUrl,
    'jarMd5': site.jarMd5,
  };

  /// 订阅配置里的相对地址（api/ext）按配置地址补全，
  /// 与 Go classifyCatvodSite 行为对齐（Dart 刷新不经 Go 分类）。
  void _resolveRelative(Map<String, dynamic> raw, String configUrl) {
    final localPath = androidSpiderLocalPath(configUrl);
    final base = localPath != null
        ? Uri.file(localPath)
        : Uri.tryParse(configUrl);
    if (base == null) return;
    String resolve(String value) {
      if (value.isEmpty || value.contains('://')) return value;
      return base.resolve(value).toString();
    }

    if (androidSpiderKindOf(raw) != 'java') {
      raw['api'] = resolve(_text(raw['api']).trim());
    }
    if (_text(raw['jarUrl']).trim().isNotEmpty) {
      raw['jarUrl'] = resolve(_text(raw['jarUrl']).trim());
    }
    final ext = raw['ext'];
    if (ext is String && isRelativeSpiderExtPath(ext)) {
      final resolved = base.resolve(ext.trim());
      raw['ext'] = resolved.scheme == 'file'
          ? resolved.toFilePath()
          : resolved.toString();
    } else if (ext is Map || ext is List) {
      raw['ext'] = resolveSpiderExtRelative(ext, base);
    }
  }

  Future<bool> _replace(
    AndroidSpiderSite previous,
    AndroidSpiderSite refreshed,
  ) async {
    final changed =
        refreshed.api != previous.api ||
        spiderExtText(refreshed.ext) != spiderExtText(previous.ext) ||
        refreshed.scriptPath != previous.scriptPath ||
        refreshed.name != previous.name ||
        refreshed.searchable != previous.searchable;
    final stamped = refreshed.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    _sites = [
      for (final item in _sites)
        if (item.id == previous.id) stamped else item,
    ];
    await _save();
    await _pruneFiles();
    return changed;
  }
}
