import 'package:duanju_app/app_update.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('注入的构建号优先且不截断，过 1000 不回绕', () {
    // 当前 2.4.0+188：注入值与旧 %1000 结果一致，展示/比较不变。
    expect(baseBuildNumber('2188', injected: 188), 188);
    expect(baseBuildNumber('188345', injected: 188), 188);
    // 构建号过 1000 后原样返回，不再 %1000 回绕成小号。
    expect(baseBuildNumber('3188', injected: 1188), 1188);
    expect(baseBuildNumber('', injected: 1188), 1188);
  });

  test('无注入时按平台解码旧编码', () {
    // Android 旧 split-per-abi 前缀剥离；现行包构建号本身原样。
    expect(
      baseBuildNumber('101', platform: TargetPlatform.android, injected: 0),
      101,
    );
    expect(
      baseBuildNumber('2101', platform: TargetPlatform.android, injected: 0),
      101,
    );
    expect(
      baseBuildNumber('4101', platform: TargetPlatform.android, injected: 0),
      101,
    );
    // iOS 预发布 base*1000+日序取商，不再把日序当构建号。
    expect(
      baseBuildNumber('188345', platform: TargetPlatform.iOS, injected: 0),
      188,
    );
    expect(
      baseBuildNumber('188', platform: TargetPlatform.iOS, injected: 0),
      188,
    );
    // 桌面端构建号原样，过 1000 不截断。
    expect(
      baseBuildNumber('1188', platform: TargetPlatform.windows, injected: 0),
      1188,
    );
    expect(baseBuildNumber('', injected: 0), 0);
    expect(baseBuildNumber('abc', injected: 0), 0);
  });

  test('展示版本号按需附加构建通道', () {
    expect(formatDisplayVersion('2.0.7', channel: ''), '2.0.7');
    expect(
      formatDisplayVersion(
        '2.0.7',
        channel: 'pre-release · 20261203 · 70c0876',
      ),
      '2.0.7 (pre-release · 20261203 · 70c0876)',
    );
    expect(formatDisplayVersion('', channel: 'pre-release'), '');
  });
}
