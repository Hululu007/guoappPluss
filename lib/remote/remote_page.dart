import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_language.dart';
import '../local_store.dart';
import '../models.dart';
import '../ui/app_scope.dart';
import '../ui/widgets/focus_ring.dart';
import '../ui/widgets/group_card.dart';
import '../ui/widgets/page_header.dart';
import 'remote_client.dart';
import 'remote_protocol.dart';
import 'remote_server.dart';

/// 手机遥控页。
///
/// 电视上打开：显示配对码与接收开关（电视模式默认自动开启接收）。
/// 手机上打开：发现同 Wi-Fi 的电视 → 输入配对码 → 控制播放/
/// 选集/音量，或把追剧/历史里的剧推到电视上播。
class RemotePage extends StatefulWidget {
  const RemotePage({super.key, required this.store, this.configPush = false});

  final LocalStore store;

  /// 从影视配置「扫码推送」进入：本机就是接收端（TV/电脑版），
  /// 进页自动开启接收并把推送二维码放最前，不用先找开关。
  final bool configPush;

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  List<RemoteDevice> _devices = const [];
  bool _discovering = false;
  RemoteClient? _client;
  RemoteState? _state;
  Timer? _poll;
  double? _seeking;
  String? _error;
  bool _syncing = false;
  // 二维码当前选的地址下标（多网卡多地址时可切换）。
  var _configUrlIndex = 0;
  final _pushUrl = TextEditingController();
  String? _syncResult;

  /// 接收开关焦点节点：非管理员/锁定空态切回管理员/解锁
  /// 后还焦用（见 _receiverCard）。autofocus 只在开关首挂
  /// 时生效，空态说明文字被拆后焦点掉回 scope、开关早已
  /// 挂在树上不会再自动落焦，必须显式还焦。
  final _receiverSwitchFocus = FocusNode(debugLabel: 'remote-receiver-switch');

  /// 上一帧接收卡的 canManage：null 为尚未构建。只认
  /// false→true 跃迁还焦，进页即管理员靠 autofocus，
  /// 不重复抢。
  bool? _canManage;

  bool get _television =>
      AppScope.formFactorOf(context) == FormFactor.television;

  bool get _canManageNow =>
      !_television || (widget.store.profile.admin && !widget.store.locked);

  /// 切回管理员/解锁都走 store 通知，但本页此前不听 store：
  /// 祖先不重建时接收卡的 canManage 永远是旧值，空态不
  /// 消失、开关一直禁用。只在 canManage 真变化时重建，
  /// 不跟观看进度等高频通知重绘二维码。
  void _onStoreChanged() {
    if (!mounted) return;
    if (_canManageNow != _canManage) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.configPush &&
          widget.store.profile.admin &&
          !widget.store.locked &&
          !RemoteReceiver.instance.running) {
        // 电脑版接收默认关：点「扫码推送」即明确要接收配置，
        // 自动开启，二维码直接出现；之后可在本页开关关掉。
        unawaited(
          RemoteReceiver.instance.setEnabled(
            widget.store,
            enabled: true,
            television: _television,
          ),
        );
      }
      if (!_television) unawaited(_discover());
    });
  }

  @override
  void didUpdateWidget(covariant RemotePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_onStoreChanged);
      widget.store.addListener(_onStoreChanged);
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _receiverSwitchFocus.dispose();
    _poll?.cancel();
    _client?.close();
    _pushUrl.dispose();
    super.dispose();
  }

  Future<void> _discover({
    bool autoConnect = true,
    bool clearError = true,
  }) async {
    setState(() {
      _discovering = true;
      if (clearError) _error = null;
    });
    final devices = await RemoteClient.discover();
    if (!mounted) return;
    setState(() {
      _devices = devices;
      _discovering = false;
    });
    // 配对记忆：记住的电视出现就自动连，免重复输码。
    // 主动点「断开」后不自动连，否则断开按钮点了等于没点。
    if (!autoConnect || _client != null) return;
    final prefs = widget.store.preferences;
    final token = prefs.getString('remoteRememberedToken') ?? '';
    if (token.isEmpty) return;
    final id = prefs.getString('remoteRememberedId') ?? '';
    final host = prefs.getString('remoteRememberedHost') ?? '';
    final port = prefs.getInt('remoteRememberedPort') ?? 0;
    final name = prefs.getString('remoteRememberedName') ?? '';
    // 候选：广播发现的记住电视（按 id，旧记忆无 id 按 host）
    // + 主动探测记住的 host:port（手动配对/广播被隔离时
    // 电视不在发现列表里也要能自动连）。remembered 标记
    // 来源：只有记住地址的失效证据可清记忆，广播可伪造。
    final candidates = <({RemoteDevice device, bool remembered})>[
      for (final device in devices)
        if ((id.isNotEmpty && device.id == id) ||
            (id.isEmpty && host.isNotEmpty && device.host == host))
          (device: device, remembered: false),
    ];
    // 旧记忆没存端口：电视固定端口兜底，探测失败无害。
    final probePort = port > 0 ? port : RemoteReceiver.fixedPort;
    if (host.isNotEmpty &&
        !candidates.any((c) => c.device.address == '$host:$probePort')) {
      candidates.add((
        device: RemoteDevice(
          id: id,
          name: name.isEmpty ? tr('糖果电视') : name,
          host: host,
          port: probePort,
        ),
        remembered: true,
      ));
    }
    var staleHint = false;
    for (final candidate in candidates) {
      final client = RemoteClient(candidate.device)..restoreToken(token);
      try {
        // 先 HMAC 挑战验证电视身份，验证通过才发持久令牌：
        // 伪造广播把手机引到攻击者主机也骗不到令牌。
        final verdict = await client.verifyRemembered(id);
        if (!mounted) {
          client.close();
          return;
        }
        if (verdict == RemoteVerifyResult.staleToken) {
          client.close();
          if (candidate.remembered) {
            // 记住地址上的真电视已解除配对：清记忆并提示
            // 重新配对，不停在假自动连接上。
            await _forgetMemoryOnly();
            if (mounted) {
              setState(() => _error = tr('电视已解除配对，请重新输入配对码'));
            }
            return;
          }
          // 广播候选 id 可伪造：只提示、不清记忆，继续试
          // 下一个候选（真电视可能也在列表里）。
          staleHint = true;
          continue;
        }
        if (verdict != RemoteVerifyResult.ok) {
          client.close();
          continue;
        }
        final state = await client.state();
        if (!mounted) {
          client.close();
          return;
        }
        // 记住地址可能已换端口/名称：刷新记忆，下次探测准。
        await _remember(client);
        if (!mounted) {
          client.close();
          return;
        }
        _attach(client, state);
        return;
      } on RemoteUnauthorized {
        // 身份验证已通过却 401：真电视刚解除配对，清记忆
        // 提示重新配对。伪造广播过不了验证、触发不了这里。
        client.close();
        await _forgetMemoryOnly();
        if (mounted) {
          setState(() => _error = tr('电视已解除配对，请重新输入配对码'));
        }
        return;
      } catch (_) {
        client.close();
      }
    }
    if (staleHint && mounted && _client == null) {
      setState(() => _error = tr('记住的电视配对可能已失效，点设备重新输入配对码'));
    }
  }

  void _attach(RemoteClient client, RemoteState state) {
    _poll?.cancel();
    _client?.close();
    setState(() {
      _client = client;
      _state = state;
      _error = null;
    });
    var polling = false;
    var failures = 0;
    _poll = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (_seeking != null || polling) return;
      polling = true;
      try {
        final next = await client.state();
        failures = 0;
        if (mounted && identical(_client, client)) {
          setState(() {
            _state = next;
            _error = null;
          });
        }
      } catch (error) {
        failures++;
        if (!mounted || !identical(_client, client)) return;
        // 电视解除配对后令牌失效：清掉记忆并退回设备列表，
        // 不能停在假面板上一直点不动、也不知道要重新配对。
        if (error is RemoteUnauthorized) {
          _poll?.cancel();
          client.close();
          setState(() {
            _client = null;
            _state = null;
            _error = tr('电视已解除配对，请重新输入配对码');
          });
          unawaited(_forgetMemoryOnly());
          unawaited(_discover(autoConnect: false, clearError: false));
        } else if (failures >= 5 && _error == null) {
          setState(() => _error = tr('与电视的连接已中断，确认电视已开机且同一 Wi-Fi'));
        }
      } finally {
        polling = false;
      }
    });
  }

  Future<void> _remember(RemoteClient client) async {
    final prefs = widget.store.preferences;
    await prefs.setString('remoteRememberedToken', client.token);
    await prefs.setString(
      'remoteRememberedId',
      client.pairedDeviceId.isEmpty ? client.device.id : client.pairedDeviceId,
    );
    await prefs.setString('remoteRememberedHost', client.device.host);
    // 端口一并记住：手动配对的电视不在广播里时，靠记住的
    // host:port 主动探测自动连（电视端口可能非固定端口）。
    await prefs.setInt('remoteRememberedPort', client.device.port);
    await prefs.setString('remoteRememberedName', client.device.name);
  }

  Future<void> _forgetMemoryOnly() async {
    final prefs = widget.store.preferences;
    for (final key in [
      'remoteRememberedToken',
      'remoteRememberedId',
      'remoteRememberedHost',
      'remoteRememberedPort',
      'remoteRememberedName',
    ]) {
      await prefs.remove(key);
    }
  }

  Future<void> _forget() async {
    await _forgetMemoryOnly();
    _poll?.cancel();
    _client?.close();
    if (mounted) {
      setState(() {
        _client = null;
        _state = null;
      });
      unawaited(_discover());
    }
  }

  /// 手机当前接口能否推给电视：本地文件接口只在本机有效，
  /// 推过去电视也读不到，还会让整次同步被拒。
  String get _pushableVodAddress {
    final address = widget.store.vodConfigAddress;
    return isValidConfigPushUrl(address) ? address : '';
  }

  Future<void> _syncToTv({required bool vod, required bool backup}) async {
    final client = _client;
    if (client == null || _syncing) return;
    final address = _pushableVodAddress;
    if (backup) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('同步到电视？')),
          content: Text(
            [
              tr('电视上的用户、播放记录、收藏与设置将被手机的覆盖（电视显示形态保留）；若手机设了管理员密码，电视恢复后用那个密码登录。'),
              if (vod && address.isNotEmpty) tr('接口配置也会按手机的载入。'),
              if (vod && address.isEmpty) tr('手机当前没有可推送的接口地址，本次只同步记录与设置。'),
            ].join(),
          ),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context, false),
                child: Text(tr('取消')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(tr('同步')),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _syncing = true;
      _syncResult = null;
      _error = null;
    });
    try {
      // 备份带模块清单：电视缺的模块之后能在设置「备份」里补装，
      // 不带清单的话站源开关指向不存在的站、还无从恢复。
      var modules = const <String>[];
      if (backup) {
        try {
          modules = [
            for (final module
                in await AppScope.of(context).repository.modules())
              module.id,
          ];
        } catch (_) {}
      }
      final message = await client.syncToTv(
        vodConfig: vod && address.isNotEmpty ? address : null,
        backup: backup
            ? await widget.store.exportBackup(modules: modules)
            : null,
      );
      if (mounted) setState(() => _syncResult = message);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pair(RemoteDevice device) async {
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(tr('配对「{0}」', [device.name])),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            decoration: InputDecoration(
              labelText: tr('电视上显示的 6 位配对码'),
              counterText: '',
            ),
            onSubmitted: (value) => Navigator.pop(context, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: Text(tr('配对')),
            ),
          ],
        );
      },
    );
    controller.dispose();
    if (pin == null || pin.trim().isEmpty || !mounted) return;
    final client = RemoteClient(device);
    try {
      final state = await client.pair(pin);
      if (!mounted) {
        client.close();
        return;
      }
      await _remember(client);
      if (!mounted) {
        client.close();
        return;
      }
      _attach(client, state);
    } catch (error) {
      client.close();
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _manual() async {
    final input = await showDialog<String>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        return AlertDialog(
          title: Text(tr('手动连接')),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: tr('电视地址（IP:端口）'),
              hintText: '192.168.1.8:48768',
            ),
            onSubmitted: (value) => Navigator.pop(context, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: Text(tr('连接')),
            ),
          ],
        );
      },
    );
    if (input == null || !mounted) return;
    final device = RemoteClient.parseAddress(input);
    if (device == null) {
      setState(() => _error = tr('地址格式不对，填 IP:端口'));
      return;
    }
    await _pair(device);
  }

  Future<void> _send(RemoteRequest command) async {
    final client = _client;
    if (client == null) return;
    try {
      final state = await client.send(command);
      if (mounted) {
        setState(() {
          _state = state;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    // TV 形态接页键逐格走（只在本页子树内，接收开关首焦
    // 已有 autofocus，下键可达地址胶囊/解除配对）；手机/PC
    // 不接——手机端遥控面板/同步卡触摸原样，扫码推送入口
    // 在 PC 也不变。本页恒为独立路由（我的页/扫码推送均
    // push 新页），不在设置 scope 内，不重复包。
    final television = _television;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          television ? remotePageKey(context, event) : KeyEventResult.ignored,
      child: _page(context),
    );
  }

  Widget _page(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          PageHeader(title: tr(widget.configPush ? '扫码推送配置' : '手机遥控')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                // TV/电脑版与扫码推送入口：本机接收卡（含推送
                // 二维码）放最前；手机以遥控电视为主，接收卡在后。
                if (_television ||
                    widget.configPush ||
                    AppScope.formFactorOf(context) != FormFactor.phone)
                  _receiverCard(context),
                if (!_television) ..._controller(context),
                if (!_television &&
                    !widget.configPush &&
                    AppScope.formFactorOf(context) == FormFactor.phone)
                  _receiverCard(context),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// 本机接收状态：电视上是主卡片，手机上是附带开关（遥控平板/电脑时开）。
  Widget _receiverCard(BuildContext context) {
    final receiver = RemoteReceiver.instance;
    final colors = Theme.of(context).colorScheme;
    // 电视非管理员/锁定：配对码与扫码二维码是能改电视配置
    // 的凭证，不能展示给当前用户看；接收开关与解除配对也
    // 禁用并说明，切回管理员未锁定才能管理。手机本机接收
    // 不受此限（自有设备开关照常）。
    final canManage = _canManageNow;
    if (_television && canManage && _canManage == false) {
      // 非管理员空态切回管理员/解锁：空态说明文字本帧被拆、
      // 其焦点掉回 scope，下一帧还焦接收开关，六键不断。
      // 焦点已在真实节点上（用户已移到侧栏等）就不抢。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final primary = FocusManager.instance.primaryFocus;
        if (primary != null && primary is! FocusScopeNode) return;
        _receiverSwitchFocus.requestFocus();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    _canManage = canManage;
    return ListenableBuilder(
      listenable: receiver,
      builder: (context, _) {
        final configUrls = receiver.configUrls;
        final configIndex = configUrls.isEmpty
            ? 0
            : _configUrlIndex.clamp(0, configUrls.length - 1);
        return GroupCard(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              spacing: 12,
              children: [
                Icon(Icons.tv_rounded, color: colors.primary),
                Expanded(
                  child: Text(
                    _television ? tr('等待手机遥控') : tr('本机接收遥控'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                FocusRing(
                  radius: 999,
                  child: Switch(
                    focusNode: _receiverSwitchFocus,
                    // TV 进页焦点先落接收开关，遥控上下可达解除配对。
                    autofocus: _television && canManage,
                    value: receiver.running,
                    onChanged: canManage
                        ? (enabled) => unawaited(
                            receiver.setEnabled(
                              widget.store,
                              enabled: enabled,
                              television: _television,
                            ),
                          )
                        : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!canManage) ...[
              // TV 无权限空态落点：开关/解除配对都禁用时焦点
              // 停说明文字，不掉 scope 让六键全死。
              if (_television)
                FocusRing(
                  radius: 12,
                  scale: 1,
                  child: Focus(
                    autofocus: true,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Text(
                        widget.store.locked
                            ? tr('电视已锁定，配对码与二维码不显示；解锁管理员后可管理手机遥控。')
                            : tr('当前用户不是管理员，配对码与二维码不显示；切到管理员后可管理手机遥控。'),
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                Text(
                  widget.store.locked
                      ? tr('电视已锁定，配对码与二维码不显示；解锁管理员后可管理手机遥控。')
                      : tr('当前用户不是管理员，配对码与二维码不显示；切到管理员后可管理手机遥控。'),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              if (receiver.running)
                Center(
                  child: TextButton(
                    // 禁用态明示：解除配对要管理员未锁定才能做。
                    onPressed: null,
                    child: Text(tr('解除配对（已记住的手机失效）')),
                  ),
                ),
            ]
            else if (receiver.running) ...[
              if (configUrls.isNotEmpty) ...[
                Text(
                  tr('手机扫码推送影视配置：扫开后填 json 接口地址，本机自动载入'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: configUrls[configIndex],
                      version: QrVersions.auto,
                      size: 220,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  configUrls[configIndex],
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                // 多网卡多地址：第一个排错网段时手机扫了也连
                // 不上，给可切换的备用地址（点选换二维码）。
                if (configUrls.length > 1) ...[
                  const SizedBox(height: 8),
                  Text(
                    tr('扫不开就换一个地址再扫：'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var i = 0; i < configUrls.length; i++)
                        FocusRing(
                          radius: 999,
                          child: ChoiceChip(
                            label: Text(
                              Uri.parse(configUrls[i]).authority,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: i == configIndex,
                            onSelected: (_) =>
                                setState(() => _configUrlIndex = i),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    tr('备用地址：{0}', [
                      [
                        for (var i = 0; i < configUrls.length; i++)
                          if (i != configIndex) configUrls[i],
                      ].join(' / '),
                    ]),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                if (receiver.configStatus.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    receiver.configStatus,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: colors.primary),
                  ),
                ],
                const SizedBox(height: 16),
              ],
              Text(
                tr('在手机糖果「我的 → 手机遥控」里选这台设备，输入配对码：'),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Text(
                receiver.pin,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 40,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 12,
                ),
              ),
              if (receiver.endpoints.isNotEmpty)
                Text(
                  tr('地址：{0}', [receiver.endpoints.join(' / ')]),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              Text(
                tr('配对一次后手机会记住这台电视，下次自动连接，可一键同步接口、记录与设置。'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
              Center(
                child: FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: () => unawaited(receiver.forgetPairing()),
                    child: Text(tr('解除配对（已记住的手机失效）')),
                  ),
                ),
              ),
              if (receiver.pairedHost != null)
                Text(
                  tr('已配对手机：{0}', [receiver.pairedHost]),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: colors.primary),
                ),
            ] else
              Text(
                _television
                    ? tr('接收已关闭，手机将找不到这台电视。')
                    : tr('开启后，另一台手机可以遥控这台设备播放。'),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
          ],
        );
      },
    );
  }

  List<Widget> _controller(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final client = _client;
    return [
      if (_error != null)
        Text(_error!, style: TextStyle(color: colors.error, fontSize: 13)),
      if (client == null) ...[
        GroupCard(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    tr('同一 Wi-Fi 下的电视'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _discovering ? null : () => unawaited(_discover()),
                  icon: _discovering
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(_discovering ? tr('寻找中') : tr('重新寻找')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_devices.isEmpty && !_discovering)
              Text(
                tr('没找到电视：确认电视已打开糖果并开启接收，手机和电视连同一个 Wi-Fi；也可以手动填地址。'),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            for (final device in _devices)
              FocusRing(
                radius: 12,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tv_rounded),
                  title: Text(device.name),
                  subtitle: Text(device.address),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => unawaited(_pair(device)),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => unawaited(_manual()),
                child: Text(tr('手动填地址')),
              ),
            ),
          ],
        ),
      ] else ...[
        _panel(context, client),
        _syncCard(context),
        _pushList(context),
      ],
    ];
  }

  Widget _panel(BuildContext context, RemoteClient client) {
    final state = _state ?? const RemoteState(idle: true);
    final colors = Theme.of(context).colorScheme;
    String clock(double seconds) {
      final total = seconds.round().clamp(0, 24 * 3600);
      final minutes = total ~/ 60;
      final rest = total % 60;
      return '$minutes:${rest.toString().padLeft(2, '0')}';
    }

    return GroupCard(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          spacing: 12,
          children: [
            Icon(Icons.tv_rounded, color: colors.primary),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    state.idle ? tr('电视待机中') : state.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    state.idle
                        ? tr('从下面推一部剧到电视上播')
                        : '${state.episodeLabel} · ${client.device.name}',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () {
                _poll?.cancel();
                _client?.close();
                setState(() {
                  _client = null;
                  _state = null;
                });
                unawaited(_discover(autoConnect: false));
              },
              child: Text(tr('断开')),
            ),
          ],
        ),
        if (!state.idle) ...[
          const SizedBox(height: 12),
          Row(
            spacing: 8,
            children: [
              Text(
                clock(_seeking ?? state.positionSeconds),
                style: const TextStyle(fontSize: 12),
              ),
              Expanded(
                child: Slider(
                  value: (_seeking ?? state.positionSeconds).clamp(
                    0,
                    state.durationSeconds > 0 ? state.durationSeconds : 1,
                  ),
                  max: state.durationSeconds > 0 ? state.durationSeconds : 1,
                  onChanged: state.durationSeconds > 0
                      ? (value) => setState(() => _seeking = value)
                      : null,
                  onChangeEnd: (value) {
                    setState(() => _seeking = null);
                    unawaited(
                      _send(
                        RemoteRequest(
                          command: RemoteCommand.seekTo,
                          value: value,
                        ),
                      ),
                    );
                  },
                ),
              ),
              Text(
                clock(state.durationSeconds),
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _control(
                Icons.skip_previous_rounded,
                tr('上一集'),
                () =>
                    _send(const RemoteRequest(command: RemoteCommand.previous)),
              ),
              _control(
                Icons.replay_10_rounded,
                tr('后退 10 秒'),
                () => _send(
                  const RemoteRequest(
                    command: RemoteCommand.seekBy,
                    value: -10,
                  ),
                ),
              ),
              IconButton.filled(
                iconSize: 34,
                tooltip: state.playing ? tr('暂停') : tr('播放'),
                icon: Icon(
                  state.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
                onPressed: () => unawaited(
                  _send(const RemoteRequest(command: RemoteCommand.toggle)),
                ),
              ),
              _control(
                Icons.forward_10_rounded,
                tr('前进 10 秒'),
                () => _send(
                  const RemoteRequest(command: RemoteCommand.seekBy, value: 10),
                ),
              ),
              _control(
                Icons.skip_next_rounded,
                tr('下一集'),
                () => _send(const RemoteRequest(command: RemoteCommand.next)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            spacing: 8,
            children: [
              IconButton(
                tooltip: tr('音量减'),
                icon: const Icon(Icons.volume_down_rounded),
                onPressed: () => unawaited(
                  _send(
                    const RemoteRequest(
                      command: RemoteCommand.volume,
                      value: -10,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: LinearProgressIndicator(
                  value: (state.volume / 100).clamp(0, 1),
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              IconButton(
                tooltip: tr('音量加'),
                icon: const Icon(Icons.volume_up_rounded),
                onPressed: () => unawaited(
                  _send(
                    const RemoteRequest(
                      command: RemoteCommand.volume,
                      value: 10,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: tr('静音'),
                icon: Icon(
                  state.volume > 0
                      ? Icons.volume_off_outlined
                      : Icons.volume_up_outlined,
                ),
                onPressed: () => unawaited(
                  _send(const RemoteRequest(command: RemoteCommand.mute)),
                ),
              ),
            ],
          ),
          if (state.episodeCount > 1) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('选集'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var index = 0; index < state.episodeCount; index++)
                  ChoiceChip(
                    label: Text('${index + 1}'),
                    selected: index == state.episodeIndex,
                    onSelected: (_) => unawaited(
                      _send(
                        RemoteRequest(
                          command: RemoteCommand.episode,
                          value: index.toDouble(),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }

  Widget _control(IconData icon, String tooltip, Future<void> Function() run) =>
      IconButton(
        iconSize: 28,
        tooltip: tooltip,
        icon: Icon(icon),
        onPressed: () => unawaited(run()),
      );

  Widget _syncCard(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasVod = _pushableVodAddress.isNotEmpty;
    final localVod =
        widget.store.vodConfigAddress.isNotEmpty && !hasVod;
    // 记录设置同步要导出备份，仅管理员可导出：非管理员禁用并说明，
    // 不留点了才报错的假按钮（只同步接口/粘贴推送不受影响）。
    final admin = widget.store.profile.admin && !widget.store.locked;
    return GroupCard(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          tr('快速设置电视'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          !admin
              ? tr('当前用户不是管理员，不能同步记录与设置；可只同步接口，或切到管理员再一键同步。')
              : hasVod
              ? tr('一键把手机的接口配置、播放记录、收藏与设置同步到电视，电视不用打字。配对已记住，下次自动连。')
              : localVod
              ? tr('手机当前是本地文件接口，电视读不到；可先同步播放记录、收藏与设置，或在下方粘贴接口地址推送。')
              : tr('手机还没填接口配置，可先同步播放记录、收藏与设置到电视。配对已记住，下次自动连。'),
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _syncing || !admin
              ? null
              : () => unawaited(_syncToTv(vod: true, backup: true)),
          icon: _syncing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync_rounded),
          label: Text(_syncing ? tr('同步中，电视载入接口可能要一会…') : tr('一键同步到电视')),
        ),
        const SizedBox(height: 8),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _syncing || !hasVod
                    ? null
                    : () => unawaited(_syncToTv(vod: true, backup: false)),
                child: Text(tr('只同步接口')),
              ),
            ),
            Expanded(
              child: OutlinedButton(
                onPressed: _syncing || !admin
                    ? null
                    : () => unawaited(_syncToTv(vod: false, backup: true)),
                child: Text(tr('只同步记录设置')),
              ),
            ),
          ],
        ),
        if (_syncResult != null) ...[
          const SizedBox(height: 8),
          Text(
            _syncResult!,
            style: TextStyle(fontSize: 13, color: colors.primary),
          ),
        ],
        const SizedBox(height: 8),
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: TextField(
                controller: _pushUrl,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: tr('或粘贴接口地址推送到电视'),
                  hintText: 'https://…/config.json',
                ),
              ),
            ),
            FilledButton(
              onPressed: _syncing
                  ? null
                  : () async {
                      final url = _pushUrl.text.trim();
                      if (!isValidConfigPushUrl(url)) {
                        setState(
                          () => _error = tr(
                            '接口地址不对，填 http 或 https 开头的 json 接口地址',
                          ),
                        );
                        return;
                      }
                      setState(() {
                        _syncing = true;
                        _syncResult = null;
                        _error = null;
                      });
                      try {
                        final message = await _client!.syncToTv(vodConfig: url);
                        if (mounted) setState(() => _syncResult = message);
                      } catch (error) {
                        if (mounted) setState(() => _error = '$error');
                      } finally {
                        if (mounted) setState(() => _syncing = false);
                      }
                    },
              child: Text(tr('推送')),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          tr('反向同步（电视到手机）用设置「备份 → 换机迁移」；备份文件导出/恢复也在设置「备份」。'),
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => unawaited(_forget()),
            child: Text(tr('忘记这台电视')),
          ),
        ),
      ],
    );
  }

  Widget _pushList(BuildContext context) {
    final store = widget.store;
    final seen = <String>{};
    final dramas = <Drama>[];
    for (final drama in [
      for (final entry in store.history) entry.drama,
      ...store.favorites,
    ]) {
      if (!seen.add(drama.id)) continue;
      dramas.add(drama);
      if (dramas.length >= 20) break;
    }
    if (dramas.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return GroupCard(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          tr('推到电视播放'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        for (final drama in dramas)
          FocusRing(
            radius: 12,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  SourceSite.byId(drama.source).name,
                  if (drama.episodeLabel.isNotEmpty) drama.episodeLabel,
                ].join(' · '),
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              trailing: const Icon(Icons.cast_rounded),
              onTap: () => unawaited(
                _send(RemoteRequest(command: RemoteCommand.open, drama: drama)),
              ),
            ),
          ),
      ],
    );
  }
}
