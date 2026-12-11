import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_language.dart';
import '../../current_playback.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../xiaozhi/xiaozhi_account.dart';
import '../../xiaozhi/xiaozhi_agent.dart';
import '../../xiaozhi/xiaozhi_device.dart';
import '../../xiaozhi/xiaozhi_local.dart';
import '../../xiaozhi/xiaozhi_memory.dart';
import '../../xiaozhi/xiaozhi_store.dart';
import '../../xiaozhi/xiaozhi_tools.dart';
import '../../xiaozhi/xiaozhi_voice.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../v3/v3_tokens.dart';
import '../widgets/cover_image.dart';
import 'xiaozhi_login.dart';

/// 打开小智面板：手机底部玻璃面板，TV/桌面居中 Dialog。
Future<void> showXiaozhiPanel(
  BuildContext context, {
  required LocalStore store,
}) {
  final form = AppScope.formFactorOf(context);
  final panel = XiaozhiPanel(store: store);
  if (form == FormFactor.phone || form == FormFactor.pad) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => panel,
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
        child: panel,
      ),
    ),
  );
}

class _Bubble {
  _Bubble({
    required this.mine,
    this.text = '',
    this.cards = const [],
    this.label = '',
  });
  final bool mine;
  String text;
  final List<Drama> cards;
  final String label;
}

class XiaozhiPanel extends StatefulWidget {
  const XiaozhiPanel({super.key, required this.store});
  final LocalStore store;

  @override
  State<XiaozhiPanel> createState() => _XiaozhiPanelState();
}

class _XiaozhiPanelState extends State<XiaozhiPanel> {
  late final _xstore = XiaozhiStore(widget.store);
  late final _device = XiaozhiDevice(_xstore);
  late final _account = XiaozhiAccount(_xstore);
  late final _memory = XiaozhiMemory(_xstore);
  late final _tools = XiaozhiTools(
    repository: AppScope.of(context).repository,
    store: widget.store,
    memory: _memory,
  );
  late final _local = XiaozhiLocal(
    store: widget.store,
    memory: _memory,
    tools: _tools,
  );
  XiaozhiAgent? _agent;

  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _bubbles = <_Bubble>[];
  _Bubble? _assistantBubble;
  String _status = '正在准备…';
  bool _connected = false;
  bool _statusError = false;
  bool _ready = false;
  bool _busy = false;
  String _pendingAfterBind = '';

  // 长按说话状态：声纹电平历史、时长、上滑取消、松手等结果。
  final _voice = XiaozhiVoice();
  bool _voicePressing = false;
  bool _recording = false;
  bool _voiceFinishing = false;
  bool _voiceCancelArmed = false;
  double _voiceStartY = 0;
  DateTime? _voiceStartedAt;
  Duration _voiceElapsed = Duration.zero;
  String _voicePartial = '';
  final _voiceLevels = <double>[];
  Timer? _voiceTimer;
  Timer? _voiceFinishTimeout;

  bool get _bound => _device.bound;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _voiceTimer?.cancel();
    _voiceFinishTimeout?.cancel();
    _voice.dispose();
    unawaited(_agent?.close());
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    await _xstore.load();
    if (!mounted) return;
    // 恢复可见聊天记录。
    for (final item in _memory.chat) {
      _bubbles.add(
        _Bubble(
          mine: item.mine,
          text: item.text,
          cards: item.cards,
          label: item.label,
        ),
      );
    }
    if (_bubbles.isEmpty) {
      _bubbles.add(_Bubble(mine: false, text: '我是小智，找剧搭子。说个题材，或者让我按口味推荐。'));
    }
    setState(() => _ready = true);
    _scrollDown();
    await _device.refresh();
    if (!mounted) return;
    setState(() {});
    if (_account.signedIn) {
      unawaited(_verifyAndSync());
    }
    if (_bound) {
      _connectAgent();
    } else {
      _setStatus('设备未绑定 · 本地找剧可用，登录后解锁云端对话', false, false);
    }
  }

  /// 已登录：确认智能体还在、设备真绑上了，并同步人设；失效自动换码重绑。
  Future<void> _verifyAndSync() async {
    final health = await _account.verifyDeviceBinding(_device.deviceId);
    if (!mounted) return;
    switch (health) {
      case '正常':
        if (!_bound) await _device.markBound();
        final result = await _account.ensureAgentPrompt();
        if (!mounted) return;
        if (result.startsWith('提示词同步失败')) {
          _setStatus('小智提示词没同步上：${result.substring(8)}', _connected, true);
        } else if (result.startsWith('配置提醒')) {
          _setStatus(result, _connected, true);
        }
        if (_agent == null) _connectAgent();
        setState(() {});
      case '没有智能体':
      case '绑定已失效':
      case '设备未绑定':
        await _recoverDeleted(health);
      default:
        break;
    }
  }

  Future<void> _recoverDeleted(String reason) async {
    await _account.forgetBoundAgent();
    await _device.refresh();
    if (!mounted) return;
    if (_device.code.length == 6 && _account.signedIn) {
      final bind = await _account.bindDevice(_device.code);
      if (!mounted) return;
      if (bind.ok) {
        await _device.markBound();
        if (!mounted) return;
        setState(() {});
        await _agent?.reconnectNow(force: true);
        if (_agent == null) _connectAgent();
        _setStatus('已自动重新绑定小智', _connected, false);
        return;
      }
    }
    await _device.markUnbound(_device.code);
    if (!mounted) return;
    setState(() {});
    _setStatus('原智能体已删除，点“手机号登录激活”重新绑定', false, true);
  }

  void _connectAgent() {
    _agent ??= XiaozhiAgent(
      device: _device,
      tools: _tools,
      version: AppScope.of(context).version,
      onStatus: (text, connected, error) {
        if (mounted) _setStatus(text, connected, error);
      },
      onAssistant: _onAssistant,
      onCards: (rows, label) {
        if (!mounted) return;
        _addBubble(_Bubble(mine: false, cards: rows, label: label));
        _memory.addChat(mine: false, cards: rows, label: label);
      },
      onOpen: (drama, episode) => unawaited(_openDrama(drama, episode)),
      onPlayerAction: _runPlayerAction,
    );
    unawaited(_agent!.connect());
  }

  void _setStatus(String text, bool connected, bool error) {
    if (!mounted) return;
    setState(() {
      _status = text;
      _connected = connected;
      _statusError = error;
    });
  }

  void _addBubble(_Bubble bubble) {
    if (!mounted) return;
    setState(() => _bubbles.add(bubble));
    _scrollDown();
  }

  void _say(String text) {
    _addBubble(_Bubble(mine: false, text: text));
    _memory.addChat(mine: false, text: text);
    _memory.addTurn('assistant', text);
  }

  void _onAssistant(String text, bool done) {
    if (!mounted) return;
    if (text.isNotEmpty) {
      final clean = _sanitizeTitles(text);
      setState(() {
        if (_assistantBubble == null) {
          _assistantBubble = _Bubble(mine: false, text: clean);
          _bubbles.add(_assistantBubble!);
        } else {
          _assistantBubble!.text += clean;
        }
      });
      _scrollDown();
    }
    if (done && _assistantBubble != null) {
      final full = _assistantBubble!.text;
      _assistantBubble = null;
      if (full.isNotEmpty) {
        _memory.addChat(mine: false, text: full);
        _memory.addTurn('assistant', full);
      }
    }
  }

  /// 防幻觉：模型编造的《片名》与卡片对不上时改写为“这部”。
  String _sanitizeTitles(String text) {
    final known = {
      for (final drama in _memory.pushed) drama.title,
      if (_memory.current != null) _memory.current!.drama.title,
    };
    if (known.isEmpty) return text;
    return text.replaceAllMapped(RegExp(r'《([^》]{1,40})》'), (match) {
      final title = match.group(1)!;
      return known.contains(title) ? match.group(0)! : '这部';
    });
  }

  Future<void> _openDrama(Drama drama, int? episode) async {
    _memory.rememberOpened(drama);
    if (!mounted) return;
    await openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: drama,
        autoplay: true,
        initialEpisode: episode,
      ),
    );
  }

  void _runPlayerAction(String action) {
    final session = CurrentPlayback.session;
    if (session == null) return;
    switch (action) {
      case 'play':
        session.setPlaying(true);
      case 'pause':
        session.pause();
      case 'next':
        unawaited(session.next());
      case 'previous':
        unawaited(session.previous());
      case 'repeat':
        unawaited(session.seekTo(Duration.zero));
        session.setPlaying(true);
      default:
        if (action.startsWith('episode:')) {
          final number = int.tryParse(action.substring(8));
          if (number == null) return;
          final index = session.detail.episodes.indexWhere(
            (e) => e.number == number,
          );
          if (index >= 0) session.start(index);
        }
    }
    // 正在看回写记忆。
    _memory.rememberViewing(session.detail.drama, session.episode.number);
  }

  Future<void> _send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    _assistantBubble = null;
    _addBubble(_Bubble(mine: true, text: text));
    _memory.addChat(mine: true, text: text);
    _memory.addTurn('user', text);
    setState(() => _busy = true);
    try {
      // 本地指令层先接；未绑定时本地同样可用。
      final local = await _local.handle(text);
      if (!mounted) return;
      if (local.handled) {
        if (local.cards.isNotEmpty) {
          _addBubble(
            _Bubble(mine: false, cards: local.cards, label: local.label),
          );
          _memory.addChat(mine: false, cards: local.cards, label: local.label);
        }
        if (local.say.isNotEmpty) _say(local.say);
        if (local.action.isNotEmpty) _runPlayerAction(local.action);
        if (local.openDrama != null) {
          await _openDrama(local.openDrama!, local.openEpisode);
        }
        return;
      }
      if (!_bound) {
        // 先向官方确认一次绑定状态，真绑了就继续这句。
        await _device.refresh();
        if (!mounted) return;
        if (!_bound) {
          _pendingAfterBind = text;
          _say('这台设备还没绑定小智。先点上面的“手机号登录激活”，绑定好我马上接着帮你办，不用再说一遍。');
          _setStatus('设备未绑定 · 先登录绑定，绑定后自动继续', false, true);
          setState(() {});
          return;
        }
        _connectAgent();
      }
      _connectAgent();
      _agent!.send(text);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loginAndBind() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      // 桌面无统一 WebView：系统浏览器登录 + 激活卡手动添加。
      await launchUrl(Uri.parse('https://xiaozhi.me/login'));
      _say('已在浏览器打开小智登录页。登录后在控制台添加设备，输入上面的 6 位激活码即可。');
      return;
    }
    final token = await openPage<String>(
      context,
      (_) => const XiaozhiLoginPage(),
    );
    if (!mounted || token == null || token.isEmpty) return;
    await _account.saveToken(token);
    await _device.refresh();
    if (!mounted) return;
    if (_device.code.length != 6) {
      // 可能已绑定过：核对设备绑定。
      final health = await _account.verifyDeviceBinding(_device.deviceId);
      if (!mounted) return;
      if (health == '正常') {
        await _device.markBound();
        await _afterBound();
        return;
      }
      _say('激活码还没准备好，点“立即检测一次”再试。');
      setState(() {});
      return;
    }
    final bind = await _account.bindDevice(_device.code);
    if (!mounted) return;
    if (bind.ok) {
      await _device.markBound();
      await _afterBound();
    } else {
      _say(bind.message);
      setState(() {});
    }
  }

  Future<void> _afterBound() async {
    if (!mounted) return;
    setState(() {});
    _say('绑定好了，我在线了。');
    if (_agent == null) {
      _connectAgent();
    } else {
      await _agent!.reconnectNow(force: true);
    }
    final pending = _pendingAfterBind;
    _pendingAfterBind = '';
    if (pending.isNotEmpty && mounted) {
      // 绑定前说的话自动续办（不重复上屏）。
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (mounted) _agent?.send(pending);
    }
  }

  Future<void> _detectOnce() async {
    _setStatus('正在检测绑定状态…', _connected, false);
    await _device.refresh();
    if (!mounted) return;
    if (_account.signedIn) {
      final health = await _account.verifyDeviceBinding(_device.deviceId);
      if (!mounted) return;
      if (health == '正常' && !_bound) {
        await _device.markBound();
        await _afterBound();
        return;
      }
    }
    setState(() {});
    _setStatus(
      _bound ? '已绑定小智账号' : '设备未绑定 · 本地找剧可用，登录后解锁云端对话',
      _connected,
      !_bound,
    );
    if (_bound && _agent == null) _connectAgent();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: V3.medium,
        curve: V3.ease,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.82;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: V3Glass(
        radius: 24,
        color: V3.bgPrimary.withValues(alpha: 0.92),
        child: SizedBox(
          height: height,
          child: Column(
            children: [
              _header(),
              if (_ready && !_bound) _activationCard(),
              Expanded(child: _chatList()),
              _chips(),
              if (_recording || _voiceFinishing) _voiceOverlay(),
              _inputRow(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 10),
      Container(
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.28),
          borderRadius: BorderRadius.circular(999),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Row(
          spacing: 12,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: Color(0xFF3A2320),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.smart_toy_rounded,
                size: 22,
                color: Color(0xFFFF7A59),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Flexible(
                        child: Text(
                          tr('小智 AI 找剧助手'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: V3.textPrimary,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color:
                              (_bound
                                      ? const Color(0xFF34D399)
                                      : const Color(0xFFF59E0B))
                                  .withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _bound ? tr('已绑定') : tr('待绑定设备'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: _bound
                                ? const Color(0xFF34D399)
                                : const Color(0xFFFBBF24),
                          ),
                        ),
                      ),
                    ],
                  ),
                  GestureDetector(
                    onTap: () => unawaited(_agent?.reconnectNow()),
                    child: Text(
                      '${_device.deviceId.isEmpty ? _status : '${tr('设备 ID')}：${_device.deviceId} · $_status'}'
                      '${_xstore.secretsDegraded ? ' · ${tr('凭据库不可用：登录状态可能无法保存')}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _statusError
                            ? const Color(0xFFF59E0B)
                            : _connected
                            ? const Color(0xFF34D399)
                            : V3.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: tr('清空聊天'),
              icon: const Icon(
                Icons.more_horiz_rounded,
                color: V3.textTertiary,
              ),
              onPressed: () async {
                await _memory.clearChat();
                if (!mounted) return;
                setState(() {
                  _bubbles
                    ..clear()
                    ..add(_Bubble(mine: false, text: '聊天已清空。想看什么题材？'));
                });
              },
            ),
            IconButton(
              icon: const Icon(Icons.close, color: V3.textTertiary),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
      Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
    ],
  );

  Widget _activationCard() => Container(
    margin: const EdgeInsets.fromLTRB(14, 14, 14, 6),
    padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.05),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.link_rounded, size: 28, color: Color(0xFFFF7A59)),
        const SizedBox(height: 12),
        Text(
          tr('请先在小智控制台绑定此设备'),
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: V3.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        Align(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xFF3A2A20),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFFBBF24),
                  ),
                ),
                Flexible(
                  child: Text(
                    tr('正在自动检测配对状态，绑定后自动连接'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: V3.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Align(
          child: Container(
            constraints: const BoxConstraints(minWidth: 220),
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Text(
              _device.code.isEmpty ? '------' : _device.code,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 34,
                fontWeight: FontWeight.w800,
                letterSpacing: 6,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '${tr('设备 MAC')}：${_device.deviceId}',
          textAlign: TextAlign.center,
          style: const TextStyle(color: V3.textTertiary, fontSize: 13),
        ),
        const SizedBox(height: 16),
        Row(
          spacing: 12,
          children: [
            Expanded(
              child: _activationButton(
                icon: Icons.copy_rounded,
                label: tr('复制激活码'),
                dark: true,
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: _device.code));
                  if (mounted) _say(tr('激活码已复制，去控制台粘贴绑定就行。'));
                },
              ),
            ),
            Expanded(
              child: _activationButton(
                icon: Icons.open_in_new_rounded,
                label: tr('去控制台绑'),
                dark: false,
                onTap: () =>
                    unawaited(launchUrl(Uri.parse('https://xiaozhi.me/login'))),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _activationButton(
          icon: Icons.phone_iphone_rounded,
          label: tr('手机号登录激活'),
          dark: false,
          onTap: () => unawaited(_loginAndBind()),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: () => unawaited(_detectOnce()),
          child: Text(
            tr('立即检测一次'),
            style: const TextStyle(color: V3.textTertiary, fontSize: 14),
          ),
        ),
        Text(
          tr('绑定后可云端对话找剧；未绑定本地找剧照常可用。对话经小智云端处理。'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: V3.textTertiary, fontSize: 12),
        ),
      ],
    ),
  );

  /// 激活卡胶囊按钮：高 48；深色=深灰底白字，浅色=白底黑字。
  Widget _activationButton({
    required IconData icon,
    required String label,
    required bool dark,
    required VoidCallback onTap,
  }) => Material(
    color: dark ? const Color(0xFF2E2C2A) : V3.pillWhite,
    shape: const StadiumBorder(),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 48,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 8,
          children: [
            Icon(icon, size: 19, color: dark ? Colors.white : V3.onPillWhite),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: dark ? Colors.white : V3.onPillWhite,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _chatList() => ListView.builder(
    controller: _scroll,
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    itemCount: _bubbles.length,
    itemBuilder: (context, index) {
      final bubble = _bubbles[index];
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: bubble.mine
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            if (bubble.text.isNotEmpty)
              Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.78,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  gradient: bubble.mine ? V3.accentGradient : null,
                  color: bubble.mine
                      ? null
                      : Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  bubble.text,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            if (bubble.cards.isNotEmpty) ...[
              if (bubble.label.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 6),
                  child: Text(
                    bubble.label,
                    style: const TextStyle(
                      color: V3.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ),
              SizedBox(
                height: 196,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: bubble.cards.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, i) => _card(bubble.cards[i]),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _card(Drama drama) => GestureDetector(
    onTap: () {
      _memory.anchorTo(drama);
      unawaited(_openDrama(drama, null));
    },
    child: SizedBox(
      width: 104,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(V3.radiusPoster),
            child: SizedBox(
              width: 104,
              height: 140,
              child: DramaCover(drama: drama, radius: V3.radiusPoster),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            drama.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: V3.textPrimary, fontSize: 13),
          ),
          Text(
            [
              if (drama.category.isNotEmpty) drama.category,
              if (drama.episodes > 0) tr('共{0}集', [drama.episodes]),
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: V3.textTertiary, fontSize: 11),
          ),
        ],
      ),
    ),
  );

  Widget _chips() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
    child: Row(
      children: [
        for (final chip in const ['按口味推荐', '热门榜单', '继续观看', '追剧更新', '推荐一部玄幻的'])
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              label: Text(chip),
              onPressed: () => unawaited(_send(chip)),
            ),
          ),
      ],
    ),
  );

  // ---- 长按说话：按下录音（声纹+时长），上滑取消，松手转文字直接发送 ----

  Future<void> _voiceDown(PointerDownEvent event) async {
    if (_busy || _recording || _voiceFinishing) return;
    _voicePressing = true;
    _voiceStartY = event.position.dy;
    _voiceCancelArmed = false;
    final ok = await _voice.ensurePermission(
      onDenied: (message, _) {
        if (mounted) _setStatus(message, _connected, true);
      },
    );
    if (!mounted || !ok) {
      _voicePressing = false;
      return;
    }
    if (!_voicePressing) {
      // 申请权限期间已松手：这次不录，提示再按住说。
      _setStatus(tr('按住麦克风说话，松开发送'), _connected, false);
      return;
    }
    _voice.onLevel = (level) {
      if (!mounted || !_recording) return;
      setState(() {
        _voiceLevels.add(level);
        if (_voiceLevels.length > 28) _voiceLevels.removeAt(0);
      });
    };
    _voice.onPartial = (text) {
      if (mounted && _recording) setState(() => _voicePartial = text);
    };
    _voice.onFinal = _voiceFinal;
    _voice.onError = _voiceError;
    try {
      await _voice.start();
    } on PlatformException catch (e) {
      _voicePressing = false;
      if (mounted) {
        _setStatus(e.message ?? tr('语音识别启动失败'), _connected, true);
      }
      return;
    }
    if (!mounted) return;
    if (!_voicePressing) {
      await _voice.cancel();
      return;
    }
    setState(() {
      _recording = true;
      _voicePartial = '';
      _voiceLevels.clear();
      _voiceElapsed = Duration.zero;
      _voiceStartedAt = DateTime.now();
    });
    _voiceTimer?.cancel();
    _voiceTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted || !_recording || _voiceStartedAt == null) return;
      setState(
        () => _voiceElapsed = DateTime.now().difference(_voiceStartedAt!),
      );
      // 最长 60 秒自动松手发送，避免一直占着麦克风。
      if (_voiceElapsed.inSeconds >= 60) _voiceUp();
    });
  }

  void _voiceMove(PointerMoveEvent event) {
    if (!_recording) return;
    final armed = _voiceStartY - event.position.dy > 60;
    if (armed != _voiceCancelArmed) {
      setState(() => _voiceCancelArmed = armed);
    }
  }

  void _voiceUp() {
    final wasPressing = _voicePressing;
    _voicePressing = false;
    if (!_recording) return;
    _voiceTimer?.cancel();
    if (_voiceCancelArmed) {
      setState(() {
        _recording = false;
        _voiceCancelArmed = false;
        _voicePartial = '';
      });
      unawaited(_voice.cancel());
      _setStatus(tr('已取消语音'), _connected, false);
      return;
    }
    if (wasPressing && _voiceElapsed.inMilliseconds < 400) {
      setState(() => _recording = false);
      unawaited(_voice.cancel());
      _setStatus(tr('按住麦克风说话，松开发送'), _connected, false);
      return;
    }
    setState(() {
      _recording = false;
      _voiceFinishing = true;
    });
    unawaited(_voice.stop());
    // 个别引擎松手后不回最终结果：超时用已识别的 partial 兜底。
    _voiceFinishTimeout?.cancel();
    _voiceFinishTimeout = Timer(const Duration(milliseconds: 2500), () {
      if (!mounted || !_voiceFinishing) return;
      _voiceFinal(_voicePartial);
    });
  }

  void _voiceFinal(String text) {
    _voiceFinishTimeout?.cancel();
    if (!mounted) return;
    final clean = text.trim();
    setState(() {
      _voiceFinishing = false;
      _voicePartial = '';
    });
    if (clean.isEmpty) {
      _setStatus(tr('没听清，再按住说一遍'), _connected, true);
      return;
    }
    // 转好的文字先填输入框，再直接发送。
    _input.text = clean;
    unawaited(_send(clean));
  }

  void _voiceError(String message) {
    _voiceFinishTimeout?.cancel();
    if (!mounted) return;
    final partial = _voicePartial.trim();
    final finishing = _voiceFinishing;
    setState(() {
      _recording = false;
      _voiceFinishing = false;
      _voicePartial = '';
    });
    _voiceTimer?.cancel();
    if (finishing && partial.isNotEmpty) {
      _input.text = partial;
      unawaited(_send(partial));
      return;
    }
    _setStatus(message, _connected, true);
  }

  Widget _voiceOverlay() {
    final seconds = (_voiceElapsed.inMilliseconds / 1000).toStringAsFixed(1);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: _voiceCancelArmed
            ? const Color(0xFF7F1D1D).withValues(alpha: 0.92)
            : Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _voiceCancelArmed
                    ? Icons.delete_outline_rounded
                    : Icons.mic_rounded,
                size: 18,
                color: _voiceCancelArmed
                    ? const Color(0xFFFCA5A5)
                    : const Color(0xFFFF7A59),
              ),
              const SizedBox(width: 8),
              Text(
                _voiceFinishing
                    ? tr('正在转文字…')
                    : _voiceCancelArmed
                    ? tr('松手取消')
                    : '${tr('正在聆听')} $seconds${tr('秒')} · ${tr('上滑取消')}',
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 声纹：电平历史竖条，说话时跳动，没声音时贴底，一眼看出在录。
          SizedBox(
            height: 36,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var i = 0; i < 28; i++) ...[
                  if (i > 0) const SizedBox(width: 3),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 90),
                    width: 3,
                    height:
                        4 +
                        32 * (i < _voiceLevels.length ? _voiceLevels[i] : 0.04),
                    decoration: BoxDecoration(
                      color: _voiceCancelArmed
                          ? const Color(0xFFFCA5A5)
                          : const Color(0xFFFF7A59),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_voicePartial.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _voicePartial,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: V3.textSecondary, fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _micButton() => Listener(
    onPointerDown: (event) => unawaited(_voiceDown(event)),
    onPointerMove: _voiceMove,
    onPointerUp: (_) => _voiceUp(),
    onPointerCancel: (_) => _voiceUp(),
    child: Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        color: _recording
            ? const Color(0xFFFF7A59)
            : Colors.white.withValues(alpha: 0.07),
        shape: BoxShape.circle,
      ),
      child: Icon(
        Icons.mic_rounded,
        color: _recording ? Colors.white : V3.textSecondary,
      ),
    ),
  );

  Widget _inputRow() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    child: Row(
      children: [
        if (XiaozhiVoice.supported &&
            AppScope.formFactorOf(context) != FormFactor.television) ...[
          _micButton(),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: TextField(
            controller: _input,
            style: const TextStyle(color: V3.textPrimary),
            decoration: InputDecoration(
              hintText: tr('跟小智说一句，比如：推荐一部玄幻的'),
              hintStyle: const TextStyle(color: V3.textTertiary),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.07),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(999),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 12,
              ),
            ),
            textInputAction: TextInputAction.send,
            onSubmitted: (value) => unawaited(_send(value)),
          ),
        ),
        const SizedBox(width: 10),
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: V3.accentGradient,
            shape: BoxShape.circle,
          ),
          child: IconButton(
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.send_rounded, color: Colors.white),
            onPressed: () => unawaited(_send(_input.text)),
          ),
        ),
      ],
    ),
  );
}
