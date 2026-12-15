import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';

abstract final class Motion {
  static const short = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const long = Duration(milliseconds: 300);

  static const enter = Easing.emphasizedDecelerate;
  static const exit = Easing.emphasizedAccelerate;
  static const standard = Easing.standard;

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration duration) {
    if (reduced(context)) return Duration.zero;
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    if (scope?.television ?? false) {
      return duration > short ? short : duration;
    }
    return duration;
  }
}

class _FadeScalePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadeScalePageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.long;

  @override
  Duration get reverseTransitionDuration => Motion.medium;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final reduced = Motion.reduced(context);
    Widget transition() {
      if (reduced) return child;
      final enter = CurvedAnimation(
        parent: animation,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      return FadeTransition(
        opacity: enter,
        child: ScaleTransition(
          scale: Tween(begin: 0.92, end: 1.0).animate(enter),
          child: child,
        ),
      );
    }

    if (defaultTargetPlatform != TargetPlatform.android || reduced) {
      return transition();
    }
    // 预测式返回跟手预览：手势期间路由动画被压到接近 0（露出下层页），
    // 若还套淡入缩放转场，当前页会被淡到几乎透明、预览等于没有。
    // 手势期间改渲染原始页，只由 _BackGesture 的位移/缩放/圆角跟手。
    return _BackGesture(route: route, rawChild: child, child: transition());
  }
}

class _BackGesture extends StatefulWidget {
  const _BackGesture({
    required this.route,
    required this.rawChild,
    required this.child,
  });
  final PageRoute<dynamic> route;

  /// 未套转场动画的原始页：预测式返回手势期间用它跟手预览，
  /// 避免路由动画压到 0 时把当前页淡没。
  final Widget rawChild;
  final Widget child;

  @override
  State<_BackGesture> createState() => _BackGestureState();
}

class _BackGestureState extends State<_BackGesture>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _held = .9999;

  late final _progress = AnimationController(vsync: this);
  var _edge = SwipeEdge.left;
  var _active = false;
  var _committed = false;

  /// 提交返回那一刻的进度：退场淡出按剩余行程归一化，不跳变。
  var _commitFrom = 0.0;

  PageRoute<dynamic> get _route => widget.route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _route.animation?.removeStatusListener(_opened);
    _progress.dispose();
    super.dispose();
  }

  bool get _canPop {
    final route = _route;
    final navigator = route.navigator;
    return navigator != null &&
        !navigator.userGestureInProgress &&
        route.isCurrent &&
        !route.isFirst &&
        !route.fullscreenDialog &&
        !route.willHandlePopInternally &&
        route.popDisposition != RoutePopDisposition.doNotPop;
  }

  void _opened(AnimationStatus status) {
    if (!status.isCompleted) return;
    _route.animation?.removeStatusListener(_opened);
    if (_active && !_committed) {
      _route.handleUpdateBackGestureProgress(progress: _held);
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    if (_active && !_committed) {
      _progress.value = backEvent.progress;
      return true;
    }
    if (!_canPop) return false;
    _route.navigator!.didStartUserGesture();
    final animation = _route.animation!;
    if (animation.isCompleted) {
      _route.handleUpdateBackGestureProgress(progress: _held);
    } else {
      animation.addStatusListener(_opened);
    }
    setState(() {
      _active = true;
      _committed = false;
      _edge = backEvent.swipeEdge;
    });
    _progress.value = backEvent.progress.clamp(0.0, 1.0);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_active || _committed) return;
    // 单一重建路径：只写进度控制器，由 build 里的
    // AnimatedBuilder 监听通知重建转场层。手势回调里再
    // setState 会让 _BackGesture 整层跟着每帧重建一遍，
    // 与 AnimatedBuilder 的通知叠加掉帧。AnimatedBuilder
    // 在 build 中位置/类型恒定，路由转场重建时 State 与
    // 监听都保留，不存在监听落旧 State 的问题；_active/
    // _committed/_edge 这类低频状态变化才走 setState。
    _progress.value = backEvent.progress.clamp(0.0, 1.0);
  }

  @override
  void handleCancelBackGesture() {
    if (!_active || _committed) return;
    _progress
        .animateTo(
          0,
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
        )
        .whenCompleteOrCancel(() {
          if (!mounted || !_active || _committed || _progress.value > 0) {
            return;
          }
          _route.animation?.removeStatusListener(_opened);
          // 预览已滑回原位：路由动画直接 snap 回 1 再切回转场层，
          // 不能走 handleCancelBackGesture 的 forward，否则页面会
          // 从透明再淡入一次（闪一下）。
          _route.handleUpdateBackGestureProgress(progress: 0);
          setState(() => _active = false);
          _route.navigator?.didStopUserGesture();
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!_active || _committed) return;
    _route.animation?.removeStatusListener(_opened);
    final navigator = _route.navigator!;
    setState(() {
      _committed = true;
      _commitFrom = _progress.value;
    });
    // 跟手位置继续滑出并淡出，动画走完再真正 pop；
    // 路由动画已被压到接近 0，直接 pop 只会瞬间消失。
    _progress
        .animateTo(
          1,
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
        )
        .whenCompleteOrCancel(() {
          if (!mounted) return;
          navigator.pop();
          navigator.didStopUserGesture();
        });
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    // 预览/退场期间不接点击，免得另一根手指点中正在退出的页。
    ignoring: _active,
    child: AnimatedBuilder(
      animation: _progress,
      builder: (context, child) => _BackGestureTransition(
        progress: _progress.value,
        edge: _edge,
        fadeFrom: _committed ? _commitFrom : null,
        child: child!,
      ),
      child: _active ? widget.rawChild : widget.child,
    ),
  );
}

class _BackGestureTransition extends StatelessWidget {
  const _BackGestureTransition({
    required this.progress,
    required this.edge,
    this.fadeFrom,
    required this.child,
  });
  final double progress;
  final SwipeEdge edge;

  /// 提交返回时的起始进度；非空表示正在退场，按剩余行程淡出。
  final double? fadeFrom;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final progress = this.progress.clamp(0.0, 1.0);
    final width = MediaQuery.sizeOf(context).width;
    final shift = (width / 20 - 8) * progress;
    Widget page = Transform.translate(
      offset: Offset(edge == SwipeEdge.left ? shift : -shift, 0),
      child: Transform.scale(
        scale: 1 - 0.1 * progress,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(32 * progress),
          clipBehavior: progress > 0 ? Clip.antiAlias : Clip.none,
          child: child,
        ),
      ),
    );
    if (fadeFrom case final from?) {
      final remaining = (1 - from).clamp(0.01, 1.0);
      page = Opacity(
        opacity: ((1 - progress) / remaining).clamp(0.0, 1.0),
        child: page,
      );
    }
    return page;
  }
}

class _FadePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadePageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.short;

  @override
  Duration get reverseTransitionDuration => Motion.short;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Motion.reduced(context)) return child;
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Motion.standard),
      child: child,
    );
  }
}

PageTransitionsTheme pageTransitions({required bool television}) {
  if (television) {
    const fade = _FadePageTransitionsBuilder();
    return const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: fade,
        TargetPlatform.iOS: fade,
        TargetPlatform.macOS: fade,
        TargetPlatform.windows: fade,
        TargetPlatform.linux: fade,
        TargetPlatform.fuchsia: fade,
      },
    );
  }
  const scale = _FadeScalePageTransitionsBuilder();
  return const PageTransitionsTheme(
    builders: {
      TargetPlatform.android: scale,
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: scale,
      TargetPlatform.linux: scale,
      TargetPlatform.fuchsia: scale,
    },
  );
}

Route<T> fadeRoute<T>(WidgetBuilder builder, {RouteSettings? settings}) =>
    PageRouteBuilder<T>(
      settings: settings,
      transitionDuration: Motion.medium,
      reverseTransitionDuration: Motion.short,
      pageBuilder: (context, _, _) => builder(context),
      transitionsBuilder: (context, animation, _, child) =>
          Motion.reduced(context)
          ? child
          : FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Motion.standard,
              ),
              child: child,
            ),
    );
