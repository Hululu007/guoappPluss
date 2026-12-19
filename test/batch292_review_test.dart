import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/media_controls.dart';
import 'package:duanju_app/mini_edge_snap.dart';
import 'package:duanju_app/music/platform_search.dart';
import 'package:duanju_app/sync/sync_service.dart';
import 'package:duanju_app/sync/webdav_client.dart';
import 'package:duanju_app/ui/settings/settings_sections.dart';
import 'package:duanju_app/ui/settings/sync_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

SettingsSearchEntry _entry(String title) => settingsSearchIndex.firstWhere(
  (entry) => entry.title == tr(title),
  orElse: () => throw StateError('索引缺项：$title'),
);

class _MemoryPasswordStore implements SyncPasswordStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String password) async => value = password;

  @override
  Future<void> delete() async => value = null;
}

class _MemoryTransport implements SyncTransport {
  String? content;

  @override
  Future<SyncRemoteData?> fetch({Future<void>? cancelSignal}) async {
    final value = content;
    return value == null ? null : SyncRemoteData(value, etag: '"v1"');
  }

  @override
  Future<void> store(
    String value, {
    String? ifMatch,
    bool createOnly = false,
    Future<void>? cancelSignal,
  }) async {
    content = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('同步卡 remoteCorrupt 入口异步插入：其后 tile 焦点不换位变身', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await openStore();
    final transport = _MemoryTransport();
    final service = SyncService(
      passwordStore: _MemoryPasswordStore(),
      transportFactory: (_, _, _) => transport,
    );
    addTearDown(service.dispose);
    await service.attach(store, moduleIds: () async => const ['hongguo']);
    await service.saveConfig(
      url: 'https://dav.example.com/dav/',
      username: 'user',
      password: 'secret',
    );
    expect(service.configured, isTrue);
    expect(service.remoteCorrupt, isFalse);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SyncSettingsCard(
              store: store,
              open: (_, _) {},
              service: service,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 全卡稳定 key 都在（损坏/冲突/补装入口未出现时其余先占位对位）。
    for (final key in const [
      'sync-webdav',
      'sync-auto',
      'sync-now',
      'sync-force-upload',
      'sync-force-download',
      'sync-migration',
      'sync-scope-note',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }
    expect(find.byKey(const ValueKey('sync-remote-corrupt')), findsNothing);

    // 焦点停在插入点之后的「强制下载覆盖本机」。
    final downloadTile = find.byKey(const ValueKey('sync-force-download'));
    final listTile = tester.widget<ListTile>(
      find.descendant(of: downloadTile, matching: find.byType(ListTile)),
    );
    listTile.focusNode!.requestFocus();
    await tester.pump();
    final focusedBefore = FocusManager.instance.primaryFocus;
    expect(focusedBefore, same(listTile.focusNode));

    // 云端文件损坏：同步失败后损坏入口异步插入到强制下载上方。
    transport.content = 'not json at all';
    await service.syncNow();
    await tester.pump();
    expect(service.remoteCorrupt, isTrue);
    expect(find.byKey(const ValueKey('sync-remote-corrupt')), findsOneWidget);
    // 焦点节点与所在 tile 都没变身成新插入的损坏入口。
    expect(FocusManager.instance.primaryFocus, same(focusedBefore));
    Key? focusedKey;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
      element,
    ) {
      if (element.widget.key is ValueKey) {
        focusedKey = element.widget.key;
        return false;
      }
      return true;
    });
    expect(focusedKey, const ValueKey('sync-force-download'));
    await tester.pump(const Duration(milliseconds: 500));
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('平台搜索上限：搜索 4MB，歌单详情 16MB 不误杀大歌单', () async {
    expect(PlatformSearch.maxJsonBytes, 4 * 1024 * 1024);
    expect(PlatformSearch.playlistMaxJsonBytes, 16 * 1024 * 1024);
    // 超过搜索上限、未超歌单上限的响应：歌单口径放行。
    final big = List<int>.filled(PlatformSearch.maxJsonBytes + 1, 0);
    final collected = await PlatformSearch.collectJsonBytesLimited(
      Stream.fromIterable([big]),
      maxBytes: PlatformSearch.playlistMaxJsonBytes,
    );
    expect(collected.length, big.length);
    // 同一响应按搜索口径仍拒绝；超歌单上限也拒绝。
    await expectLater(
      PlatformSearch.collectJsonBytesLimited(Stream.fromIterable([big])),
      throwsStateError,
    );
    await expectLater(
      PlatformSearch.collectJsonBytesLimited(
        Stream.fromIterable([
          List<int>.filled(PlatformSearch.playlistMaxJsonBytes + 1, 0),
        ]),
        maxBytes: PlatformSearch.playlistMaxJsonBytes,
      ),
      throwsStateError,
    );
  });

  test('mini 贴边 reset：贴边暂停中先恢复播放，重复 reset 不重复 play', () async {
    SharedPreferences.setMockInitialValues({
      'miniEdgeSnap': true,
      'miniEdgePause': true,
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final commands = <MediaCommand>[];
    final owner = Object();
    MediaControls.instance.track(owner, true, (command, _) {
      commands.add(command);
    });
    addTearDown(() => MediaControls.instance.release(owner));
    miniEdgeSnap.value = true;
    miniEdgePause.value = true;
    addTearDown(() {
      miniEdgeSnap.value = false;
      miniEdgePause.value = false;
    });

    // 贴边隐藏触发暂停。
    handleMiniEdgeCall(const MethodCall('miniEdgeHidden', true));
    expect(commands, [MediaCommand.pause]);

    await resetMiniEdgeSnap();
    expect(commands, [MediaCommand.pause, MediaCommand.play]);
    expect(miniEdgeSnap.value, isFalse);
    expect(miniEdgePause.value, isFalse);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.containsKey('miniEdgeSnap'), isFalse);
    expect(preferences.containsKey('miniEdgePause'), isFalse);

    // 标记已清：再 reset / 隐藏解除都不重复 play。
    await resetMiniEdgeSnap();
    handleMiniEdgeCall(const MethodCall('miniEdgeHidden', false));
    expect(commands, [MediaCommand.pause, MediaCommand.play]);
  });

  test('mini 贴边原生调用超时不堵队列', () async {
    expect(miniEdgeSnapApplyTimeout, const Duration(seconds: 2));
    final never = Completer<void>();
    // 原生侧永不回话：超时后正常返回（不抛、不挂死）。
    await applyMiniEdgeSnapCall(
      () => never.future,
      timeout: const Duration(milliseconds: 10),
    );
    // 报错同样吞掉。
    await applyMiniEdgeSnapCall(() async => throw StateError('boom'));
  });

  test('设置搜索：翻译站源内容仅英文且支持端侧翻译时可见', () {
    final entry = _entry('翻译站源内容');
    bool visible({bool? english, bool? supported}) =>
        settingsSearchEntryVisible(
          entry,
          television: false,
          englishActiveOverride: english,
          translationSupportedOverride: supported,
        );
    expect(visible(english: true, supported: true), isTrue);
    expect(visible(english: true, supported: false), isFalse);
    expect(visible(english: false, supported: true), isFalse);
    expect(visible(english: false, supported: false), isFalse);
    // 生产判据（不注入）：测试宿主为桌面平台且中文界面，
    // 与 appearance_settings 同条件应不可见。
    expect(englishActive, isFalse);
    expect(settingsSearchEntryVisible(entry, television: true), isFalse);
    expect(settingsSearchEntryVisible(entry, television: false), isFalse);
  });

  test('设置搜索：听书模式 Windows/Linux 的 TV 形态不可见', () {
    final entry = _entry('听书模式');
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        settingsSearchEntryVisible(entry, television: true),
        isFalse,
        reason: '$platform TV',
      );
      expect(
        settingsSearchEntryVisible(entry, television: false),
        isTrue,
        reason: '$platform 非 TV',
      );
    }
    // 后台切换可用的平台 TV 形态照样有听书开关。
    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        settingsSearchEntryVisible(entry, television: true),
        isTrue,
        reason: '$platform TV',
      );
    }
  });

  test('pureBlack 旧键启动清掉、不进备份、旧备份导入不写回', () async {
    final files = MemoryFiles();
    files.contents['users.json'] = jsonEncode({
      'profiles': [
        const LocalProfile(id: 'default', name: '管理员', admin: true).toJson(),
      ],
      'active': 'default',
    });
    files.contents['settings.json'] = jsonEncode({
      'pureBlack': true,
      'v3Ui': false,
      'themeMode': 'dark',
    });
    final store = await openStore({}, null, files);
    // v3 恒开、纯黑恒关：现行界面不受旧键影响。
    expect(store.v3Ui, isTrue);
    expect(store.pureBlack, isFalse);
    final onDisk =
        jsonDecode(files.contents['settings.json']!) as Map<String, dynamic>;
    expect(onDisk, isNot(contains('pureBlack')), reason: '启动迁移清键落盘');
    expect(onDisk['themeMode'], 'dark', reason: '其他设置不动');

    // 导出不带纯黑；setter 不再把幽灵键写回来。
    await store.setPureBlack(true);
    expect(store.pureBlack, isFalse);
    final exported =
        jsonDecode(await store.exportBackup()) as Map<String, dynamic>;
    expect(exported, isNot(contains('pureBlack')));

    // 旧备份带 pureBlack=true 导入：不写回 settings.json。
    exported['pureBlack'] = true;
    await store.importBackup(jsonEncode(exported));
    expect(store.pureBlack, isFalse);
    final afterImport =
        jsonDecode(files.contents['settings.json']!) as Map<String, dynamic>;
    expect(afterImport, isNot(contains('pureBlack')));
    final reExported =
        jsonDecode(await store.exportBackup()) as Map<String, dynamic>;
    expect(reExported, isNot(contains('pureBlack')));
  });
}
