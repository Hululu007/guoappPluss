import 'dart:convert';

import 'package:duanju_app/lan_util.dart';
import 'package:duanju_app/ui/player/television_player_page.dart'
    show nearestMenuIndex;
import 'package:duanju_app/ui/settings/backup_actions.dart'
    show backupFallbackNeeded;
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('lan addresses prefer home wifi over vpn ranges', () {
    expect(
      sortLanAddresses(['8.8.8.8', '10.8.0.2', '192.168.1.8', '172.20.0.3']),
      ['192.168.1.8', '10.8.0.2', '172.20.0.3', '8.8.8.8'],
    );
  });

  test('backup fallback only for tv or picker failure, not cancel', () {
    expect(
      backupFallbackNeeded(television: false, pickerFailed: false),
      isFalse,
    );
    expect(
      backupFallbackNeeded(television: true, pickerFailed: false),
      isTrue,
    );
    expect(
      backupFallbackNeeded(television: false, pickerFailed: true),
      isTrue,
    );
  });

  test('tv menu focus lands on nearest preset for custom values', () {
    // 倍速档位倒序：自定义 1.03 最近 1.0，不是第一档 3.0。
    expect(nearestMenuIndex([3.0, 2.0, 1.5, 1.25, 1.1, 1.0, 0.75, 0.5], 1.03), 5);
    expect(nearestMenuIndex([0, 30, 50, 80, 100], 65), 2);
  });

  test('cross-device import preserves local display mode', () async {
    final tv = await openStore();
    await tv.setDisplayMode('television');
    final phone = await openStore();
    await phone.setDisplayMode('phone');
    final backup = await phone.exportBackup();
    await tv.importBackup(backup, preserveDisplayMode: true);
    expect(tv.displayMode, 'television');
    // 普通恢复仍按备份形态。
    await tv.importBackup(backup);
    expect(tv.displayMode, 'phone');
  });

  test('malformed backup reports chinese format error', () async {
    final store = await openStore();
    expect(
      () => store.validateBackup(jsonEncode({'schema': 1, 'app': 'zhenguojian'})),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('备份'),
        ),
      ),
    );
    expect(
      () => store.validateBackup('not json'),
      throwsA(isA<FormatException>()),
    );
  });
}
