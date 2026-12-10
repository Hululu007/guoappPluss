import 'playback_session.dart';

/// 全局当前播放 session 注册点：播放页前台/后台接管时注册，
/// 供小智等任意页面发“暂停/下一集/第N集”指令。
///
/// 维护注册栈而非单个槽位：新会话注册顶到栈顶，注销后恢复
/// 栈里仍存活的上一会话（如停靠小条/听剧），不会被预开或
/// 预览句柄抢占后一注销就变成无人可指令。预开（未 engaged）
/// 与刷一刷预览会话不注册。
abstract final class CurrentPlayback {
  static final _sessions = <PlaybackSession>[];

  static PlaybackSession? get session {
    _prune();
    return _sessions.isEmpty ? null : _sessions.last;
  }

  static void register(PlaybackSession session) {
    if (session.preview || !session.engaged || !session.usable) return;
    _sessions.removeWhere((item) => identical(item, session));
    _sessions.add(session);
    _prune();
  }

  static void unregister(PlaybackSession session) {
    _sessions.removeWhere((item) => identical(item, session));
    _prune();
  }

  /// 已关闭/已切用户（usable 为假）的会话不再是当前播放，
  /// 恢复时跳过它们落到仍存活的停靠会话。
  static void _prune() {
    _sessions.removeWhere((item) => !item.usable);
  }
}
