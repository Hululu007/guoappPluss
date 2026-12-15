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

  test('新清单解析说明/大小/发布时间', () {
    final update = AppUpdate.fromJson({
      'available': true,
      'version': '2.6.0+260',
      'url': 'https://example.com/releases/tag/app-v2.6.0-260',
      'downloadUrl': 'https://example.com/app.apk',
      'size': 62825113,
      'sha256': 'abc',
      'notes': ['修复播放', '  新增热搜  ', ''],
      'publishedAt': '2026-12-15T08:40:12Z',
    });
    expect(update.version, '2.6.0+260');
    expect(update.size, 62825113);
    expect(update.notes, ['修复播放', '新增热搜']);
    expect(update.publishedAt, DateTime.utc(2026, 12, 15, 8, 40, 12));
    expect(formatUpdateSize(update.size), '59.9 MB');
    expect(formatUpdatePublishedAt(update.publishedAt), isNotEmpty);
  });

  test('旧清单缺新字段不崩、不编造说明与时间', () {
    final update = AppUpdate.fromJson({
      'available': true,
      'version': '2.5.56+250',
      'url': 'https://example.com/releases/tag/app-v2.5.56-250',
      'downloadUrl': 'https://example.com/app.apk',
      'size': 62825113,
      'sha256': 'abc',
    });
    expect(update.notes, isEmpty);
    expect(update.publishedAt, isNull);
    expect(formatUpdatePublishedAt(update.publishedAt), '');
    // 更旧的清单连 size 都没有：大小行隐藏。
    final older = AppUpdate.fromJson({
      'version': '2.0.0+100',
      'url': 'https://example.com/releases/tag/app-v2.0.0-100',
    });
    expect(older.size, 0);
    expect(formatUpdateSize(older.size), '');
    expect(older.downloadUrl, '');
  });

  test('清单字段形态异常时宽容退回空值', () {
    final update = AppUpdate.fromJson({
      'version': '2.6.0+260',
      'url': 'https://example.com/releases/tag/app-v2.6.0-260',
      'size': 'not-a-number',
      'notes': '- 第一条\n- 第二条\n\n普通行',
      'publishedAt': 'not-a-date',
    });
    expect(update.size, 0);
    expect(update.notes, ['第一条', '第二条', '普通行']);
    expect(update.publishedAt, isNull);
    expect(parseUpdateNotes(42), isEmpty);
    expect(parseUpdateNotes(['x' * 300]).single.length, 200);
    expect(
      parseUpdateNotes([for (var i = 0; i < 30; i++) '条目$i']).length,
      20,
    );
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
