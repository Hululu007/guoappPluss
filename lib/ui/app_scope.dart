import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../background_playback.dart';
import '../core_bridge.dart';
import '../webdav_sync.dart';

enum FormFactor { phone, pad, window, television }

const televisionInset = 58.0;

bool get desktopPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  _ => false,
};

enum _Breakpoint {
  formFactor,
  roomy,
  wideSearch,
  playerRoomy,
  sidebarRoomy,
  ultraWide,
}

FormFactor _autoFormFactor(Size size) {
  if (desktopPlatform) {
    return size.width >= 600 ? FormFactor.window : FormFactor.phone;
  }
  return size.shortestSide >= 600 ? FormFactor.pad : FormFactor.phone;
}

class WindowBreakpoints extends StatelessWidget {
  const WindowBreakpoints({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return _WindowBreakpointsModel(
      formFactor: _autoFormFactor(size),
      roomy: size.width >= 840,
      wideSearch: size.width >= 900,
      playerRoomy: size.width - 32 >= 840,
      // 侧栏展开另需高度够（横屏矮屏收窄）；V3 窗口超宽才展开带字侧栏。
      sidebarRoomy: size.width >= 840 && size.height >= 540,
      ultraWide: size.width >= 1560,
      child: child,
    );
  }
}

class _WindowBreakpointsModel extends InheritedModel<_Breakpoint> {
  const _WindowBreakpointsModel({
    required this.formFactor,
    required this.roomy,
    required this.wideSearch,
    required this.playerRoomy,
    required this.sidebarRoomy,
    required this.ultraWide,
    required super.child,
  });

  final FormFactor formFactor;
  final bool roomy;
  final bool wideSearch;
  final bool playerRoomy;
  final bool sidebarRoomy;
  final bool ultraWide;

  static _WindowBreakpointsModel? maybeOf(
    BuildContext context,
    _Breakpoint aspect,
  ) => InheritedModel.inheritFrom<_WindowBreakpointsModel>(
    context,
    aspect: aspect,
  );

  @override
  bool updateShouldNotify(_WindowBreakpointsModel oldWidget) =>
      formFactor != oldWidget.formFactor ||
      roomy != oldWidget.roomy ||
      wideSearch != oldWidget.wideSearch ||
      playerRoomy != oldWidget.playerRoomy ||
      sidebarRoomy != oldWidget.sidebarRoomy ||
      ultraWide != oldWidget.ultraWide;

  @override
  bool updateShouldNotifyDependent(
    _WindowBreakpointsModel oldWidget,
    Set<_Breakpoint> dependencies,
  ) {
    for (final aspect in dependencies) {
      final changed = switch (aspect) {
        _Breakpoint.formFactor => formFactor != oldWidget.formFactor,
        _Breakpoint.roomy => roomy != oldWidget.roomy,
        _Breakpoint.wideSearch => wideSearch != oldWidget.wideSearch,
        _Breakpoint.playerRoomy => playerRoomy != oldWidget.playerRoomy,
        _Breakpoint.sidebarRoomy => sidebarRoomy != oldWidget.sidebarRoomy,
        _Breakpoint.ultraWide => ultraWide != oldWidget.ultraWide,
      };
      if (changed) return true;
    }
    return false;
  }
}

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.repository,
    this.webDavSync,
    this.backgroundPlayback,
    this.formFactor,
    this.systemColorAvailable = false,
    this.version = '',
    required super.child,
  });
  final AppRepository repository;
  final WebDavSyncController? webDavSync;
  final BackgroundPlaybackController? backgroundPlayback;
  final FormFactor? formFactor;
  final bool systemColorAvailable;
  final String version;

  bool get television => formFactor == FormFactor.television;

  static AppScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!;

  static FormFactor formFactorOf(BuildContext context) {
    if (of(context).formFactor case final form?) return form;
    if (_WindowBreakpointsModel.maybeOf(context, _Breakpoint.formFactor)
        case final model?) {
      return model.formFactor;
    }
    return _autoFormFactor(MediaQuery.sizeOf(context));
  }

  static bool roomyOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(context, _Breakpoint.roomy)?.roomy ??
      MediaQuery.sizeOf(context).width >= 840;

  static bool wideSearchOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.wideSearch,
      )?.wideSearch ??
      MediaQuery.sizeOf(context).width >= 900;

  static bool sidebarRoomyOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.sidebarRoomy,
      )?.sidebarRoomy ??
      (MediaQuery.sizeOf(context).width >= 840 &&
          MediaQuery.sizeOf(context).height >= 540);

  static bool ultraWideOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.ultraWide,
      )?.ultraWide ??
      MediaQuery.sizeOf(context).width >= 1560;

  static bool playerRoomyOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.playerRoomy,
      )?.playerRoomy ??
      MediaQuery.sizeOf(context).width - 32 >= 840;

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      repository != oldWidget.repository ||
      webDavSync != oldWidget.webDavSync ||
      backgroundPlayback != oldWidget.backgroundPlayback ||
      formFactor != oldWidget.formFactor ||
      systemColorAvailable != oldWidget.systemColorAvailable ||
      version != oldWidget.version;
}
