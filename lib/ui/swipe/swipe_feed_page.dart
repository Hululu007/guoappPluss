import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../../swipe_feed.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/mini_player.dart';
import '../player/playback_handle.dart';
import '../player/player_video.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';

/// 刷一刷：抖音式上下滑随机看。当前站源推荐/目录洗牌成池，
/// 一条一条全屏预览播放（不写历史、不连播下一集），
/// 不合适上滑换下一条，合适点「看全集」进详情播全集。
class SwipeFeedPage extends StatefulWidget {
  const SwipeFeedPage({super.key, required this.store, this.seed = const []});
  final LocalStore store;

  /// 首页已加载的推荐/Hero 条目，打开即刷，不用等网络。
  final List<Drama> seed;

  @override
  State<SwipeFeedPage> createState() => _SwipeFeedPageState();
}

class _SwipeFeedPageState extends State<SwipeFeedPage>
    with WidgetsBindingObserver {
  final _random = Random();
  final _pager = PageController();
  final _details = <String, Future<DramaDetail>>{};
  late final List<Drama> _items = shuffledDramas(widget.seed, _random);
  int _index = 0;
  PlaybackHandle? _handle;
  int _handleIndex = -1;
  bool _started = false;
  bool _loadingDetail = false;
  String? _error;
  int _failStreak = 0;
  Timer? _skipTimer;
  Object? _skipFor;
  bool _covered = false;
  int _poolPage = 1;
  bool _poolHasMore = true;
  bool _refilling = false;
  bool _initialLoading = false;

  AppRepository get _repository => AppScope.of(context).repository;
  Drama? get _current =>
      _index >= 0 && _index < _items.length ? _items[_index] : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_storeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // 底部小条停靠的会话先停掉，不能与刷一刷双出声。
    AppScope.of(context).backgroundPlayback?.stop();
    if (_items.isEmpty) {
      unawaited(_loadInitial());
    } else {
      unawaited(_start(0));
      unawaited(_refill());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_storeChanged);
    _skipTimer?.cancel();
    _handle?.dispose();
    _pager.dispose();
    super.dispose();
  }

  void _storeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _handle?.session.setForeground(playerVisible(state) && !_covered);
  }

  Future<void> _loadInitial() async {
    setState(() => _initialLoading = true);
    await _refill(initial: true);
    if (!mounted) return;
    setState(() => _initialLoading = false);
    if (_items.isNotEmpty) unawaited(_start(0));
  }

  /// 池快刷完时续一批：有推荐的站源拉推荐下一批，
  /// 否则翻目录下一页；拉不到新内容就整池重洗继续刷。
  Future<void> _refill({bool initial = false}) async {
    if (_refilling || !_poolHasMore && !initial) return;
    _refilling = true;
    try {
      final source = widget.store.source;
      if (source.isEmpty) return;
      final site = SourceSite.byId(source);
      final CatalogPage page;
      if (site.recommends) {
        page = await _repository.recommendations(
          source,
          SourceCatalog.recommendGenre,
          more: !initial,
        );
      } else {
        page = await _repository.catalog(
          source,
          page: initial ? 1 : ++_poolPage,
        );
      }
      _poolHasMore = page.hasMore;
      if (!mounted) return;
      final added = appendShuffled(_items, page.items, _random);
      if (added == 0 && !_poolHasMore && _index >= _items.length - 1) {
        reshufflePool(_items, _random);
      }
      if (mounted) setState(() {});
    } catch (_) {
      _poolHasMore = false;
      if (mounted && _index >= _items.length - 1) {
        reshufflePool(_items, _random);
        setState(() {});
      }
    } finally {
      _refilling = false;
    }
  }

  Future<DramaDetail> _detailOf(Drama drama) => _details.putIfAbsent(
    '${drama.source}:${drama.id}',
    () => _repository.detail(drama),
  );

  Future<void> _start(int index) async {
    _skipTimer?.cancel();
    _skipFor = null;
    final old = _handle;
    _handle = null;
    _handleIndex = -1;
    old?.dispose();
    if (index < 0 || index >= _items.length) return;
    final drama = _items[index];
    setState(() {
      _loadingDetail = true;
      _error = null;
    });
    final DramaDetail detail;
    try {
      detail = await _detailOf(drama);
    } catch (error) {
      _details.remove('${drama.source}:${drama.id}');
      if (!mounted || index != _index) return;
      setState(() {
        _loadingDetail = false;
        _error = '$error';
      });
      _scheduleSkip();
      return;
    }
    if (!mounted || index != _index) return;
    if (detail.episodes.isEmpty) {
      setState(() {
        _loadingDetail = false;
        _error = tr('这部剧暂时没有可播放的集数');
      });
      _scheduleSkip();
      return;
    }
    // 有观看进度从进度处预览（不写历史，不覆盖原进度），
    // 看完过/没看过从第一集开始。
    final watch = widget.store.watched(drama.id);
    var startIndex = 0;
    var position = 0.0;
    if (watch != null && !watch.finished) {
      final found = detail.episodes.indexWhere(
        (episode) => episode.number == watch.episode,
      );
      if (found >= 0) {
        startIndex = found;
        position = watch.position;
      }
    }
    final handle = PlaybackHandle(
      repository: _repository,
      store: widget.store,
      detail: detail,
      index: startIndex,
      position: position,
      preopen: false,
      preview: true,
    );
    handle.session.onPreviewEnded = () {
      if (mounted && index == _index && !_covered) unawaited(_advance());
    };
    handle.session.addListener(_sessionChanged);
    setState(() {
      _handle = handle;
      _handleIndex = index;
      _loadingDetail = false;
    });
    // 预取下一条详情，滑过去不用等解析。
    if (index + 1 < _items.length) {
      unawaited(
        _detailOf(_items[index + 1]).catchError((Object _) {
          _details.remove(
            '${_items[index + 1].source}:${_items[index + 1].id}',
          );
          return detail;
        }),
      );
    }
  }

  void _sessionChanged() {
    final session = _handle?.session;
    if (session == null || !mounted) return;
    if (session.error != null) {
      _scheduleSkip();
    } else if (session.ready) {
      _failStreak = 0;
    }
    setState(() {});
  }

  /// 播不了的条目自动跳过，别让用户卡在黑屏上手动刷；
  /// 连失败太多就停下报错，避免整池快速空转。
  void _scheduleSkip() {
    final token = _handle ?? _current;
    if (token == null || identical(_skipFor, token)) return;
    _skipFor = token;
    if (++_failStreak > 5) return;
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_covered) unawaited(_advance());
    });
  }

  Future<void> _advance() async {
    if (_index + 1 >= _items.length) {
      await _refill();
      if (mounted && _index + 1 >= _items.length) {
        // 拉不到新内容：整池重洗接上，刷一刷不断流。
        reshufflePool(_items, _random);
        setState(() {});
      }
    }
    if (!mounted || _index + 1 >= _items.length) return;
    await _pager.animateToPage(
      _index + 1,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _onPageChanged(int index) {
    setState(() => _index = index);
    unawaited(_start(index));
    if (_items.length - index <= 4) unawaited(_refill());
  }

  Future<void> _openFull() async {
    final drama = _current;
    // 「看全集」连点不能叠开两个详情页。
    if (drama == null || _covered) return;
    final session = _handle?.session;
    final wasPlaying = session != null && !session.paused;
    _covered = true;
    session?.setPlaying(false);
    try {
      await openPage<void>(
        context,
        (_) => DetailPage(
          store: widget.store,
          drama: drama,
          autoplay: true,
          initialEpisode: session?.episode.number,
        ),
      );
    } finally {
      _covered = false;
    }
    // 详情里播了别的并停靠时不续播预览，避免双出声。
    final dockedActive =
        AppScope.of(context).backgroundPlayback?.active ?? false;
    if (mounted &&
        wasPlaying &&
        !dockedActive &&
        identical(_handle?.session, session)) {
      session.setPlaying(true);
    }
  }

  void _toggleFavorite(Drama drama) {
    unawaited(
      widget.store.toggleFavorite(drama).catchError((Object failure) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$failure')));
        }
      }),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.pageDown:
        unawaited(_advance());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.pageUp:
        if (_index > 0) {
          unawaited(
            _pager.animateToPage(
              _index - 1,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
            ),
          );
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.space:
        _handle?.session.togglePlayback();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: _items.isEmpty ? _empty() : _feed(),
      ),
    );
  }

  Widget _empty() {
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: _initialLoading
              ? const CircularProgressIndicator(color: Colors.white)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr('暂时没有可刷的剧'),
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => unawaited(_loadInitial()),
                      child: Text(tr('重试')),
                    ),
                  ],
                ),
        ),
        _topBar(),
      ],
    );
  }

  Widget _feed() {
    return Stack(
      fit: StackFit.expand,
      children: [
        PageView.builder(
          controller: _pager,
          scrollDirection: Axis.vertical,
          itemCount: _items.length,
          onPageChanged: _onPageChanged,
          itemBuilder: (context, index) => _page(_items[index], index),
        ),
        _topBar(),
      ],
    );
  }

  Widget _topBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
          child: Row(
            children: [
              _circleButton(
                icon: Icons.arrow_back_rounded,
                tooltip: tr('返回'),
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 10),
              Text(
                tr('刷一刷'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 8)],
                ),
              ),
              const Spacer(),
              Text(
                tr('上下滑换一条'),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 8)],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _page(Drama drama, int index) {
    final current = index == _index;
    final handle = current && _handleIndex == index ? _handle : null;
    final session = handle?.session;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: current ? () => session?.togglePlayback() : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 封面只作未起播占位：视频层自带黑底，起播后再垫封面
          // 就是画面里多一层重复图，白耗解码。
          if (handle == null)
            CoverImage(
              drama: drama,
              repository: _repository,
              placeholder: const ColoredBox(color: V3.bgPrimary),
              decodeWidth: 720,
            )
          else
            PlayerVideo(handle: handle, player: handle.session.player),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black38,
                  Colors.transparent,
                  Colors.transparent,
                  Colors.black87,
                ],
                stops: [0, 0.25, 0.55, 1],
              ),
            ),
          ),
          if (current && (_loadingDetail || (session?.loading ?? false)))
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          if (current && session != null && session.paused && !session.loading)
            const Center(
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white70,
                size: 84,
              ),
            ),
          if (current && (_error != null || session?.error != null))
            _errorOverlay(session?.error ?? _error!),
          if (current) _info(drama, session?.episode.number),
          if (current) _rail(drama),
          if (current && session != null) _progress(session.player),
        ],
      ),
    );
  }

  Widget _errorOverlay(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  onPressed: () {
                    _failStreak = 0;
                    final drama = _current;
                    if (drama != null) {
                      _details.remove('${drama.source}:${drama.id}');
                    }
                    unawaited(_start(_index));
                  },
                  child: Text(tr('重试')),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: () => unawaited(_advance()),
                  child: Text(tr('下一条')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _info(Drama drama, int? episodeNumber) {
    final meta = [
      if (drama.category.isNotEmpty) drama.category,
      if (drama.episodes > 0) tr('全 {0} 集', [drama.episodes]),
      if (episodeNumber != null) tr('第 {0} 集', [episodeNumber]),
      if (drama.score.isNotEmpty) drama.score,
    ].join(' · ');
    return Positioned(
      left: 16,
      right: 84,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 10)],
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  meta,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
              if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  drama.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => unawaited(_openFull()),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(tr('看全集')),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  shape: const StadiumBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rail(Drama drama) {
    final favorite = widget.store.isFavorite(drama.id);
    return Positioned(
      right: 12,
      bottom: 96,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _railButton(
            icon: favorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            label: tr('追剧'),
            color: favorite ? const Color(0xFFFF4D6D) : Colors.white,
            onTap: () => _toggleFavorite(drama),
          ),
          const SizedBox(height: 18),
          _railButton(
            icon: Icons.keyboard_arrow_down_rounded,
            label: tr('下一条'),
            onTap: () => unawaited(_advance()),
          ),
        ],
      ),
    );
  }

  Widget _railButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color color = Colors.white,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _circleButton(icon: icon, tooltip: label, onTap: onTap, color: color),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
          ),
        ),
      ],
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color color = Colors.white,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black38,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 46,
            height: 46,
            child: Icon(icon, color: color, size: 24),
          ),
        ),
      ),
    );
  }

  Widget _progress(Player player) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, snapshot) {
          final duration = player.state.duration;
          final position = snapshot.data ?? Duration.zero;
          final value = duration.inMilliseconds > 0
              ? (position.inMilliseconds / duration.inMilliseconds).clamp(
                  0.0,
                  1.0,
                )
              : 0.0;
          return LinearProgressIndicator(
            value: value,
            minHeight: 2.5,
            backgroundColor: Colors.white24,
            valueColor: const AlwaysStoppedAnimation(Colors.white),
          );
        },
      ),
    );
  }
}
