import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/downloads/download_picker_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('下载选集默认预选', () {
    final episodes = [
      Episode({'id': '1', 'currentEpisode': 1}, 1),
      Episode({'id': '2', 'currentEpisode': 2, 'vip': true}, 2),
      Episode({'id': '3', 'currentEpisode': 3}, 3),
      Episode({'id': '4', 'currentEpisode': 4}, 4),
    ];

    test('预选全部未下载非 VIP 集', () {
      expect(defaultDownloadSelection(episodes, includeVip: false), {0, 2, 3});
    });

    test('已下载/下载中不预选，包含 VIP 时 VIP 一并预选', () {
      expect(
        defaultDownloadSelection(
          episodes,
          includeVip: true,
          downloaded: {0},
          downloading: {3},
        ),
        {1, 2},
      );
      expect(
        defaultDownloadSelection(
          episodes,
          includeVip: false,
          downloaded: {0, 2, 3},
        ),
        isEmpty,
      );
    });
  });

  group('[ ] 倍速步进', () {
    test('沿常规档位上下步进，到头不回绕', () {
      expect(steppedPlaybackSpeed(1.0, up: true), 1.1);
      expect(steppedPlaybackSpeed(1.0, up: false), 0.75);
      expect(steppedPlaybackSpeed(3.0, up: true), 3.0);
      expect(steppedPlaybackSpeed(0.5, up: false), 0.5);
    });

    test('自定义倍速跳到相邻档位', () {
      expect(steppedPlaybackSpeed(1.03, up: true), 1.1);
      expect(steppedPlaybackSpeed(1.03, up: false), 1.0);
    });
  });
}
