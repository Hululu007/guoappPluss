import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('detail parses play lines, chapters stay default line', () {
    final detail = DramaDetail.fromJson({
      'drama': {'id': 'catvod-demo:demo-01', 'title': '演示剧'},
      'chapters': [
        {'id': 'a1', 'title': '第1集', 'currentEpisode': 1},
      ],
      'playLines': [
        {
          'id': '主要线',
          'name': '主要线',
          'chapters': [
            {'id': 'a1', 'title': '第1集', 'currentEpisode': 1},
            {'id': 'a2', 'title': '第2集', 'currentEpisode': 2},
          ],
        },
        {
          'id': '备用线',
          'name': '备用线',
          'chapters': [
            {'id': 'b1', 'title': '第1集', 'currentEpisode': 1},
          ],
        },
      ],
    });
    expect(detail.playLines.length, 2);
    expect(detail.lineId, '主要线');
    expect(detail.episodes.length, 1);
    expect(detail.playLines[1].episodes.single.id, 'b1');
  });

  test('single line detail hides switching', () {
    final detail = DramaDetail.fromJson({
      'drama': {'id': 'hongguo:1', 'title': '剧'},
      'chapters': [
        {'id': 'a1', 'title': '第1集', 'currentEpisode': 1},
      ],
    });
    expect(detail.playLines, isEmpty);
  });
}
