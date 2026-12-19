import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../follow_notifications.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../../reserve/reservation_book.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/status_view.dart';
import '../widgets/tab_swipe.dart';

/// 排行榜：两级分组胶囊（内容组 全部/真人/漫剧/AI × 榜单
/// 推荐/热播/臻果/预约/新剧/热搜/追更/必看/收藏，站源真实
/// 声明的才显示）+ 口径行（榜单说明与接口更新文案）+ 名次行
/// （封面集数角标、指标原文）。只拉当前榜，切换才加载，不再
/// 一次并行拉全部榜单。当前站源没有真实榜单时入口直接隐藏
/// （见 source_features.dart），不拿目录热度冒充排行榜。
class RankingsPage extends StatefulWidget {
  const RankingsPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<RankingsPage> createState() => _RankingsPageState();
}

class _RankingsPageState extends State<RankingsPage> {
  bool _started = false;
  bool _loading = true;

  /// 切源弃旧（同日历页口径）：已加载的源与代次。源变了
  /// 就清掉旧榜胶囊/榜单页、在途请求结果按代次弃掉，
  /// 按新源重拉，不把旧源榜单串到新源页面上。
  String? _loadedSource;
  int _generation = 0;
  bool _busy = false;
  String? _error;

  List<RankingGroup> _groups = const [];
  int _groupIndex = 0;
  String? _boardId;
  final _pages = <String, RankingPage>{};
  final _boardErrors = <String, String>{};
  final _loadingBoards = <String>{};

  // 内容分页（照发现页范式）：手机/平板 PageView 只滑第二级
  // 榜单，第一级内容组点选；TV/PC 不分页，遥控焦点不落入
  // 离屏页。每榜独立滚动控制器，触底加载互不串扰。
  PageController? _pager;

  /// 程序化切页（点胶囊/切组跳页）的目标守卫：非空期间
  /// onPageChanged 的途经/到达回调一律忽略、不改选中，
  /// 且回调本身不清守卫——清守卫只由发起方按代次显式
  /// 释放（animate 完成、jump 后一帧、手指接管作废），
  /// 不依赖 onPageChanged 是否同步触发的隐式时序。
  int? _pagerTarget;
  int _pagerTargetGeneration = 0;
  bool _pagerDragging = false;
  List<RankingBoard> _pagerBoards = const [];
  String? _pagerGroupKey;
  bool _pagerJumpPending = false;
  int _pagerDesiredIndex = 0;
  String? _pendingTopResetId;
  final _boardScrolls = <String, ScrollController>{};

  /// 正文区（胶囊行+榜单）元素锚点：遥控候选只限正文
  /// 子树，顶栏返回/刷新不在候选内，胶囊行右缘不跳
  /// 刷新钮串区；回顶栏走 onUpEdge 出口。
  final _bodyKey = GlobalKey();

  AppRepository get _repository => AppScope.of(context).repository;

  RankingGroup? get _group => _groups.isEmpty
      ? null
      : _groups[_groupIndex.clamp(0, _groups.length - 1)];

  RankingBoard? get _board {
    final group = _group;
    if (group == null || group.boards.isEmpty) return null;
    for (final board in group.boards) {
      if (board.id == _boardId) return board;
    }
    return group.boards.first;
  }

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
  }

  void _storeChanged() {
    if (!_started || !mounted) return;
    if (widget.store.source == _loadedSource) return;
    // store 通知可能落在 build 期，延到 microtask 再
    // setState/发请求；连续通知只认最后一次源。
    scheduleMicrotask(() {
      if (!mounted || widget.store.source == _loadedSource) return;
      _generation++;
      _busy = false;
      _invalidatePagerTarget();
      _pagerDragging = false;
      _pagerGroupKey = null;
      _pagerJumpPending = false;
      _pendingTopResetId = null;
      setState(() {
        _groups = const [];
        _groupIndex = 0;
        _boardId = null;
        _pages.clear();
        _boardErrors.clear();
        _loadingBoards.clear();
        _loading = true;
        _error = null;
      });
      unawaited(_load(force: true));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.store.removeListener(_storeChanged);
    _generation++;
    _pager?.dispose();
    for (final scroll in _boardScrolls.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  /// 每榜一个滚动控制器：触底只给本榜翻页，滑走再回来
  /// 位置由切榜回顶统一收敛（见 _resetNonCurrentBoards）。
  ScrollController _boardScroll(RankingBoard board) {
    return _boardScrolls.putIfAbsent(board.id, () {
      final scroll = ScrollController();
      scroll.addListener(() {
        if (!scroll.hasClients) return;
        if (scroll.position.pixels < scroll.position.maxScrollExtent - 600) {
          return;
        }
        // 刷新后榜单对象可能换批，按 id 取当前声明再翻页。
        var current = board;
        for (final group in _groups) {
          for (final item in group.boards) {
            if (item.id == board.id) current = item;
          }
        }
        unawaited(_loadBoard(current, more: true));
      });
      return scroll;
    });
  }

  Future<void> _load({bool force = false}) async {
    // 防重入：连点刷新不叠发请求。刷新时有旧榜单就保留展示，
    // 只显示刷新指示，失败弹提示，绝不整屏盖掉旧数据。
    if (_busy && widget.store.source == _loadedSource) return;
    _busy = true;
    final generation = _generation;
    final source = widget.store.source;
    final switched = _loadedSource != null && _loadedSource != source;
    _loadedSource = source;
    bool alive() =>
        mounted && generation == _generation && widget.store.source == source;
    final hadBoards = _groups.isNotEmpty;
    setState(() {
      _loading = !hadBoards;
      _error = null;
    });
    try {
      final boards = (await _repository.rankingBoards())
          .where((board) => board.source == source)
          .toList();
      if (!mounted || !alive()) return;
      final groups = groupRankingBoards(boards);
      if (groups.isEmpty && _groups.isNotEmpty) {
        // 空成功不覆盖旧榜单胶囊（与日历同口径）。
        setState(() => _loading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
        return;
      }
      setState(() {
        _groups = groups;
        _groupIndex = _groupIndex.clamp(
          0,
          groups.isEmpty ? 0 : groups.length - 1,
        );
        _loading = false;
      });
      final board = _board;
      if (switched) _pendingTopResetId = board?.id;
      if (board != null) {
        await _loadBoard(board, force: force);
      }
    } catch (error) {
      if (!mounted || !alive()) return;
      if (_groups.isNotEmpty) {
        // 刷新失败保留旧榜单与胶囊，只提示。
        setState(() => _loading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
      } else {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    } finally {
      // 旧代次（已切源）收尾不能清掉新一轮的 busy。
      if (generation == _generation) {
        _busy = false;
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _loadBoard(
    RankingBoard board, {
    bool more = false,
    bool force = false,
  }) async {
    final current = _pages[board.id];
    if (more && (current == null || !current.hasMore)) return;
    if (!_loadingBoards.add(board.id)) return;
    final generation = _generation;
    bool alive() =>
        mounted &&
        generation == _generation &&
        board.source == widget.store.source;
    if (mounted) setState(() {});
    try {
      final page = await _repository.rankings(
        board,
        page: more ? (current?.page ?? 1) + 1 : 1,
        force: force,
      );
      if (!mounted || !alive()) return;
      final keptEmpty =
          page.items.isEmpty && current != null && current.items.isNotEmpty;
      setState(() {
        _boardErrors.remove(board.id);
        _pages[board.id] = mergeRankingPage(current, page, more: more);
      });
      if (keptEmpty && !more) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
      }
    } catch (error) {
      if (mounted && alive() && !more) {
        // 记下单榜错误：无缓存时正文区显示失败+重试，不伪装
        // 空榜单；已有内容时保留内容，只弹提示。
        setState(() => _boardErrors[board.id] = '$error');
        if (current != null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(tr('刷新失败，显示上次榜单'))));
        }
      }
    } finally {
      // 切源后旧榜收尾不能摘掉新源同 id 榜的加载标记。
      if (generation == _generation) {
        _loadingBoards.remove(board.id);
        if (mounted) setState(() {});
      }
    }
  }

  void _selectGroup(int index) {
    if (index < 0 || index >= _groups.length) return;
    final current = _board;
    final currentName = current == null
        ? null
        : rankingBoardDisplayName(current, _pages[current.id]);
    setState(() {
      _groupIndex = index;
      // 切内容组尽量停在同名榜单（如各组热播榜），没有则第一榜。
      // 同名判定用显示名（接口原文优先），与胶囊所见一致。
      final boards = _groups[index].boards;
      _boardId = boards
          .where(
            (board) =>
                rankingBoardDisplayName(board, _pages[board.id]) == currentName,
          )
          .firstOrNull
          ?.id;
    });
    final board = _board;
    if (board != null) {
      // 切组即切榜：新榜回顶，分页器由 _afterBuild 按组
      // 标识变化直接跳页，不跨组逐页滑。
      _pendingTopResetId = board.id;
      if (!_pages.containsKey(board.id)) {
        unawaited(_loadBoard(board));
      }
    }
  }

  /// 落程序化切页守卫并返回本次代次：必须先于 jump/animate
  /// 调用，途经页回调才不会被误认成用户滑切。代次用于
  /// 释放时认领，旧一轮的迟到释放不清新一轮守卫。
  int _guardPagerTarget(int index) {
    _pagerTarget = index;
    return ++_pagerTargetGeneration;
  }

  /// 按代次释放守卫：只有仍是当前代次才清；已被手指接管
  /// 或新一轮切页取代时，迟到的释放直接作废。
  void _releasePagerTarget(int generation) {
    if (generation == _pagerTargetGeneration) _pagerTarget = null;
  }

  /// 作废当前守卫（手指接管）：递增代次使在途 animate 的
  /// 完成释放失效，之后滑到哪榜算哪榜。
  void _invalidatePagerTarget() {
    _pagerTarget = null;
    _pagerTargetGeneration++;
  }

  /// 程序化滑到 [index]：远距离先跳到邻页再滑入，守卫在
  /// animate 完成时由发起方释放，不等 onPageChanged 认领。
  void _animatePagerTo(PageController pager, int index, int from) {
    final generation = _guardPagerTarget(index);
    if ((index - from).abs() > 1) {
      pager.jumpToPage(index > from ? index - 1 : index + 1);
    }
    unawaited(
      pager
          .animateToPage(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          )
          .whenComplete(() => _releasePagerTarget(generation)),
    );
  }

  /// 点第二级胶囊切榜：先落选中态再 animateToPage，途经榜
  /// 不改选中（_pagerTarget 守卫）；距离远时先跳到目标邻页
  /// 再滑入，与发现页 _follow 同口径。重选当前榜回顶。
  void _selectBoardIndex(int index, List<RankingBoard> boards) {
    if (index < 0 || index >= boards.length) return;
    final board = boards[index];
    if (board.id == _board?.id) {
      final scroll = _boardScrolls[board.id];
      if (scroll != null && scroll.hasClients && scroll.offset > 0) {
        unawaited(
          scroll.animateTo(
            0,
            duration: Motion.of(context, Motion.long),
            curve: Motion.enter,
          ),
        );
      }
      return;
    }
    setState(() => _boardId = board.id);
    _pendingTopResetId = board.id;
    if (!_pages.containsKey(board.id) && !_boardErrors.containsKey(board.id)) {
      unawaited(_loadBoard(board));
    }
    final pager = _pager;
    if (pager == null || !pager.hasClients || _pagerDragging) return;
    final page = pager.page;
    if (page == null || (page - index).abs() < .01) return;
    _animatePagerTo(pager, index, page.round());
  }

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(int index) =>
      _pager ??= PageController(initialPage: math.max(index, 0));

  /// 手指滑切榜：页码落定即切榜（胶囊同步滚入由胶囊行负责），
  /// 新榜未加载则由 build 后 _afterBuild 补拉；animateToPage
  /// 途经页被 _pagerTarget 挡住，不闪切、不误拉途经榜。
  void _pageChanged(int index) {
    // 程序化切页期间的回调（途经页与到达页）只忽略、不清
    // 守卫：守卫由发起方释放（见 _guardPagerTarget），
    // 到达回调先于 animate 落定触发时也不会提前放行，
    // 让 _afterBuild 误判切页已结束又重复发起 animate。
    if (_pagerTarget != null) return;
    final boards = _pagerBoards;
    if (index < 0 || index >= boards.length) return;
    final board = boards[index];
    if (board.id == _board?.id) return;
    setState(() => _boardId = board.id);
    _pendingTopResetId = board.id;
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // 手指接管：作废在途 animate 的目标守卫，滑到哪榜算哪榜。
      _pagerDragging = true;
      _invalidatePagerTarget();
    } else if (notification is ScrollEndNotification) {
      _pagerDragging = false;
      // 分页落定后统一回顶收敛：非当前榜重置，下次滑入
      // 从榜首看；当前榜若还有待回顶标记一并处理。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _resetNonCurrentBoards();
        _consumeTopReset(clearIfDetached: true);
      });
    }
    return false;
  }

  void _resetNonCurrentBoards() {
    final currentId = _board?.id;
    for (final entry in _boardScrolls.entries) {
      if (entry.key == currentId) continue;
      final scroll = entry.value;
      if (scroll.hasClients && scroll.offset != 0) scroll.jumpTo(0);
    }
  }

  void _consumeTopReset({bool clearIfDetached = false}) {
    final id = _pendingTopResetId;
    if (id == null || id != _board?.id) return;
    final scroll = _boardScrolls[id];
    if (scroll == null || !scroll.hasClients) {
      // 分页已落定还没建出列表：之后建出时偏移本就为 0，
      // 标记清掉免得日后滚动被迟到的回顶 yank。
      if (clearIfDetached) _pendingTopResetId = null;
      return;
    }
    if (scroll.offset != 0) scroll.jumpTo(0);
    _pendingTopResetId = null;
  }

  /// build 后收敛（读最新期望值，旧帧回调不抢方向）：
  /// 分页器同步到选中榜（组/榜单表变化直接跳页、榜数变化
  /// 不越界）、当前榜未加载补拉、落定状态下非当前榜回顶。
  void _afterBuild() {
    if (!mounted) return;
    final board = _board;
    if (board != null &&
        !_pages.containsKey(board.id) &&
        !_loadingBoards.contains(board.id) &&
        !_boardErrors.containsKey(board.id)) {
      unawaited(_loadBoard(board));
    }
    _consumeTopReset();
    final pager = _pager;
    if (pager == null || !pager.hasClients || _pagerDragging) return;
    final count = _pagerBoards.length;
    final index = _pagerDesiredIndex;
    if (count == 0 || index < 0 || index >= count) return;
    if (_pagerJumpPending) {
      // 切组/榜单表换批：整组内容已替换，直接跳到选中榜，
      // 不在新组里逐页滑过途经榜。
      _pagerJumpPending = false;
      // jump 前先落守卫，jump 后不靠 onPageChanged 同步
      // 认领清守卫（已在目标页时 jump 不触发回调、回调
      // 时序也非契约）：守卫留到下一帧由发起方按代次
      // 释放，本帧内迟到的到达回调仍被挡住，下一帧后
      // 必然清掉、不会卡住后续手指滑切。期间手指接管或
      // 新一轮切页会递增代次，这次释放自动作废。
      final generation = _guardPagerTarget(index);
      try {
        pager.jumpToPage(index);
      } finally {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _releasePagerTarget(generation),
        );
      }
      _resetNonCurrentBoards();
      _consumeTopReset();
      return;
    }
    final page = pager.page;
    if (page == null) return;
    if ((page - index).abs() < .01) {
      if (_pagerTarget == null) _resetNonCurrentBoards();
      return;
    }
    if (_pagerTarget == index) return;
    _animatePagerTo(pager, index, page.round().clamp(0, count - 1));
  }

  void _open(Drama drama) =>
      openPage(context, (_) => DetailPage(store: widget.store, drama: drama));

  ReservationBook get _book => ReservationBook(
    widget.store.preferences,
    profileId: widget.store.profile.id,
  );

  /// 预约榜行：未上线剧不进详情报错，直接走本机预约+追剧提醒，
  /// 与新剧日历/预约页同一套账本。
  Future<void> _reserve(Drama drama) async {
    final store = widget.store;
    if (store.isIncognito(drama.source)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('无痕模式下不保存预约，关闭无痕后再预约'))));
      return;
    }
    if (_book.isReserved(drama.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('已预约「{0}」，上线后会提醒你', [drama.title]))),
      );
      return;
    }
    await _book.reserve(
      drama,
      expectedDate: DateTime.tryParse(drama.onlineDate),
    );
    await FollowNotifier.syncReservations(store, requestPermission: true);
    if (!store.isFavorite(drama.id)) {
      await store.toggleFavorite(drama).catchError((Object _) {});
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('已预约「{0}」，上线后会提醒你', [drama.title]))),
    );
  }

  /// 正文上边缘出口：回顶栏（左胶囊回返回钮、右胶囊回
  /// 刷新钮，几何最近），顶栏再下键回正文走全局遍历。
  void _exitUp() {
    FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.up);
  }

  /// TV/pad 遥控方向键只在正文子树内逐格走（胶囊行/榜单
  /// 行/预约钮同一区，懒列表下键先滚再找由 remotePageKey
  /// 提供），候选不串顶栏、壳层侧栏与相邻 tab；左边缘
  /// ignored 交壳层。手机/PC 窗口不接，行为不变。
  /// pageContext 传正文锚点元素：它是正文全部焦点节点
  /// 的祖先，顶栏节点不在其子树内（同设置详情收窄
  /// scope 口径）；锚点未挂载时退回 build context。
  Widget _remoteWrap(BuildContext context, Widget child) => KeyedSubtree(
    key: _bodyKey,
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        final form = AppScope.formFactorOf(context);
        return form == FormFactor.television || form == FormFactor.pad
            ? remotePageKey(
                _bodyKey.currentContext ?? context,
                event,
                onUpEdge: _exitUp,
              )
            : KeyEventResult.ignored;
      },
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final inset = V3.pageInset(AppScope.formFactorOf(context));
    return Scaffold(
      backgroundColor: V3.bgPrimary,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
              child: Row(
                children: [
                  _CircleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: tr('返回'),
                    // TV 从左栏进来要有初始焦点，否则遥控第一下无落点。
                    autofocus: AppScope.of(context).television,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      tr('排行榜'),
                      style: const TextStyle(
                        color: V3.textPrimary,
                        fontSize: V3.fontRailTitle,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _CircleButton(
                    icon: Icons.refresh_rounded,
                    tooltip: tr('刷新'),
                    onTap: _busy ? null : () => unawaited(_load(force: true)),
                  ),
                ],
              ),
            ),
            if (_busy && _groups.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            Expanded(child: _remoteWrap(context, _body(inset))),
          ],
        ),
      ),
    );
  }

  Widget _body(double inset) {
    if (_loading) return StatusView.loading();
    if (_error case final error?) {
      return StatusView(
        title: tr('榜单加载失败'),
        message: error,
        icon: Icons.leaderboard_outlined,
        action: tr('重试'),
        autofocus: AppScope.of(context).television,
        onAction: () => unawaited(_load(force: true)),
      );
    }
    return _rankingBody(inset);
  }

  /// 口径行：接口 sub_title 原文优先（缺失回退 manifest
  /// 说明）；stale/warning
  /// 单独一行提示，不与口径混排。
  Widget _basisLine(RankingBoard board, RankingPage? page, double inset) {
    // 口径取接口 sub_title 原文且只显原文，不拼接 manifest
    // 自述；接口缺失才回退 manifest description。
    final basis = rankingBasisText(board, page);
    final warning = page == null
        ? ''
        : page.warning.isNotEmpty
        ? page.warning
        : page.stale
        ? tr('榜单刷新失败，显示上次取得的榜单')
        : '';
    if (basis.isEmpty && warning.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 2, inset, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (basis.isNotEmpty)
            Text(
              basis,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: V3.textTertiary,
                fontSize: V3.fontCardSub,
              ),
            ),
          if (warning.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: V3.warning,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    warning,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.warning,
                      fontSize: V3.fontCardSub,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _rankingBody(double inset) {
    final group = _group;
    final board = _board;
    if (group == null || board == null) {
      return StatusView(
        title: tr('当前站源没有排行榜'),
        message: tr('换个有榜单的站源再看'),
        icon: Icons.leaderboard_outlined,
      );
    }
    final page = _pages[board.id];
    final boardIndex = group.boards.indexWhere((b) => b.id == board.id);
    final showGroups = _groups.length > 1;
    final form = AppScope.formFactorOf(context);
    final paged = _swipes(form);
    // 分页期望值以最新 build 为准，build 后统一收敛
    // （同步页码/补拉当前榜/回顶），不在 build 里动控制器。
    _pagerBoards = group.boards;
    _pagerDesiredIndex = boardIndex < 0 ? 0 : boardIndex;
    final groupKey = '${group.id}|${group.boards.map((b) => b.id).join(',')}';
    if (groupKey != _pagerGroupKey) {
      _pagerGroupKey = groupKey;
      _pagerJumpPending = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _afterBuild());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showGroups)
          _BoardChipRow(
            inset: inset,
            labels: [
              for (final g in _groups) rankingGroupDisplayName(g, _pages),
            ],
            selected: _groupIndex,
            strong: true,
            onTap: _selectGroup,
          ),
        _BoardChipRow(
          inset: inset,
          labels: [
            for (final b in group.boards)
              rankingBoardDisplayName(b, _pages[b.id]),
          ],
          selected: boardIndex < 0 ? 0 : boardIndex,
          onTap: (index) => _selectBoardIndex(index, group.boards),
        ),
        _basisLine(board, page, inset),
        Expanded(
          child: paged
              ? NotificationListener<ScrollNotification>(
                  onNotification: _pageScrolled,
                  child: PageViewEdgeGuard(
                    child: PageView.builder(
                      controller: _pagerFor(_pagerDesiredIndex),
                      allowImplicitScrolling: true,
                      itemCount: group.boards.length,
                      onPageChanged: _pageChanged,
                      // pad 遥控候选放宽一截先滚再找时，相邻
                      // 离屏榜的行会进候选集、右键串到邻榜；
                      // 非当前榜整页排除焦点（手机不排除，
                      // 触摸滑切与原遍历行为不变）。
                      itemBuilder: (context, index) => ExcludeFocus(
                        excluding:
                            form == FormFactor.pad &&
                            group.boards[index].id != board.id,
                        child: _boardPage(group.boards[index], inset),
                      ),
                    ),
                  ),
                )
              : _boardPage(board, inset),
        ),
      ],
    );
  }

  /// 单榜页：空/加载/错误也进分页器，左右滑不被状态页吞；
  /// 有内容时每榜独立滚动控制器 + 下拉刷新 + 触底翻页。
  Widget _boardPage(RankingBoard board, double inset) {
    final page = _pages[board.id];
    final items = page?.items ?? const <RankingItem>[];
    if (items.isEmpty) {
      if (_loadingBoards.contains(board.id) ||
          (!_pages.containsKey(board.id) &&
              !_boardErrors.containsKey(board.id))) {
        return StatusView.loading();
      }
      final error = _boardErrors[board.id];
      if (error != null) {
        return StatusView(
          title: tr('榜单加载失败'),
          message: error,
          icon: Icons.leaderboard_outlined,
          action: tr('重试'),
          autofocus: AppScope.of(context).television,
          onAction: () => unawaited(_loadBoard(board, force: true)),
        );
      }
      return StatusView(
        title: tr('这个榜单还没有内容'),
        icon: Icons.leaderboard_outlined,
      );
    }
    return RefreshIndicator(
      color: Colors.white,
      backgroundColor: V3.bgCard,
      onRefresh: () => _loadBoard(board, force: true),
      // 随 store 重建：行尾追剧胶囊切换后标签即时更新，
      // 行 element 复用、焦点不丢。
      child: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => ListView.builder(
          controller: _boardScroll(board),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(inset, 6, inset, 32),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final item = items[i];
            final upcoming = item.isUpcoming || board.isSubscribe;
            final form = AppScope.formFactorOf(context);
            final remote =
                form == FormFactor.pad || form == FormFactor.television;
            return _RankRow(
              item: item,
              repository: _repository,
              television: AppScope.of(context).television,
              upcoming: upcoming,
              reserved: upcoming && _book.isReserved(item.drama.id),
              onTap: () => upcoming
                  ? unawaited(_reserve(item.drama))
                  : _open(item.drama),
              onReserve: upcoming
                  ? () => unawaited(_reserve(item.drama))
                  : null,
              // 非预约行 pad/TV 行尾快速追剧；预约行已有预约钮
              // 不重复，手机/PC 不加钮。
              followed: widget.store.isFavorite(item.drama.id),
              onFollow: upcoming || !remote
                  ? null
                  : () => quickFollow(context, widget.store, item.drama),
            );
          },
        ),
      ),
    );
  }
}

/// 横滑胶囊行（照发现页 CategoryTabs 范式）：单行可滚、
/// 选中自动滚入居中。用 CapsuleScrollRow 全量建出胶囊，
/// 不用懒加载 ListView——切组停同名远榜/切源换批时选中
/// 胶囊可能在屏外远处未建出，ensureVisible 拿不到
/// context 就滚不进去，选中态留在屏外看不见。
/// 标签集变化（切组/切源）经 revealToken 触发滚入校正。
class _BoardChipRow extends StatelessWidget {
  const _BoardChipRow({
    required this.inset,
    required this.labels,
    required this.selected,
    required this.onTap,
    this.strong = false,
  });
  final double inset;
  final List<String> labels;
  final int selected;
  final bool strong;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    return SizedBox(
      height: (television ? V3.chipRowHeightTv : V3.chipRowHeight) + 12,
      child: CapsuleScrollRow(
        selectedIndex: selected,
        revealToken: labels.join('|'),
        padding: EdgeInsets.fromLTRB(inset, 10, inset, 2),
        spacing: V3.chipGap,
        children: [
          for (final (i, label) in labels.indexed)
            FocusRing(
              radius: V3.radiusPill,
              child: _BoardChip(
                label: label,
                selected: i == selected,
                strong: strong,
                television: television,
                onTap: () => onTap(i),
              ),
            ),
        ],
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.autofocus = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: V3.circleButton,
      shape: const CircleBorder(side: BorderSide(color: V3.glassCardBorder)),
      child: InkWell(
        customBorder: const CircleBorder(),
        autofocus: autofocus,
        onTap: onTap,
        child: SizedBox(
          width: V3.headerCircleSize,
          height: V3.headerCircleSize,
          child: Icon(
            icon,
            color: onTap == null ? V3.textSecondary : V3.textPrimary,
            size: 18,
          ),
        ),
      ),
    ),
  );
}

class _BoardChip extends StatelessWidget {
  const _BoardChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.strong = false,
    this.television = false,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// 第一排内容组字重更强，与第二排榜单分层，选中态同款白胶囊。
  final bool strong;
  final bool television;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? V3.pillWhite : V3.glassCard,
    borderRadius: BorderRadius.circular(V3.radiusPill),
    child: InkWell(
      borderRadius: BorderRadius.circular(V3.radiusPill),
      onTap: onTap,
      child: Container(
        height: television ? V3.chipHeightTv : V3.chipHeight,
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(
          horizontal: television ? V3.chipPaddingHTv : V3.chipPaddingH,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(V3.radiusPill),
          border: Border.all(
            color: selected ? V3.pillWhite : V3.glassCardBorder,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? V3.onPillWhite : V3.textSecondary,
            fontSize: television ? V3.fontChipTv : V3.fontChip,
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

class _RankRow extends StatefulWidget {
  const _RankRow({
    required this.item,
    required this.repository,
    required this.onTap,
    this.television = false,
    this.upcoming = false,
    this.reserved = false,
    this.onReserve,
    this.followed,
    this.onFollow,
  });
  final RankingItem item;
  final AppRepository repository;
  final bool television;
  final VoidCallback onTap;
  final bool upcoming;
  final bool reserved;
  final VoidCallback? onReserve;

  /// 行尾快速追剧（非预约行 pad/TV）：右键进钮、OK 切换。
  final bool? followed;
  final VoidCallback? onFollow;

  @override
  State<_RankRow> createState() => _RankRowState();
}

class _RankRowState extends State<_RankRow> {
  final _rowFocus = FocusNode(debugLabel: 'rank-row');
  final _trailingFocus = FocusNode(debugLabel: 'rank-trailing');

  @override
  void dispose() {
    _rowFocus.dispose();
    _trailingFocus.dispose();
    super.dispose();
  }

  /// 行尾钮（追剧/预约）在整行矩形内，几何遍历会排除
  /// 内嵌候选、右键落不到——显式段表：行右键进钮、钮
  /// 左键回行；钮上下冒泡页面 remotePageKey 走行列。
  /// 已预约钮禁用不拦截，右键交页面原地停。
  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final trailingEnabled =
        widget.onFollow != null || (widget.upcoming && !widget.reserved);
    if (!trailingEnabled) return KeyEventResult.ignored;
    final intended = intendedFocusNode();
    if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        (_rowFocus.hasPrimaryFocus || intended == _rowFocus)) {
      focusSync(_trailingFocus);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
        (_trailingFocus.hasPrimaryFocus || intended == _trailingFocus)) {
      focusSync(_rowFocus);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 指标按口径着色，文案始终接口原文。
  Color get _metricColor => switch (widget.item.metricType) {
    'score' => V3.rating,
    'expect' => V3.metricExpect,
    'share' || 'collect' || 'like' => V3.metricSocial,
    _ => V3.rating,
  };

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final drama = item.drama;
    final metric = item.metric.isNotEmpty
        ? item.metric
        : drama.heat.isNotEmpty
        ? tr('{0}热度', [drama.heat])
        : drama.views;
    final rankColor = switch (item.rank) {
      1 => V3.rankGold,
      2 => V3.rankSilver,
      3 => V3.rankBronze,
      _ => V3.textTertiary,
    };
    // 集数角标只显可信集数（displayEpisodes 滤掉 1000 这类
    // 占位值），预约榜未上线无集数不显，宁缺勿假。
    final episodes = drama.episodeLabel;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => _onKey(event),
      child: FocusRing(
        radius: V3.radiusCard,
        child: InkWell(
          focusNode: _rowFocus,
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(V3.radiusCard),
          focusColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: widget.television ? 64 : 52,
                  child: Text(
                    '${item.rank}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: rankColor,
                      fontSize: item.rank <= 3
                          ? (widget.television ? 40 : 34)
                          : (widget.television ? 30 : 26),
                      fontWeight: FontWeight.w900,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(V3.radiusPoster),
                      child: SizedBox(
                        width: widget.television ? 96 : 76,
                        height: widget.television ? 128 : 104,
                        child: CoverImage(
                          drama: drama,
                          repository: widget.repository,
                          placeholder: const ColoredBox(color: V3.bgCard),
                        ),
                      ),
                    ),
                    if (episodes.isNotEmpty)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(V3.radiusBadge),
                          ),
                          child: Text(
                            episodes,
                            style: const TextStyle(
                              fontSize: V3.fontBadge,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        drama.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: V3.textPrimary,
                          fontSize: widget.television ? 18 : V3.fontCardTitle,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      if (drama.category.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          drama.category,
                          style: const TextStyle(
                            color: V3.textTertiary,
                            fontSize: V3.fontCardSub,
                          ),
                        ),
                      ],
                      if (metric.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          metric,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _metricColor,
                            fontSize: V3.fontCardSub,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.upcoming) ...[
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    focusNode: _trailingFocus,
                    icon: Icon(
                      widget.reserved
                          ? Icons.event_available_rounded
                          : Icons.event_outlined,
                      size: 18,
                    ),
                    label: Text(widget.reserved ? tr('已预约') : tr('预约')),
                    onPressed: widget.reserved ? null : widget.onReserve,
                  ),
                ] else if (widget.onFollow != null) ...[
                  const SizedBox(width: 12),
                  FollowCapsuleButton(
                    followed: widget.followed ?? false,
                    onPressed: widget.onFollow!,
                    focusNode: _trailingFocus,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
