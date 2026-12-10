import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:duanju_app/android_spiders.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/web_sniff.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 构造只含条目名的最小 zip 本地文件头，供 classes.dex 检测用。
List<int> fakeJar(List<String> entries) {
  final bytes = <int>[];
  for (final entry in entries) {
    final name = utf8.encode(entry);
    bytes.addAll([0x50, 0x4b, 0x03, 0x04]);
    bytes.addAll(List.filled(22, 0));
    bytes.addAll([name.length & 0xff, (name.length >> 8) & 0xff, 0, 0]);
    bytes.addAll(name);
    bytes.addAll([1, 2, 3, 4]);
  }
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('纯函数', () {
    test('站点种类判定与 Go 对齐', () {
      expect(androidSpiderKindOf({'api': 'csp_Demo'}), 'java');
      expect(androidSpiderKindOf({'api': 'https://x.com/a.py?t=1'}), 'python');
      expect(androidSpiderKindOf({'api': 'https://x.com/a.js'}), '');
      expect(androidSpiderKindOf({'api': 'https://x.com/api.php'}), '');
    });

    test('spider 字段解析 url;md5;hash', () {
      // FongMi 真实形态 url;md5;哈希。
      final parsed = parseSpiderJarField(
        'https://x.com/spider.jar;md5;ABCDEF0123456789ABCDEF0123456789',
      );
      // 兼容 url;哈希 写法。
      expect(
        parseSpiderJarField(
          'https://x.com/spider.jar;ABCDEF0123456789ABCDEF0123456789',
        ).md5,
        'abcdef0123456789abcdef0123456789',
      );
      expect(parsed.url, 'https://x.com/spider.jar');
      expect(parsed.md5, 'abcdef0123456789abcdef0123456789');
      expect(parseSpiderJarField('https://x.com/a.jar').md5, '');
      expect(parseSpiderJarField('https://x.com/a.jar;notmd5').md5, '');
      expect(
        spiderJarFileName('https://x.com/a.jar', parsed.md5),
        '${parsed.md5}.jar',
      );
      expect(
        spiderJarFileName('https://x.com/a.jar', ''),
        spiderJarFileName('https://x.com/a.jar', ''),
      );
    });

    test('md5 校验：一致通过、不一致拒绝、空期望不校验', () {
      final bytes = utf8.encode('jar-bytes');
      final digest = md5.convert(bytes).toString();
      expect(verifySpiderMd5(bytes, digest), digest);
      expect(verifySpiderMd5(bytes, ''), digest);
      expect(
        () => verifySpiderMd5(bytes, '0' * 32),
        throwsA(isA<AndroidSpiderFailure>()),
      );
    });

    test('classes.dex 检测', () {
      expect(jarContainsClassesDex(fakeJar(['classes.dex'])), isTrue);
      expect(
        jarContainsClassesDex(
          fakeJar(['META-INF/MANIFEST.MF', 'classes2.dex']),
        ),
        isTrue,
      );
      expect(jarContainsClassesDex(fakeJar(['com/example/A.class'])), isFalse);
      expect(jarContainsClassesDex(utf8.encode('not a zip')), isFalse);
    });

    test('站点 id 与 Go catvodModuleID 同规则', () {
      expect(androidSpiderSiteId('My Site!'), 'catvod-my-site');
      expect(androidSpiderSiteId(''), 'catvod-site');
      expect(androidSpiderSiteId('a' * 40).length, lessThanOrEqualTo(32));
      // 中文 key 归一有损，追加 FNV-1a 哈希后缀互不碰撞
      // （摸鱼配置 21 个中文 key 曾全撞 catvod-site）。
      expect(androidSpiderSiteId('凝光'), 'catvod-site-4fd5ed2d');
      expect(androidSpiderSiteId('素笺'), 'catvod-site-5155f289');
      expect(androidSpiderSiteId('凝光'), isNot(androidSpiderSiteId('素笺')));
      // 超长 key 同前缀靠哈希后缀区分。
      expect(
        androidSpiderSiteId('${'a' * 40}b'),
        isNot(androidSpiderSiteId('${'a' * 40}c')),
      );
    });

    test('ext 透传形态', () {
      expect(spiderExtText(null), '');
      expect(spiderExtText('https://x.com/ext.json'), 'https://x.com/ext.json');
      expect(spiderExtText({'a': 1}), '{"a":1}');
    });

    test('ext 相对路径判定：加密串/token 不补全', () {
      expect(isRelativeSpiderExtPath('./ext.json'), isTrue);
      expect(isRelativeSpiderExtPath('../ext.json'), isTrue);
      expect(isRelativeSpiderExtPath('/ext.json'), isTrue);
      expect(isRelativeSpiderExtPath('json/ext.json'), isTrue);
      expect(
        isRelativeSpiderExtPath('Acf4n+FgSJlps29/o2jh4T6D4bOxYn8j=='),
        isFalse,
      );
      expect(
        isRelativeSpiderExtPath('7lj763gg0939791h1l3888jig44gi291li'),
        isFalse,
      );
      expect(isRelativeSpiderExtPath('1'), isFalse);
      expect(isRelativeSpiderExtPath('www.example.com'), isFalse);
      expect(isRelativeSpiderExtPath(' {"a":1}'), isFalse);
      expect(isRelativeSpiderExtPath('https://x.com/ext.json'), isFalse);
    });

    test('筛选编码 ~f~ 解码', () {
      final encoded = base64Url
          .encode(utf8.encode(jsonEncode({'area': 'cn', 'year': '2024'})))
          .replaceAll('=', '');
      final decoded = decodeSpiderCategory('movie~f~$encoded');
      expect(decoded.tid, 'movie');
      expect(decoded.extend, {'area': 'cn', 'year': '2024'});
      expect(decodeSpiderCategory('movie').tid, 'movie');
      expect(decodeSpiderCategory('movie').extend, isEmpty);
      expect(decodeSpiderCategory('movie~f~!!!').extend, isEmpty);
    });
  });

  group('vod 映射（仿 catvod_shim）', () {
    test('drama/pageResult', () {
      final page = spiderPageResult('catvod-demo', {
        'list': [
          {
            'vod_id': 'v1',
            'vod_name': '<b>演示剧</b>',
            'vod_pic': 'https://x.com/p.jpg',
            'vod_remarks': '更新至 2 集',
            'vod_class': '电影',
            'vod_content': '<p>简介</p>',
            'vod_score': '8.5',
            'vod_year': '2024',
            'vod_total': 12,
          },
          {'vod_id': '', 'vod_name': '无 id'},
          {'vod_id': 'v2', 'vod_name': ''},
        ],
        'page': 1,
        'pagecount': 3,
        'limit': 20,
      }, 1);
      expect(page.items, hasLength(1));
      final drama = page.items.single;
      expect(drama.id, 'catvod-demo:v1');
      expect(drama.sourceId, 'v1');
      expect(drama.title, '演示剧');
      expect(drama.badge, '更新至 2 集');
      expect(drama.category, '电影');
      expect(drama.description, '简介');
      expect(drama.episodes, 12);
      expect(page.hasMore, isTrue);

      // 无 pagecount 时按条数是否达到 limit 判 hasMore。
      final last = spiderPageResult('s', {
        'list': [
          {'vod_id': 'a', 'vod_name': '甲'},
        ],
        'limit': 20,
      }, 2);
      expect(last.hasMore, isFalse);
      expect(last.page, 2);
    });

    test('categories 含筛选组', () {
      final categories = spiderCategories({
        'class': [
          {'type_id': 'movie', 'type_name': '电影'},
          {'type_id': '', 'type_name': '坏分类'},
        ],
        'filters': {
          'movie': [
            {
              'key': 'area',
              'name': '地区',
              'value': [
                {'n': '全部', 'v': ''},
                {'n': '大陆', 'v': 'cn'},
              ],
            },
          ],
        },
      });
      expect(categories, hasLength(1));
      expect(categories.single.filters.single.key, 'area');
      expect(categories.single.filters.single.values, hasLength(2));

      // filters 的 value 形态异常只丢筛选组，分类本身保留，
      // 否则首页 Hero 的分类回退会被解析抛错整段中断。
      final malformed = spiderCategories({
        'class': [
          {'type_id': 'movie', 'type_name': '电影'},
        ],
        'filters': {
          'movie': [
            {'key': 'area', 'name': '地区', 'value': 'cn'},
          ],
        },
      });
      expect(malformed.single.id, 'movie');
      expect(malformed.single.filters, isEmpty);
    });

    test('detail 多线路与播放 id 编码', () {
      final detail = spiderDetail('catvod-demo', 'v1', {
        'list': [
          {
            'vod_id': 'v1',
            'vod_name': '演示剧',
            'vod_play_from': r'主要线$$$备用线',
            'vod_play_url': r'第1集$play/1#第2集$play/2$$$第1集$play/b1',
          },
        ],
      });
      expect(detail.playLines, hasLength(2));
      expect(detail.episodes, hasLength(2));
      expect(detail.drama.episodes, 2);
      expect(jsonDecode(detail.episodes.first.raw['videoUrl'] as String), {
        'flag': '主要线',
        'id': 'play/1',
      });
      expect(detail.playLines[1].name, '备用线');
      expect(
        () => spiderDetail('s', 'x', {'list': []}),
        throwsA(isA<AndroidSpiderFailure>()),
      );
    });

    test('playerContent：parse=1 非直链标嗅探、header 透传、values 形态', () {
      expect(
        () => spiderPlayback({'parse': 1, 'url': 'https://x.com/watch/1'}),
        throwsA(isA<AndroidSpiderFailure>()),
      );
      final plan = spiderPlayback({
        'parse': 1,
        'url': 'https://x.com/v.m3u8?token=1',
        'header': {'Referer': 'https://x.com/', 'Cookie': 'a=b'},
      });
      expect(plan.url, 'https://x.com/v.m3u8?token=1');
      expect(plan.headers['Referer'], 'https://x.com/');
      expect(plan.headers['Cookie'], 'a=b');
      final chosen = spiderPlayback({
        'parse': 0,
        'url': {
          'values': [
            {'v': 'https://x.com/1.mp4'},
            {'v': 'https://x.com/2.mp4'},
          ],
          'position': 1,
        },
      });
      expect(chosen.url, 'https://x.com/2.mp4');
      expect(
        () => spiderPlayback({'parse': 0, 'msg': '无源'}),
        throwsA(
          isA<AndroidSpiderFailure>().having(
            (failure) => failure.message,
            'message',
            '无源',
          ),
        ),
      );
    });

    test('网页嗅探提取：直链判定、HTML 提取、iframe 递归', () async {
      expect(isSniffMediaUrl('https://x.com/v.m3u8?t=1'), isTrue);
      expect(isSniffMediaUrl('https://x.com/watch/1'), isFalse);
      expect(isSniffMediaUrl('https://x.com/seg1.ts'), isFalse);
      expect(
        extractSniffMediaUrls(
          r'var u="https:\/\/cdn.x.com\/v.m3u8?k=1";'
              '<img src="https://x.com/a.jpg">',
          'https://x.com/watch/1',
        ),
        ['https://cdn.x.com/v.m3u8?k=1'],
      );
      final pages = {
        'https://x.com/watch/1': '<iframe src="/player?id=1"></iframe>',
        'https://x.com/player?id=1': 'source:"https://cdn.x.com/movie.mp4"',
      };
      expect(
        await sniffMediaUrl(
          'https://x.com/watch/1',
          const {},
          android: false,
          pageFetcher: (url, headers) async => pages[url],
        ),
        'https://cdn.x.com/movie.mp4',
      );
      expect(
        await sniffMediaUrl(
          'https://x.com/watch/2',
          const {},
          android: false,
          pageFetcher: (url, headers) async => '<html>无播放器</html>',
        ),
        isNull,
      );
    });
  });

  group('AndroidSpiderService', () {
    late Directory support;
    late List<MethodCall> calls;
    late Map<String, Object?> responses;
    late List<int> jar;
    late String jarMd5;
    late AndroidSpiderService service;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('android-spiders-');
      calls = [];
      jar = fakeJar(['classes.dex']);
      jarMd5 = md5.convert(jar).toString();
      responses = {
        'homeContent': jsonEncode({
          'class': [
            {'type_id': 'movie', 'type_name': '电影'},
          ],
          'list': [
            {'vod_id': 'h1', 'vod_name': '首页剧'},
          ],
        }),
        'homeVideoContent': jsonEncode({
          'list': [
            {'vod_id': 'r1', 'vod_name': '推荐剧'},
          ],
        }),
        'categoryContent': jsonEncode({
          'list': [
            {'vod_id': 'c1', 'vod_name': '分类剧'},
          ],
          'page': 1,
          'pagecount': 1,
        }),
        'searchContent': jsonEncode({
          'list': [
            {'vod_id': 's1', 'vod_name': '搜索剧'},
          ],
        }),
        'detailContent': jsonEncode({
          'list': [
            {
              'vod_id': 'c1',
              'vod_name': '分类剧',
              'vod_play_from': '线1',
              'vod_play_url': r'第1集$play/1',
            },
          ],
        }),
        'playerContent': jsonEncode({
          'parse': 0,
          'url': 'https://x.com/v.m3u8',
          'header': {'Referer': 'https://x.com/'},
        }),
      };
      const channel = MethodChannel(androidSpiderChannelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'validate') return true;
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            return responses[args['method']];
          });
      service = AndroidSpiderService(
        channel: channel,
        android: true,
        downloader: (url, maxBytes) async {
          if (url.endsWith('.jar')) return jar;
          if (url.endsWith('.py')) return utf8.encode('# spider');
          if (url.endsWith('config.json')) {
            return utf8.encode(
              jsonEncode({
                'spider': 'https://x.com/spider.jar;$jarMd5',
                'sites': [
                  {
                    'key': 'demo',
                    'name': '演示站新版',
                    'type': 3,
                    'api': 'csp_Demo',
                    'ext': {'token': 'new'},
                    'searchable': 1,
                  },
                ],
              }),
            );
          }
          throw StateError('unexpected $url');
        },
      );
      await service.load(support);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(androidSpiderChannelName),
            null,
          );
      await support.delete(recursive: true);
    });

    Map<String, dynamic> javaRaw() => {
      'key': 'demo',
      'name': '演示站',
      'type': 3,
      'api': 'csp_Demo',
      'ext': {'token': 'old'},
      'searchable': 1,
      'spider': 'https://x.com/spider.jar;$jarMd5;deadbeef',
      'configUrl': 'https://x.com/config.json',
    };

    test('prepare→install→内容调用→刷新→卸载全链', () async {
      final module = await service.prepare(javaRaw());
      expect(module.token, startsWith('android-spider:catvod-demo:'));
      expect(module.runtime, androidSpiderJavaRuntime);
      expect(module.description, contains('仅装信任来源'));
      expect(module.installed, isFalse);
      // validate 契约 args。
      final validate = calls.singleWhere((call) => call.method == 'validate');
      final validateArgs = Map<Object?, Object?>.from(
        validate.arguments as Map,
      );
      expect(validateArgs['kind'], 'java');
      expect(validateArgs['siteId'], 'catvod-demo');
      expect(validateArgs['className'], 'csp_Demo');
      expect(validateArgs['jarPath'], endsWith('$jarMd5.jar'));
      expect(validateArgs['ext'], '{"token":"old"}');

      final id = await service.install(module.token);
      expect(id, 'catvod-demo');
      expect(service.isAndroidSource(id), isTrue);
      expect(service.sites.single.pagedSearch, isTrue);
      expect(service.sites.single.recommends, isTrue);
      expect(service.modules.single.runtime, androidSpiderJavaRuntime);
      expect(File('${support.path}/android-spiders.json').existsSync(), isTrue);

      final categories = await service.categories(id);
      expect(categories.first.id, '');
      expect(categories[1].name, '电影');

      final encoded = base64Url
          .encode(utf8.encode(jsonEncode({'area': 'cn'})))
          .replaceAll('=', '');
      final catalog = await service.catalog(id, category: 'movie~f~$encoded');
      expect(catalog.items.single.title, '分类剧');
      final categoryCall = calls.lastWhere(
        (call) => (call.arguments as Map)['method'] == 'categoryContent',
      );
      expect((categoryCall.arguments as Map)['args'], [
        'movie',
        '1',
        true,
        {'area': 'cn'},
      ]);

      final search = await service.catalog(id, query: '演示');
      expect(search.items.single.title, '搜索剧');
      expect(await service.suggestions(id, '演示'), ['搜索剧']);

      final recommendations = await service.recommendations(id);
      expect(recommendations.items.single.title, '推荐剧');
      expect((await service.recommendations(id, more: true)).items, isEmpty);

      final detail = await service.detail(catalog.items.single);
      final plan = await service.resolve(detail.drama, detail.episodes.single);
      expect(plan.url, 'https://x.com/v.m3u8');
      expect(plan.headers['Referer'], 'https://x.com/');
      final playerCall = calls.lastWhere(
        (call) => (call.arguments as Map)['method'] == 'playerContent',
      );
      expect((playerCall.arguments as Map)['args'], ['线1', 'play/1', []]);

      // 刷新：订阅配置 ext/name 变化 → updated，jar 缓存复用。
      final refreshed = await service.refresh(force: true);
      expect(refreshed.single['updated'], isTrue);
      expect(service.installed.single.name, '演示站新版');
      expect(service.installed.single.ext, {'token': 'new'});
      // 节流：非 force 立即再刷跳过。
      final throttled = await service.refresh();
      expect(throttled.single['skipped'], isTrue);

      await service.uninstall(id);
      expect(service.isAndroidSource(id), isFalse);
      expect(
        File('${support.path}/android-spiders/$jarMd5.jar').existsSync(),
        isFalse,
      );
    });

    test('推荐为空回退首个分类（贝乐虎 home 只给分类）', () async {
      final module = await service.prepare(javaRaw());
      final id = await service.install(module.token);
      responses['homeVideoContent'] = jsonEncode({'list': const []});
      responses['homeContent'] = jsonEncode({
        'class': [
          {'type_id': 'song', 'type_name': '儿歌'},
        ],
        'list': const [],
      });
      responses['categoryContent'] = jsonEncode({
        'list': [
          {'vod_id': 'k1', 'vod_name': '儿歌剧', 'vod_pic': 'https://x.com/k.jpg'},
        ],
        'page': 1,
        'pagecount': 1,
      });
      final recommendations = await service.recommendations(id);
      expect(recommendations.items.single.title, '儿歌剧');
      final categoryCall = calls.lastWhere(
        (call) => (call.arguments as Map)['method'] == 'categoryContent',
      );
      expect((categoryCall.arguments as Map)['args'], [
        'song',
        '1',
        true,
        <String, String>{},
      ]);
    });

    test('Python 站点 prepare/install 与脚本落盘', () async {
      final module = await service.prepare({
        'key': 'py',
        'name': 'Py站',
        'type': 3,
        'api': 'https://x.com/spider.py',
      });
      expect(module.runtime, androidSpiderPythonRuntime);
      final validate = calls.singleWhere((call) => call.method == 'validate');
      final args = Map<Object?, Object?>.from(validate.arguments as Map);
      expect(args['kind'], 'python');
      expect(args['scriptPath'], endsWith('.py'));
      await service.install(module.token);
      expect(service.sites.single.pagedSearch, isTrue);
    });

    test('Python 脚本文件缺失自动重下载', () async {
      final module = await service.prepare({
        'key': 'py',
        'name': 'Py站',
        'type': 3,
        'api': 'https://x.com/spider.py',
      });
      final id = await service.install(module.token);
      final script = File(service.installed.single.scriptPath);
      expect(script.existsSync(), isTrue);
      await script.delete();
      final page = await service.catalog(id, category: 'movie');
      expect(page.items.single.title, '分类剧');
      expect(File(service.installed.single.scriptPath).existsSync(), isTrue);
    });

    test('resolve parse=1 走网页嗅探出直链', () async {
      final module = await service.prepare({
        'key': 'py',
        'name': 'Py站',
        'type': 3,
        'api': 'https://x.com/spider.py',
      });
      final id = await service.install(module.token);
      responses['playerContent'] = jsonEncode({
        'parse': 1,
        'url': 'https://x.com/watch/1',
        'header': {'Cookie': 'a=b'},
      });
      final sniffing = AndroidSpiderService(
        channel: const MethodChannel(androidSpiderChannelName),
        android: true,
        sniffer: (url, headers) async => 'https://cdn.x.com/v.m3u8',
      );
      await sniffing.load(support);
      final plan = await sniffing.resolve(
        Drama(id: '$id:c1', source: id, sourceId: 'c1', title: '分类剧'),
        Episode({
          'videoUrl': jsonEncode({'flag': '线1', 'id': 'play/1'}),
        }, 1),
      );
      expect(plan.url, 'https://cdn.x.com/v.m3u8');
      expect(plan.headers['Referer'], 'https://x.com/watch/1');
      expect(plan.headers['Cookie'], 'a=b');
    });

    test('md5 不一致与缺 dex 拒绝安装', () async {
      final bad = javaRaw()
        ..['spider'] = 'https://x.com/spider.jar;${'0' * 32}';
      await expectLater(
        service.prepare(bad),
        throwsA(isA<AndroidSpiderFailure>()),
      );
      jar = fakeJar(['com/example/A.class']);
      jarMd5 = md5.convert(jar).toString();
      await expectLater(
        service.prepare(javaRaw()),
        throwsA(isA<AndroidSpiderFailure>()),
      );
    });

    test('非安卓 prepare 说明跳过', () async {
      final desktop = AndroidSpiderService(android: false);
      await desktop.load(support);
      await expectLater(
        desktop.prepare(javaRaw()),
        throwsA(
          isA<AndroidSpiderFailure>().having(
            (failure) => failure.message,
            'message',
            contains('仅安卓'),
          ),
        ),
      );
    });

    test('clear 删除记录与文件', () async {
      final module = await service.prepare(javaRaw());
      await service.install(module.token);
      await service.clear();
      expect(service.installed, isEmpty);
      expect(
        File('${support.path}/android-spiders.json').existsSync(),
        isFalse,
      );
      expect(
        Directory('${support.path}/android-spiders').existsSync(),
        isFalse,
      );
    });

    test('批量并发：共用 jar 只下载一次，install 串行落盘', () async {
      var downloads = 0;
      final batch = AndroidSpiderService(
        channel: const MethodChannel(androidSpiderChannelName),
        android: true,
        downloader: (url, maxBytes) async {
          downloads++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return jar;
        },
      );
      await batch.load(support);
      Map<String, dynamic> raw(int i) => {
        ...javaRaw(),
        'key': 'demo$i',
        'name': '演示站$i',
        'api': 'csp_Demo$i',
      };
      final modules = await Future.wait([
        for (var i = 0; i < 10; i++) batch.prepare(raw(i)),
      ]);
      expect(downloads, 1);
      final ids = await Future.wait([
        for (final module in modules) batch.install(module.token),
      ]);
      expect(ids.toSet().length, 10);
      expect(batch.installed.length, 10);
      // 再 prepare 一站走已校验缓存，不再下载。
      await batch.prepare(raw(99));
      expect(downloads, 1);
    });

    test('同一站点并发 prepare 两次 token 不互覆', () async {
      final modules = await Future.wait([
        service.prepare(javaRaw()),
        service.prepare(javaRaw()),
      ]);
      expect(modules[0].token, isNot(modules[1].token));
      // 两次 install 都应成功（同 id 覆盖），不报「安装已过期」。
      expect(await service.install(modules[0].token), 'catvod-demo');
      expect(await service.install(modules[1].token), 'catvod-demo');
      expect(service.installed.length, 1);
    });

    test('Java validate 失败不丢站：保留站名标注，调用成功清标', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(androidSpiderChannelName),
            (call) async {
              if (call.method == 'validate') {
                throw PlatformException(
                  code: 'spider_guard',
                  message: 'Guard 保护 jar 初始化失败',
                );
              }
              return jsonEncode({'list': []});
            },
          );
      final module = await service.prepare(javaRaw());
      expect(module.name, '演示站');
      expect(module.error, contains('Guard'));
      expect(module.description, contains('校验失败'));
      final id = await service.install(module.token);
      expect(service.isAndroidSource(id), isTrue);
      expect(service.installed.single.failure, contains('Guard'));
      expect(service.sites.single.description, contains('校验失败'));
      // 运行时真调用成功后自动清除失败标记。
      await service.recommendations(id);
      expect(service.installed.single.failure, isEmpty);
    });

    test('持久化重载', () async {
      final module = await service.prepare(javaRaw());
      await service.install(module.token);
      final reloaded = AndroidSpiderService(android: true);
      await reloaded.load(support);
      expect(reloaded.isAndroidSource('catvod-demo'), isTrue);
      expect(reloaded.installed.single.jarPath, endsWith('$jarMd5.jar'));
    });
  });

  test('Drama 构造 sanity（badge 承载 vod_remarks）', () {
    const drama = Drama(
      id: 's:1',
      source: 's',
      sourceId: '1',
      title: '剧',
      badge: '更新至 2 集',
    );
    expect(drama.badge, '更新至 2 集');
  });
}
