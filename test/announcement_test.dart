import 'package:duanju_app/announcement.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('解析公告', () {
    final a = parseAnnouncement({
      'revision': 123,
      'title': '重要公告',
      'body': '完全免费',
      'publishedAt': '2026-12-17',
    });
    expect(a?.revision, 123);
    expect(a?.title, '重要公告');
    expect(a?.isEmpty, isFalse);
  });

  test('无 revision 或格式错不弹', () {
    expect(parseAnnouncement({'title': 'x'}), isNull);
    expect(parseAnnouncement('nope'), isNull);
    expect(parseAnnouncement(null), isNull);
  });

  test('清空公告 isEmpty', () {
    final a = parseAnnouncement({'revision': 9, 'title': '', 'body': ''});
    expect(a?.isEmpty, isTrue);
  });

  test('双源取 revision 最大', () async {
    final latest = await Announcements.fetchLatest(
      fetcher: (uri) async => uri.host.contains('github.io')
          ? '{"revision":1,"title":"旧","body":"旧"}'
          : '{"revision":2,"title":"新","body":"新"}',
    );
    expect(latest?.title, '新');
  });
}
