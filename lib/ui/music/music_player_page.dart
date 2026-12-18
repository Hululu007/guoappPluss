import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../music/music_player.dart';
import '../../music/music_store.dart';
import '../app_scope.dart';
import '../v3/v3_tokens.dart';
import '../widgets/contained_slider.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';

/// 正在播放页：封面、同步歌词、进度与播放控制。返回不停止播放（后台继续）。
class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({super.key, required this.store, required this.music});

  final LocalStore store;
  final MusicStore music;

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  final _lyricScroll = ScrollController();
  int _lastLyricIndex = -1;
  double? _seeking;

  MusicPlayer get _player => MusicPlayer.instance;

  @override
  void dispose() {
    _lyricScroll.dispose();
    super.dispose();
  }

  String _clock(Duration value) {
    final minutes = value.inMinutes;
    final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _followLyric(int index) {
    if (index < 0 || index == _lastLyricIndex) return;
    _lastLyricIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_lyricScroll.hasClients) return;
      final target = (index * 36.0 - 72).clamp(
        0.0,
        _lyricScroll.position.maxScrollExtent,
      );
      unawaited(
        _lyricScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: V3.bgPrimary,
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([_player, widget.music]),
        builder: (context, _) {
          final song = _player.current;
          if (song == null) {
            return Column(
              children: [
                PageHeader(title: tr('正在播放')),
                Expanded(
                  child: Center(
                    child: Text(
                      tr('还没有在播放的歌曲'),
                      style: const TextStyle(color: V3.textTertiary),
                    ),
                  ),
                ),
              ],
            );
          }
          final lyricIndex = _player.lyricIndex;
          _followLyric(lyricIndex);
          final duration = _player.duration;
          final position = _seeking != null
              ? Duration(
                  milliseconds: (_seeking! * duration.inMilliseconds).round(),
                )
              : _player.position;
          final favorite = widget.music.isFavorite(song);
          return Column(
            children: [
              PageHeader(
                title: tr('正在播放'),
                actions: [
                  IconButton(
                    icon: Icon(
                      favorite ? Icons.favorite : Icons.favorite_border,
                      color: favorite ? V3.accentSolid : V3.textSecondary,
                    ),
                    onPressed: () => widget.music.toggleFavorite(song),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.queue_music,
                      color: V3.textSecondary,
                    ),
                    onPressed: () => _showQueue(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: song.img.isEmpty
                    ? Container(
                        width: 220,
                        height: 220,
                        color: V3.bgCard,
                        child: const Icon(
                          Icons.music_note,
                          size: 72,
                          color: V3.textTertiary,
                        ),
                      )
                    : Image.network(
                        song.img,
                        width: 220,
                        height: 220,
                        fit: BoxFit.cover,
                        cacheWidth: 660,
                        errorBuilder: (_, _, _) => Container(
                          width: 220,
                          height: 220,
                          color: V3.bgCard,
                          child: const Icon(
                            Icons.music_note,
                            size: 72,
                            color: V3.textTertiary,
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    Text(
                      song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        song.singer,
                        if (song.albumName.isNotEmpty) song.albumName,
                        song.platformName,
                        if (_player.qualityUsed.isNotEmpty) _player.qualityUsed,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: V3.textTertiary,
                        fontSize: 13,
                      ),
                    ),
                    if (_player.error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _player.error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(child: _lyrics(lyricIndex)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: V3.accentSolid,
                        thumbColor: V3.accentSolid,
                        inactiveTrackColor: V3.bgTertiary,
                      ),
                      // 裸 Slider 上下键原生调进度，遥控焦点困在
                      // 进度条上到不了收藏/队列/播放控制（283
                      // 自审 P0 同类）。套 ContainedSlider 与其
                      // 他播放进度条同款：上下移焦、左右调进度，
                      // FocusRing 让遥控焦点可见。
                      child: FocusRing(
                        radius: 12,
                        scale: 1,
                        child: ContainedSlider(
                          slider: Slider(
                            value: duration.inMilliseconds <= 0
                                ? 0
                                : (position.inMilliseconds /
                                          duration.inMilliseconds)
                                      .clamp(0.0, 1.0),
                            onChanged: duration.inMilliseconds <= 0
                                ? null
                                : (value) => setState(() => _seeking = value),
                            onChangeEnd: (value) {
                              setState(() => _seeking = null);
                              unawaited(
                                _player.seek(
                                  Duration(
                                    milliseconds:
                                        (value * duration.inMilliseconds)
                                            .round(),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _clock(position),
                          style: const TextStyle(
                            color: V3.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          _clock(duration),
                          style: const TextStyle(
                            color: V3.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          icon: Icon(switch (_player.mode) {
                            MusicPlayMode.sequence => Icons.repeat,
                            MusicPlayMode.shuffle => Icons.shuffle,
                            MusicPlayMode.repeatOne => Icons.repeat_one,
                          }, color: V3.textSecondary),
                          tooltip: switch (_player.mode) {
                            MusicPlayMode.sequence => tr('顺序播放'),
                            MusicPlayMode.shuffle => tr('随机播放'),
                            MusicPlayMode.repeatOne => tr('单曲循环'),
                          },
                          onPressed: _player.cycleMode,
                        ),
                        IconButton(
                          iconSize: 40,
                          icon: const Icon(
                            Icons.skip_previous,
                            color: V3.textPrimary,
                          ),
                          onPressed: () => unawaited(_player.previous()),
                        ),
                        IconButton(
                          iconSize: 64,
                          icon: _player.loading
                              ? const SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                  ),
                                )
                              : Icon(
                                  _player.playing
                                      ? Icons.pause_circle_filled
                                      : Icons.play_circle_filled,
                                  color: V3.accentSolid,
                                ),
                          onPressed: () => unawaited(_player.toggle()),
                        ),
                        IconButton(
                          iconSize: 40,
                          icon: const Icon(
                            Icons.skip_next,
                            color: V3.textPrimary,
                          ),
                          onPressed: () => unawaited(_player.next()),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.stop_circle_outlined,
                            color: V3.textSecondary,
                          ),
                          tooltip: tr('停止'),
                          onPressed: () => unawaited(_player.stop()),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _lyrics(int activeIndex) {
    final lines = _player.lyrics;
    if (lines.isEmpty) {
      return Center(
        child: Text(
          _player.lyricText.isEmpty ? tr('暂无歌词') : _player.lyricText,
          textAlign: TextAlign.center,
          style: const TextStyle(color: V3.textTertiary, height: 1.6),
        ),
      );
    }
    return ListView.builder(
      controller: _lyricScroll,
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      itemCount: lines.length,
      itemBuilder: (context, index) {
        final active = index == activeIndex;
        return SizedBox(
          height: 36,
          child: Center(
            child: Text(
              lines[index].text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: active ? V3.textPrimary : V3.textTertiary,
                fontSize: active ? 16 : 14,
                fontWeight: active ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
        );
      },
    );
  }

  void _showQueue(BuildContext context) {
    // 队列底单落点（残留 P1 弹窗）：此前零 autofocus、无限高，
    // 当前曲在深处屏外未构建、焦点停 scope 遥控全死。限高
    // 可滚、当前项预滚 + autofocus、方向键本单内逐格走。
    final form = AppScope.formFactorOf(context);
    final remote = form == FormFactor.television || form == FormFactor.pad;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: V3.bgCard,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) =>
                remote ? remotePageKey(context, event) : KeyEventResult.ignored,
        child: ListenableBuilder(
          listenable: _player,
          builder: (context, _) => ListView.builder(
                controller: ScrollController(
                  initialScrollOffset: _player.index * 64.0,
                ),
                itemExtent: 64,
            itemCount: _player.queue.length,
            itemBuilder: (context, index) {
              final song = _player.queue[index];
              final active = index == _player.index;
              return ListTile(
                    autofocus: active,
                leading: Icon(
                  active ? Icons.equalizer : Icons.music_note,
                  color: active ? V3.accentSolid : V3.textTertiary,
                ),
                title: Text(
                  song.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? V3.accentSolid : V3.textPrimary,
                  ),
                ),
                subtitle: Text(
                  song.singer,
                      style: const TextStyle(
                        color: V3.textTertiary,
                        fontSize: 12,
                      ),
                ),
                onTap: () {
                  Navigator.pop(context);
                  unawaited(_player.playQueue(_player.queue, index));
                },
              );
            },
          ),
        ),
      ),
        ),
      ),
    );
  }
}
