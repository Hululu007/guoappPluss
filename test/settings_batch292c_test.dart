import 'dart:io';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/mini_edge_snap.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/settings/settings_sections.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

SettingsSearchEntry _entry(String title) => settingsSearchIndex.firstWhere(
  (entry) => entry.title == tr(title),
  orElse: () => throw StateError('索引缺项：$title'),
);

bool _visible(String title, {required bool television}) =>
    settingsSearchEntryVisible(_entry(title), television: television);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('search index drops ghost settings, keeps explore banner', () {
    final titles = [for (final entry in settingsSearchIndex) entry.title];
    // 现行界面无开关、不生效的两项不得再进索引（搜得到找不到）。
    expect(titles, isNot(contains(tr('纯黑深色模式'))));
    expect(titles, isNot(contains(tr('跟随系统取色'))));
    // 横幅开关已补进外观组，索引保留且全形态可见。
    expect(titles, contains(tr('发现页显示横幅卡片')));
    expect(_visible('发现页显示横幅卡片', television: true), isTrue);
    expect(_visible('发现页显示横幅卡片', television: false), isTrue);
  });

  test('tv-only entries hidden off tv, non-tv entries hidden on tv', () {
    for (final title in ['搜索用字母键盘', 'TV 详情背景虚化']) {
      expect(_visible(title, television: true), isTrue, reason: title);
      expect(_visible(title, television: false), isFalse, reason: title);
    }
    for (final title in [
      '在主页导航显示历史',
      '在主页显示模糊封面按钮',
      '模糊所有界面的封面',
      '开屏自动模糊封面',
      '模糊封面',
      '横屏视频也使用竖屏样式',
      '点开剧集直接播放（不进入详情页）',
    ]) {
      expect(_visible(title, television: true), isFalse, reason: title);
      expect(_visible(title, television: false), isTrue, reason: title);
    }
  });

  test('desktop and platform entries follow the host platform', () {
    // 窗口置顶走 desktopPlatform（可用 override 模拟桌面/手机）。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(_visible('窗口置顶', television: false), isTrue);
    expect(_visible('窗口置顶', television: true), isTrue);
    expect(_visible('快捷键', television: false), isTrue);
    expect(_visible('快捷键', television: true), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(_visible('窗口置顶', television: false), isFalse);
    expect(_visible('快捷键', television: false), isFalse);
    // Platform.* 不可 override：与宿主真实平台对账。
    expect(
      _visible('小窗置顶', television: false),
      Platform.isWindows,
    );
    expect(
      _visible('自动导出后删除 App 内副本', television: false),
      Platform.isAndroid,
    );
    expect(
      _visible('离开应用时自动小窗', television: false),
      Platform.isAndroid || Platform.isIOS,
    );
    expect(_visible('离开应用时自动小窗', television: true), isFalse);
    // 未列出的普通项恒可见。
    expect(_visible('默认倍速', television: true), isTrue);
    expect(_visible('默认倍速', television: false), isTrue);
  });

  test('danmaku block flag tolerates malformed json values', () {
    for (final bad in ['yes', 1, null]) {
      final preferences = PlaybackPreferences.fromJson({
        'danmakuBlockEnabled': bad,
      });
      expect(preferences.danmakuBlockEnabled, isTrue, reason: '$bad');
    }
    expect(
      PlaybackPreferences.fromJson(const {
        'danmakuBlockEnabled': false,
      }).danmakuBlockEnabled,
      isFalse,
    );
  });

  test('reset all clears sidebar, mini edge and module sort keys', () async {
    final store = await openStore();
    await store.setSideBarHidden(true);
    await store.preferences.setBool('miniEdgeSnap', true);
    await store.preferences.setBool('miniEdgePause', true);
    await store.preferences.setString('installedModuleSort', 'name');
    miniEdgeSnap.value = true;
    miniEdgePause.value = true;
    addTearDown(() {
      miniEdgeSnap.value = false;
      miniEdgePause.value = false;
    });

    await store.resetAllSettings();

    expect(store.sideBarHidden, isFalse);
    for (final key in [
      'sideBarHidden',
      'miniEdgeSnap',
      'miniEdgePause',
      'installedModuleSort',
    ]) {
      expect(store.preferences.containsKey(key), isFalse, reason: key);
    }
    // 内存通知器同步复位，不只删落盘键。
    expect(miniEdgeSnap.value, isFalse);
    expect(miniEdgePause.value, isFalse);
  });
}
