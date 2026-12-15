import 'package:duanju_app/app_permissions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];
  var granted = <String, bool>{'notifications': false, 'storage': false};
  var denyRequests = false;

  setUp(() {
    calls.clear();
    granted = {'notifications': false, 'storage': false};
    denyRequests = false;
    AppPermissions.debugSupportedOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppPermissions.channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'status':
              return granted;
            case 'request':
              final names = (call.arguments as Map)['names'] as List;
              if (!denyRequests) {
                for (final name in names) {
                  granted[name as String] = true;
                }
              }
              return granted;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    AppPermissions.debugSupportedOverride = null;
    AppPermissions.debugTelevisionOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppPermissions.channel, null);
  });

  List<MethodCall> requests() =>
      calls.where((call) => call.method == 'request').toList();

  test('status 按权限名解析', () async {
    granted = {'notifications': true, 'storage': false};
    final status = await AppPermissions.status();
    expect(status[AppPermission.notifications], isTrue);
    expect(status[AppPermission.storage], isFalse);
  });

  test('request 把权限名传给原生并回新状态', () async {
    final after = await AppPermissions.request([
      AppPermission.notifications,
      AppPermission.storage,
    ]);
    expect(calls.single.method, 'request');
    expect((calls.single.arguments as Map)['names'], [
      'notifications',
      'storage',
    ]);
    expect(after[AppPermission.notifications], isTrue);
    expect(after[AppPermission.storage], isTrue);
  });

  test('用时申请：首次追剧只申请通知且只弹一次', () async {
    SharedPreferences.setMockInitialValues({});
    denyRequests = true;
    expect(
      await AppPermissions.requestWhenNeeded(AppPermission.notifications),
      isFalse,
    );
    expect(requests(), hasLength(1));
    expect((requests().single.arguments as Map)['names'], ['notifications']);
    // 拒过之后再追剧/预约不再弹；存储还没用到，不申请。
    calls.clear();
    await AppPermissions.requestWhenNeeded(AppPermission.notifications);
    expect(requests(), isEmpty);
  });

  test('用时申请：进热加载才申请存储，与通知互不影响', () async {
    SharedPreferences.setMockInitialValues({});
    expect(
      await AppPermissions.requestWhenNeeded(AppPermission.storage),
      isTrue,
    );
    expect((requests().single.arguments as Map)['names'], ['storage']);
    calls.clear();
    await AppPermissions.requestWhenNeeded(AppPermission.notifications);
    expect((requests().single.arguments as Map)['names'], ['notifications']);
  });

  test('已授予不弹；旧版首启弹过的老用户不重弹', () async {
    SharedPreferences.setMockInitialValues({
      'permissions.startupRequested.v1': true,
    });
    await AppPermissions.requestWhenNeeded(AppPermission.notifications);
    await AppPermissions.requestWhenNeeded(AppPermission.storage);
    expect(requests(), isEmpty);

    SharedPreferences.setMockInitialValues({});
    granted = {'notifications': true, 'storage': true};
    expect(
      await AppPermissions.requestWhenNeeded(AppPermission.notifications),
      isTrue,
    );
    expect(requests(), isEmpty);
  });

  test('force：设置里主动打开提醒可再申请一次', () async {
    SharedPreferences.setMockInitialValues({
      'permissions.requested.notifications.v1': true,
    });
    expect(
      await AppPermissions.requestWhenNeeded(
        AppPermission.notifications,
        force: true,
      ),
      isTrue,
    );
    expect(requests(), hasLength(1));
  });
  test('TV 不弹权限框：只回状态且不落已申请标记', () async {
    SharedPreferences.setMockInitialValues({});
    AppPermissions.debugTelevisionOverride = true;
    expect(
      await AppPermissions.requestWhenNeeded(AppPermission.notifications),
      isFalse,
    );
    expect(
      await AppPermissions.requestWhenNeeded(
        AppPermission.storage,
        force: true,
      ),
      isFalse,
    );
    await AppPermissions.request([AppPermission.notifications]);
    expect(requests(), isEmpty);
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getBool('permissions.requested.notifications.v1'),
      isNull,
    );
    // 切回手机形态后用时申请照常弹。
    AppPermissions.debugTelevisionOverride = false;
    expect(
      await AppPermissions.requestWhenNeeded(AppPermission.notifications),
      isTrue,
    );
    expect(requests(), hasLength(1));
  });
}
