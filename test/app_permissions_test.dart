import 'package:duanju_app/app_permissions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];
  var granted = <String, bool>{
    'microphone': false,
    'notifications': true,
    'storage': false,
  };

  setUp(() {
    calls.clear();
    granted = {'microphone': false, 'notifications': true, 'storage': false};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppPermissions.channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'status':
              return granted;
            case 'request':
              final names = (call.arguments as Map)['names'] as List;
              for (final name in names) {
                granted[name as String] = true;
              }
              return granted;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppPermissions.channel, null);
  });

  test('status 按权限名解析', () async {
    final status = await AppPermissions.status();
    // 非安卓测试环境 supported=false 时全 true；安卓真机走通道解析。
    if (AppPermissions.supported) {
      expect(status[AppPermission.microphone], isFalse);
      expect(status[AppPermission.notifications], isTrue);
      expect(status[AppPermission.storage], isFalse);
    } else {
      expect(status.values.every((value) => value), isTrue);
    }
  });

  test('request 把权限名传给原生并回新状态', () async {
    final after = await AppPermissions.request([
      AppPermission.microphone,
      AppPermission.storage,
    ]);
    if (AppPermissions.supported) {
      expect(calls.single.method, 'request');
      expect((calls.single.arguments as Map)['names'], [
        'microphone',
        'storage',
      ]);
      expect(after[AppPermission.microphone], isTrue);
      expect(after[AppPermission.storage], isTrue);
    }
  });

  test('启动申请只弹一次，电视不弹', () async {
    SharedPreferences.setMockInitialValues({});
    await AppPermissions.requestOnStartupOnce(television: true);
    expect(calls, isEmpty);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('permissions.startupRequested.v1'), isNull);

    await AppPermissions.requestOnStartupOnce(television: false);
    if (AppPermissions.supported) {
      expect(preferences.getBool('permissions.startupRequested.v1'), isTrue);
      final requests = calls.where((call) => call.method == 'request');
      expect(requests, hasLength(1));
      expect((requests.single.arguments as Map)['names'], [
        'microphone',
        'notifications',
        'storage',
      ]);
      calls.clear();
      await AppPermissions.requestOnStartupOnce(television: false);
      expect(calls.where((call) => call.method == 'request'), isEmpty);
    }
  });

  test('语音错误码翻成人话', () {
    expect(SpeechInput.errorMessage(7), contains('没听清'));
    expect(SpeechInput.errorMessage(9), contains('麦克风权限'));
    expect(SpeechInput.errorMessage(2), contains('连不上'));
    expect(SpeechInput.errorMessage(999), isNotEmpty);
  });
}
