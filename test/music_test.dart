import 'package:duanju_app/music/music_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseLrc 解析时间标签与偏移', () {
    final lines = parseLrc(
      '[offset:500]\n[00:01.00]第一句\n[00:03.50][00:05.00]重复句\n[ti:标题]',
    );
    expect(lines.length, 3);
    expect(lines.first.time, const Duration(milliseconds: 1500));
    expect(lines.first.text, '第一句');
    expect(lines[1].time, const Duration(milliseconds: 4000));
    expect(lines[2].time, const Duration(milliseconds: 5500));
  });

  test('pickQuality 取不高于目标的最高档', () {
    expect(pickQuality('320k', ['128k', '320k', 'flac'], []), '320k');
    expect(pickQuality('flac', ['128k', '320k'], []), '320k');
    expect(pickQuality('128k', ['320k', 'flac'], []), '320k');
    expect(pickQuality('flac', ['128k', '320k', 'flac'], ['128k']), '128k');
    expect(pickQuality('320k', [], []), '320k');
  });

  test('MusicSong 序列化往返保留 musicInfo', () {
    const song = MusicSong(
      source: 'wy',
      name: '歌',
      singer: '歌手',
      musicInfo: {'songmid': 123, 'source': 'wy'},
    );
    final restored = MusicSong.fromJson(song.toJson());
    expect(restored.key, 'wy:123');
    expect(restored.musicInfo['songmid'], 123);
  });

  test('LxSourceScript 序列化往返保留来源地址', () {
    const script = LxSourceScript(
      id: 'abc',
      name: '长青SVIP音源',
      script: '// js',
      sourceUrl: 'https://example.com/changqing/latest.js',
      sources: {
        'kg': {
          'actions': ['musicUrl'],
          'qualitys': ['128k'],
        },
      },
    );
    final restored = LxSourceScript.fromJson(script.toJson());
    expect(restored.sourceUrl, script.sourceUrl);
    expect(restored.supports('kg', 'musicUrl'), isTrue);
    // 旧数据无 sourceUrl 时按空处理，不崩。
    expect(
      LxSourceScript.fromJson({'id': 'x', 'script': ''}).sourceUrl,
      '',
    );
  });
}
