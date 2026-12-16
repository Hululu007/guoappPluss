import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'app_device.dart';
import 'app_language.dart';
import 'core_bridge.dart';
import 'media_pipeline.dart';
import 'models.dart';

String episodeRanges(List<int> numbers) {
  final parts = <String>[];
  for (var i = 0; i < numbers.length; i++) {
    final start = numbers[i];
    while (i + 1 < numbers.length && numbers[i + 1] == numbers[i] + 1) {
      i++;
    }
    parts.add(start == numbers[i] ? '$start' : '$start-${numbers[i]}');
  }
  return parts.join(tr('、'));
}

String safeFileName(String title) {
  final name = title
      .replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*]'), '_')
      .trim();
  return name.isEmpty ? tr('未命名') : name;
}

String mergeFileName(String title, List<int> numbers) {
  final ranges = episodeRanges(numbers);
  final episodes = ranges.length <= 40
      ? tr('第{0}集', [ranges])
      : tr('第{0}-{1}集等{2}集', [numbers.first, numbers.last, numbers.length]);
  return '${safeFileName(title)} $episodes.mp4';
}

String _normalizeSar(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty || text == '0:1' ? '1:1' : text;
}

String _videoSignature(MediaProbe probe) {
  // profile/pix_fmt 抖动（High 缺失、yuvj420p 与 yuv420p 同图）
  // 不算格式不同，防一集抖动触发全季重编码。
  final pix = '${probe.video['pix_fmt'] ?? ''}';
  return [
    probe.video['codec_name'],
    probe.video['width'],
    probe.video['height'],
    pix == 'yuvj420p' ? 'yuv420p' : pix,
    _normalizeSar(probe.video['sample_aspect_ratio']),
  ].join('|');
}

Map<String, dynamic> _audioStream(MediaProbe probe) => probe.streams.firstWhere(
  (stream) => stream['codec_type'] == 'audio',
  orElse: () => {},
);

String _audioSignature(Map<String, dynamic> audio) {
  if (audio.isEmpty) return '';
  return [
    for (final key in const [
      'codec_name',
      'profile',
      'sample_rate',
      'channels',
    ])
      audio[key],
  ].join('|');
}

int _positiveInt(Object? value, int fallback) {
  final parsed = int.tryParse('${value ?? ''}'.trim());
  return parsed != null && parsed > 0 ? parsed : fallback;
}

bool _isAacLc(Map<String, dynamic> audio) =>
    audio['codec_name'] == 'aac' && audio['profile'] == 'LC';

({int sampleRate, int channels}) _pickAudioTarget(
  List<Map<String, dynamic>> streams,
) {
  final preferred = streams.where(_isAacLc).toList();
  final source = preferred.isNotEmpty ? preferred : streams;
  final counts = <({int sampleRate, int channels}), int>{};
  for (final audio in source) {
    final target = (
      sampleRate: _positiveInt(audio['sample_rate'], 44100),
      channels: _positiveInt(audio['channels'], 2),
    );
    counts[target] = (counts[target] ?? 0) + 1;
  }
  var best = (sampleRate: 44100, channels: 2);
  var maxCount = -1;
  counts.forEach((target, count) {
    if (count > maxCount) {
      best = target;
      maxCount = count;
    }
  });
  return best;
}

double _parseFps(Object? value) {
  final text = '${value ?? ''}'.trim();
  final parts = text.split('/');
  if (parts.length == 2) {
    final num = double.tryParse(parts[0]) ?? 0;
    final den = double.tryParse(parts[1]) ?? 0;
    if (num > 0 && den > 0) return num / den;
  }
  return double.tryParse(text) ?? 0;
}

bool _rotated(Map<String, dynamic> video) {
  final side = video['side_data_list'];
  if (side is List) {
    for (final entry in side.whereType<Map>()) {
      final rotation = int.tryParse('${entry['rotation'] ?? ''}') ?? 0;
      if (rotation % 180 != 0) return true;
    }
  }
  final tags = video['tags'];
  if (tags is Map) {
    final rotation = int.tryParse('${tags['rotate'] ?? ''}') ?? 0;
    if (rotation % 180 != 0) return true;
  }
  return false;
}

int _even(int value) => value < 2 ? 2 : value - value % 2;

({int width, int height}) _capSize(int width, int height, int maxEdge) {
  final edge = width > height ? width : height;
  if (edge <= maxEdge) return (width: _even(width), height: _even(height));
  final scale = maxEdge / edge;
  return (
    width: _even((width * scale).round()),
    height: _even((height * scale).round()),
  );
}

String _concatLine(String file) {
  if (file.contains('\n') || file.contains('\r')) {
    throw AppFailure(tr('文件路径不能包含换行'));
  }
  return "file '${file.replaceAll("'", "'\\''")}'";
}

class DownloadMerge extends ChangeNotifier {
  DownloadMerge(this.repository, {MediaExecutor? executor})
    : executor = executor ?? FFmpegExecutor();

  final AppRepository repository;
  final MediaExecutor executor;
  String status = tr('读取分集');
  double? progress;
  String fileName = '';
  final _files = <String>[];
  final _durations = <double>[];
  final _audioNormalize = <int>[];
  final _probes = <MediaProbe>[];
  final _videoTranscode = <int>{};
  final _silent = <int>{};
  int _targetWidth = 720;
  int _targetHeight = 1280;
  double _targetFps = 30;
  int _timescale = 0;
  bool _forcedAll = false;
  int _audioSampleRate = 44100;
  int _audioChannels = 2;
  double _duration = 0;
  bool _cancelled = false, _disposed = false;

  bool get cancelled => _cancelled;

  static List<String> arguments(
    String list,
    String output, {
    required bool faststart,
  }) => [
    '-f',
    'concat',
    '-safe',
    '0',
    '-i',
    list,
    '-map',
    '0:v:0',
    '-map',
    '0:a:0?',
    '-c',
    'copy',
    if (faststart) ...['-movflags', '+faststart'],
    '-f',
    'mp4',
    output,
  ];

  static List<String> normalizeAudioArguments(
    String input,
    String output, {
    required int sampleRate,
    required int channels,
  }) => [
    '-i',
    input,
    '-map',
    '0:v:0',
    '-map',
    '0:a:0',
    '-c:v',
    'copy',
    '-c:a',
    'aac',
    '-profile:a',
    'aac_low',
    '-ar',
    '$sampleRate',
    '-ac',
    '$channels',
    '-f',
    'mp4',
    output,
  ];

  /// 强制合并：格式不一致的集转码到统一规格（H.264/yuv420p/AAC-LC），
  /// 缩放补边保比例，帧率统一；低内存降分辨率上限与线程防卡死。
  static List<String> transcodeArguments(
    String input,
    String output, {
    required int width,
    required int height,
    required double fps,
    required int sampleRate,
    required int channels,
    bool silent = false,
    double duration = 0,
    bool lowMemory = false,
    int timescale = 0,
    int bitrate = 0,
    bool audioCopy = false,
  }) {
    final fpsText = fps == fps.roundToDouble()
        ? '${fps.round()}'
        : fps.toStringAsFixed(3);
    final gop = (fps * 2).round().clamp(24, 120);
    return [
      '-i',
      input,
      if (silent) ...[
        '-f',
        'lavfi',
        '-i',
        'anullsrc=channel_layout=stereo:sample_rate=$sampleRate',
      ],
      '-map',
      '0:v:0',
      '-map',
      silent ? '1:a:0' : '0:a:0',
      '-vf',
      'scale=$width:$height:force_original_aspect_ratio=decrease:flags=${lowMemory ? 'bilinear' : 'lanczos'},'
          'pad=$width:$height:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=$fpsText,format=yuv420p',
      '-c:v',
      'libx264',
      '-preset',
      lowMemory ? 'ultrafast' : 'veryfast',
      '-crf',
      lowMemory ? '20' : '18',
      // 保原码率档：CRF 保清晰度，maxrate 封顶防体积暴涨。
      if (bitrate > 0) ...[
        '-maxrate',
        '${(bitrate * 3) ~/ 2}',
        '-bufsize',
        '${bitrate * 3}',
      ],
      '-profile:v',
      'high',
      '-pix_fmt',
      'yuv420p',
      '-r',
      fpsText,
      '-g',
      '$gop',
      '-keyint_min',
      '$gop',
      '-sc_threshold',
      '0',
      '-threads',
      lowMemory ? '2' : '4',
      if (timescale > 0) ...['-video_track_timescale', '$timescale'],
      if (audioCopy && !silent) ...[
        '-c:a',
        'copy',
      ] else ...[
        '-af',
        'aresample=async=1000:first_pts=0',
        '-c:a',
        'aac',
        '-profile:a',
        'aac_low',
        '-ar',
        '$sampleRate',
        '-ac',
        '$channels',
      ],
      if (silent && duration > 0) ...['-t', duration.toStringAsFixed(3)],
      if (silent && duration <= 0) '-shortest',
      '-f',
      'mp4',
      output,
    ];
  }

  /// 无音轨集补静音轨（画面无损拷贝），与有声集统一后合并。
  static List<String> silentAudioArguments(
    String input,
    String output, {
    required int sampleRate,
    required int channels,
    double duration = 0,
  }) => [
    '-i',
    input,
    '-f',
    'lavfi',
    '-i',
    'anullsrc=channel_layout=stereo:sample_rate=$sampleRate',
    '-map',
    '0:v:0',
    '-map',
    '1:a:0',
    '-c:v',
    'copy',
    '-c:a',
    'aac',
    '-profile:a',
    'aac_low',
    '-ar',
    '$sampleRate',
    '-ac',
    '$channels',
    if (duration > 0) ...['-t', duration.toStringAsFixed(3)],
    if (duration <= 0) '-shortest',
    '-f',
    'mp4',
    output,
  ];

  Future<void> prepare(List<DownloadJob> selected) async {
    final jobs = List<DownloadJob>.of(selected)
      ..sort((a, b) => a.episode.number.compareTo(b.episode.number));
    final numbers = [for (final job in jobs) job.episode.number];
    if (jobs.length < 2) throw AppFailure(tr('至少选择 2 集'));
    fileName = mergeFileName(jobs.first.drama.title, numbers);
    final videoGroups = <String, List<int>>{};
    final audioGroups = <String, List<int>>{};
    final audioStreams = <Map<String, dynamic>>[];
    final withAudio = <int>[];
    final withoutAudio = <int>[];
    for (final job in jobs) {
      _check();
      final plan = await repository.localPlayback(job.drama, job.episode);
      if (plan == null || !plan.local) {
        throw AppFailure(tr('第 {0} 集没有完整的本地文件', [job.episode.number]));
      }
      final probe = await executor.probe(plan.url);
      final audio = _audioStream(probe);
      _files.add(plan.url);
      _probes.add(probe);
      _durations.add(probe.duration);
      _duration += probe.duration;
      audioStreams.add(audio);
      (videoGroups[_videoSignature(probe)] ??= []).add(job.episode.number);
      (audioGroups[_audioSignature(audio)] ??= []).add(job.episode.number);
      if (audio.isEmpty) {
        withoutAudio.add(job.episode.number);
      } else {
        withAudio.add(job.episode.number);
      }
      progress = _files.length / jobs.length;
      _notify();
    }
    _check();
    // 强制合并（傻瓜式，用户不用选）：格式不一致不报错拒绝，
    // 少数集自动转码到多数集规格；多数集不是 H.264/yuv420p 时
    // 全集转码统一。无音轨集补静音轨，音频统一 AAC-LC。
    final majority = videoGroups.entries.reduce(
      (a, b) => b.value.length > a.value.length ? b : a,
    );
    final majorityProbe = _probes[numbers.indexOf(majority.value.first)];
    _targetWidth = _positiveInt(majorityProbe.video['width'], 0);
    _targetHeight = _positiveInt(majorityProbe.video['height'], 0);
    if (_targetWidth == 0 || _targetHeight == 0) {
      for (final probe in _probes) {
        final w = _positiveInt(probe.video['width'], 0);
        final h = _positiveInt(probe.video['height'], 0);
        if (w * h > _targetWidth * _targetHeight) {
          _targetWidth = w;
          _targetHeight = h;
        }
      }
    }
    if (_targetWidth == 0 || _targetHeight == 0) {
      _targetWidth = 720;
      _targetHeight = 1280;
    }
    _targetWidth = _even(_targetWidth);
    _targetHeight = _even(_targetHeight);
    final fps = _parseFps(majorityProbe.video['avg_frame_rate']) > 0
        ? _parseFps(majorityProbe.video['avg_frame_rate'])
        : _parseFps(majorityProbe.video['r_frame_rate']);
    _targetFps = fps > 0 ? fps.clamp(12, 60).toDouble() : 30;
    final timeBase = '${majorityProbe.video['time_base'] ?? ''}'.split('/');
    if (timeBase.length == 2) {
      _timescale = _positiveInt(timeBase[1], 0);
    }
    if (_probes.any((probe) => _rotated(probe.video))) {
      // 有旋转元数据时拷贝合并显示方向不一致，全集转码统一（自动旋转）。
      if (_rotated(majorityProbe.video)) {
        final swap = _targetWidth;
        _targetWidth = _targetHeight;
        _targetHeight = swap;
      }
      _videoTranscode.addAll([for (var i = 0; i < numbers.length; i++) i]);
      final capped = _capSize(
        _targetWidth,
        _targetHeight,
        AppDevice.lowMemory ? 1280 : 1920,
      );
      _targetWidth = capped.width;
      _targetHeight = capped.height;
    } else if (videoGroups.length > 1) {
      final majorityCodec = '${majorityProbe.video['codec_name'] ?? ''}';
      final majorityPix = '${majorityProbe.video['pix_fmt'] ?? ''}';
      if (majorityCodec == 'h264' &&
          (majorityPix == 'yuv420p' || majorityPix == 'yuvj420p') &&
          _positiveInt(majorityProbe.video['width'], 0) == _targetWidth &&
          _positiveInt(majorityProbe.video['height'], 0) == _targetHeight) {
        for (var i = 0; i < numbers.length; i++) {
          if (!majority.value.contains(numbers[i])) _videoTranscode.add(i);
        }
      } else {
        _videoTranscode.addAll([for (var i = 0; i < numbers.length; i++) i]);
        final capped = _capSize(
          _targetWidth,
          _targetHeight,
          AppDevice.lowMemory ? 1280 : 1920,
        );
        _targetWidth = capped.width;
        _targetHeight = capped.height;
      }
    }
    if (withAudio.isNotEmpty && withoutAudio.isNotEmpty) {
      for (final number in withoutAudio) {
        _silent.add(numbers.indexOf(number));
      }
    }
    if (withAudio.isNotEmpty) {
      final target = _pickAudioTarget([
        for (final audio in audioStreams)
          if (audio.isNotEmpty) audio,
      ]);
      _audioSampleRate = target.sampleRate;
      _audioChannels = target.channels;
      for (var i = 0; i < audioStreams.length; i++) {
        if (audioGroups.length <= 1 && _silent.isEmpty) break;
        if (_silent.contains(i)) continue;
        final audio = audioStreams[i];
        final sameTarget =
            _isAacLc(audio) &&
            _positiveInt(audio['sample_rate'], 0) == _audioSampleRate &&
            _positiveInt(audio['channels'], 0) == _audioChannels;
        if (!sameTarget) _audioNormalize.add(i);
      }
    }
  }

  Future<List<String>> _normalize(
    Directory temporary,
    List<int> indices,
    String prefix,
  ) async {
    final files = List<String>.of(_files);
    if (indices.isEmpty) return files;
    status = _videoTranscode.isNotEmpty ? tr('统一格式强制合并') : tr('统一音频');
    progress = 0;
    _notify();
    final totalDuration = indices.fold<double>(
      0,
      (sum, index) => sum + (_durations[index] > 0 ? _durations[index] : 0),
    );
    var completedDuration = 0.0;
    for (var step = 0; step < indices.length; step++) {
      _check();
      final index = indices[step];
      final duration = _durations[index];
      final normalized = path.join(temporary.path, '${prefix}_$index.mp4');
      final List<String> args;
      if (_videoTranscode.contains(index)) {
        args = transcodeArguments(
          _files[index],
          normalized,
          width: _targetWidth,
          height: _targetHeight,
          fps: _targetFps,
          sampleRate: _audioSampleRate,
          channels: _audioChannels,
          silent:
              _silent.contains(index) || _audioStream(_probes[index]).isEmpty,
          duration: duration,
          lowMemory: AppDevice.lowMemory,
          timescale: _forcedAll ? 0 : _timescale,
          bitrate: _positiveInt(_probes[index].video['bit_rate'], 0),
          audioCopy:
              _isAacLc(_audioStream(_probes[index])) &&
              _positiveInt(_audioStream(_probes[index])['sample_rate'], 0) ==
                  _audioSampleRate &&
              _positiveInt(_audioStream(_probes[index])['channels'], 0) ==
                  _audioChannels,
        );
      } else if (_silent.contains(index)) {
        args = silentAudioArguments(
          _files[index],
          normalized,
          sampleRate: _audioSampleRate,
          channels: _audioChannels,
          duration: duration,
        );
      } else {
        args = normalizeAudioArguments(
          _files[index],
          normalized,
          sampleRate: _audioSampleRate,
          channels: _audioChannels,
        );
      }
      await executor.run(
        args,
        duration: duration,
        progress: (value) {
          if (totalDuration > 0 && duration > 0) {
            progress = ((completedDuration + duration * value) / totalDuration)
                .clamp(0, 1);
          } else {
            progress = ((step + value) / indices.length).clamp(0, 1);
          }
          _notify();
        },
      );
      if (duration > 0) completedDuration += duration;
      files[index] = normalized;
      progress = totalDuration > 0
          ? (completedDuration / totalDuration).clamp(0, 1)
          : (step + 1) / indices.length;
      _notify();
    }
    return files;
  }

  Future<void> _concat(
    Directory temporary,
    List<String> files,
    String output,
    String? file,
  ) async {
    _check();
    status = tr('合并视频');
    progress = 0;
    _notify();
    final list = File(path.join(temporary.path, 'concat.txt'));
    await list.writeAsString(
      'ffconcat version 1.0\n${files.map(_concatLine).join('\n')}\n',
      flush: true,
    );
    _check();
    await executor.run(
      arguments(list.path, output, faststart: file != null),
      duration: _duration,
      progress: (value) {
        progress = value;
        _notify();
      },
    );
    if (file != null) {
      verifyMediaDuration(await executor.probe(file), _duration);
    }
  }

  Future<void> write(String output, {String? file}) async {
    _check();
    // 临时文件放输出同目录：systemTemp 可能在小分区爆盘，
    // 同盘也免跨盘拷贝；finally 必删。
    final outDir = Directory(path.dirname(file ?? output));
    Directory temporary;
    try {
      await outDir.create(recursive: true);
      temporary = await outDir.createTemp('merge');
    } catch (_) {
      temporary = await Directory.systemTemp.createTemp('merge');
    }
    try {
      final indices = <int>{
        ..._videoTranscode,
        ..._audioNormalize,
        ..._silent,
      }.toList()..sort();
      final files = await _normalize(temporary, indices, 'norm');
      try {
        await _concat(temporary, files, output, file);
      } catch (_) {
        // 无损合并失败或时长/音轨校验不过（帧率、时间基等隐性不一致）：
        // 不报错让用户分开选，自动全集转码统一规格强制合并一次。
        // 失败保留原分集（只删半成品输出），取消不重试。
        if (_cancelled || _forcedAll || file == null) rethrow;
        _forcedAll = true;
        _videoTranscode
          ..clear()
          ..addAll([for (var i = 0; i < _files.length; i++) i]);
        final capped = _capSize(
          _targetWidth,
          _targetHeight,
          AppDevice.lowMemory ? 1280 : 1920,
        );
        _targetWidth = capped.width;
        _targetHeight = capped.height;
        status = tr('强制转码合并');
        progress = 0;
        _notify();
        final forced = await _normalize(temporary, [
          for (var i = 0; i < _files.length; i++) i,
        ], 'force');
        await _concat(temporary, forced, output, file);
      }
    } catch (_) {
      if (file != null) {
        try {
          await File(file).delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      try {
        await temporary.delete(recursive: true);
      } catch (_) {}
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _notify();
    unawaited(executor.cancel());
  }

  void _check() {
    if (_cancelled) throw AppFailure(tr('已取消合并'));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
