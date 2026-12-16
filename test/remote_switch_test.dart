import 'package:duanju_app/remote_switch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('parseRemoteSwitch 防误关', () {
    test('明确 enabled=false 才停用并带 message', () {
      final verdict = parseRemoteSwitch(
        {'enabled': false, 'message': '维护中'},
        currentVersion: '2.5.62',
      );
      expect(verdict?.blocked, isTrue);
      expect(verdict?.message, '维护中');
    });

    test('enabled=true 放行', () {
      final verdict = parseRemoteSwitch(
        {'enabled': true},
        currentVersion: '2.5.62',
      );
      expect(verdict?.blocked, isFalse);
    });

    test('字段缺失/类型错/非对象一律无结论（放行口径）', () {
      for (final bad in [
        <String, Object?>{},
        {'enabled': 'false'},
        {'enabled': 0},
        {'message': '只有文案'},
        'false',
        42,
        null,
        [false],
      ]) {
        expect(
          parseRemoteSwitch(bad, currentVersion: '2.5.62'),
          isNull,
          reason: '$bad',
        );
      }
    });

    test('minVersion 低于才停用，达标/格式错不拦', () {
      expect(
        parseRemoteSwitch(
          {'enabled': true, 'minVersion': '2.6.0'},
          currentVersion: '2.5.62',
        )?.blocked,
        isTrue,
      );
      expect(
        parseRemoteSwitch(
          {'enabled': true, 'minVersion': '2.5.62'},
          currentVersion: '2.5.62',
        )?.blocked,
        isFalse,
      );
      expect(
        parseRemoteSwitch(
          {'enabled': true, 'minVersion': '不是版本'},
          currentVersion: '2.5.62',
        )?.blocked,
        isFalse,
      );
      // 当前版本探不到时不拿 minVersion 误杀。
      expect(
        parseRemoteSwitch(
          {'enabled': true, 'minVersion': '9.9.9'},
          currentVersion: '',
        )?.blocked,
        isFalse,
      );
    });

    test('message 限长、非字符串退回空', () {
      final verdict = parseRemoteSwitch(
        {'enabled': false, 'message': 'x' * 1000},
        currentVersion: '2.5.62',
      );
      expect(verdict?.message.length, 300);
      expect(
        parseRemoteSwitch(
          {'enabled': false, 'message': 123},
          currentVersion: '2.5.62',
        )?.message,
        '',
      );
    });
  });

  group('compareAppVersions', () {
    test('逐段比较、缺段补零、忽略构建号', () {
      expect(compareAppVersions('2.5.62', '2.5.61'), 1);
      expect(compareAppVersions('2.5', '2.5.0'), 0);
      expect(compareAppVersions('2.5.62+256', '2.5.62'), 0);
      expect(compareAppVersions('2.10.0', '2.9.9'), 1);
      expect(compareAppVersions('abc', '2.5.62'), isNull);
      expect(compareAppVersions('', '2.5.62'), isNull);
    });
  });

  group('RemoteSwitch.check 合并与缓存', () {
    Future<SharedPreferences> prefs() async {
      SharedPreferences.setMockInitialValues({});
      return SharedPreferences.getInstance();
    }

    test('双源一停用一放行且无 revision：恢复优先防旧 CDN 误杀', () async {
      final verdict = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: await prefs(),
        fetcher: (url) async => url.host.contains('github.io')
            ? '{"enabled":true}'
            : '{"enabled":false,"message":"停"}',
      );
      expect(verdict.blocked, isFalse);
    });

    test('双源都带 revision：以最新为准', () async {
      final restored = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: await prefs(),
        fetcher: (url) async => url.host.contains('github.io')
            ? '{"enabled":true,"revision":200}'
            : '{"enabled":false,"revision":100,"message":"旧停用"}',
      );
      expect(restored.blocked, isFalse);
      expect(restored.revision, 200);

      final stopped = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: await prefs(),
        fetcher: (url) async => url.host.contains('github.io')
            ? '{"enabled":true,"revision":100}'
            : '{"enabled":false,"revision":200,"message":"新停用"}',
      );
      expect(stopped.blocked, isTrue);
      expect(stopped.message, '新停用');
      expect(stopped.revision, 200);
    });

    test('一源缺 revision 时不拿另一源旧 revision 误杀恢复', () async {
      final verdict = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: await prefs(),
        fetcher: (url) async => url.host.contains('github.io')
            ? '{"enabled":true}'
            : '{"enabled":false,"revision":999,"message":"旧停用"}',
      );
      expect(verdict.blocked, isFalse);
    });

    test('双源不一致恢复优先并立即清停用缓存', () async {
      final store = await prefs();
      final t0 = DateTime(2026, 12, 16, 8);
      final blocked = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0,
        fetcher: (_) async => '{"enabled":false,"message":"维护"}',
      );
      expect(blocked.blocked, isTrue);
      final restored = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(const Duration(minutes: 5)),
        fetcher: (url) async => url.host.contains('github.io')
            ? '{"enabled":true}'
            : '{"enabled":false,"message":"旧缓存停用"}',
      );
      expect(restored.blocked, isFalse);
      final offline = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(const Duration(minutes: 10)),
        fetcher: (_) async => null,
      );
      expect(offline.blocked, isFalse);
    });

    test('离线/格式错/空响应一律放行', () async {
      for (final body in [null, '', '不是JSON', '{"foo":1}', '[]']) {
        final verdict = await RemoteSwitch.check(
          currentVersion: '2.5.62',
          preferences: await prefs(),
          fetcher: (_) async => body,
        );
        expect(verdict.blocked, isFalse, reason: '$body');
      }
      final thrown = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: await prefs(),
        fetcher: (_) async => throw const Socketish(),
      );
      expect(thrown.blocked, isFalse);
    });

    test('明确停用后离线仍停用（缓存），恢复放行清缓存', () async {
      final store = await prefs();
      final t0 = DateTime(2026, 12, 16, 8);
      final blocked = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0,
        fetcher: (_) async => '{"enabled":false,"message":"维护"}',
      );
      expect(blocked.blocked, isTrue);
      // 断网重启：缓存未过期，仍停用，防断网绕过。
      final offline = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(const Duration(hours: 1)),
        fetcher: (_) async => null,
      );
      expect(offline.blocked, isTrue);
      expect(offline.fromCache, isTrue);
      expect(offline.message, '维护');
      // 开关恢复后在线重启：明确放行并清缓存。
      final restored = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(const Duration(hours: 2)),
        fetcher: (_) async => '{"enabled":true}',
      );
      expect(restored.blocked, isFalse);
      // 缓存已清：再离线也不停用。
      final after = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(const Duration(hours: 3)),
        fetcher: (_) async => null,
      );
      expect(after.blocked, isFalse);
    });

    test('停用缓存过期后离线放行（误关不无限停用）', () async {
      final store = await prefs();
      final t0 = DateTime(2026, 12, 16, 8);
      await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0,
        fetcher: (_) async => '{"enabled":false}',
      );
      final verdict = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0.add(RemoteSwitch.cacheTtl + const Duration(minutes: 1)),
        fetcher: (_) async => null,
      );
      expect(verdict.blocked, isFalse);
    });

    test('minVersion 缓存升级达标后离线不误拦', () async {
      final store = await prefs();
      final t0 = DateTime(2026, 12, 16, 8);
      final blocked = await RemoteSwitch.check(
        currentVersion: '2.5.62',
        preferences: store,
        now: t0,
        fetcher: (_) async => '{"enabled":true,"minVersion":"2.6.0"}',
      );
      expect(blocked.blocked, isTrue);
      final upgraded = await RemoteSwitch.check(
        currentVersion: '2.6.0',
        preferences: store,
        now: t0.add(const Duration(hours: 1)),
        fetcher: (_) async => null,
      );
      expect(upgraded.blocked, isFalse);
    });
  });

  testWidgets('停用页全屏文案+重新检查按钮自动聚焦（TV 遥控可达）', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      RemoteSwitchBlockedApp(
        message: '维护中，请稍后再试',
        version: '2.5.62',
        checking: false,
        onRetry: () => retries++,
      ),
    );
    expect(find.text('服务暂停'), findsOneWidget);
    expect(find.text('维护中，请稍后再试'), findsOneWidget);
    expect(find.text('重新检查'), findsOneWidget);
    // 自动聚焦：遥控确认键（回车）直接触发重新检查。
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(retries, 1);
  }, timeout: const Timeout(Duration(seconds: 90)));
}

class Socketish implements Exception {
  const Socketish();
}
