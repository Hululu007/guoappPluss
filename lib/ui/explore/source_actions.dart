import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../mine/vod_config_loader.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

/// 站源弹窗里输入配置地址载入的哨兵返回值，与站源 id 不撞。
const _configSentinel = '\u0000config:';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  // 统一站源列表：弹窗与影视配置同一份站点。打开前先刷模块
  // 列表，把接口站点（本地 py/js、远程 Python/JS/type4）发布
  // 进站源表，弹窗里不再只有红果等模块站源；刷新失败记日记
  // 并用现有列表，不挡切换（此前静默吞错，失败时文件夹标签
  // 与本地站源一起消失，无从排查）。
  var modules = const <SourceModule>[];
  if (store.profile.admin && !store.locked) {
    try {
      modules = await AppScope.of(anchor).repository.modules();
    } catch (failure) {
      DiaryService.add('[Source] 全部站源刷新模块列表失败：$failure');
    }
    if (!anchor.mounted) return;
  }
  final byId = {for (final module in modules) module.id: module};
  // 站源表补漏：已装接口站若还没进表（表过期/发布漏掉），
  // 从模块列表补进同一份列表并发布回站源表，保证能切换；
  // 已禁用的不进弹窗，与影视配置开关同口径。
  final missing = missingCatvodSources(
    modules,
    existingIds: {for (final site in SourceSite.allValues) site.id},
    enabled: (id) => store.profile.allows(id) && store.sourceEnabled(id),
  );
  if (missing.isNotEmpty) {
    SourceSite.install([...SourceSite.allValues, ...missing]);
    store.sourcesChanged();
  }
  final sources = store.sources;
  final value = await showChoicePanel<String>(
    context: anchor,
    title: tr('全部站源'),
    options: [
      for (final source in sources)
        ChoiceOption(
          source.id,
          source.name,
          translate: byId[source.id] == null
              ? (modules.isEmpty ? null : tr('模块站源'))
              : sourceModuleTypeLabel(byId[source.id]!),
          group: byId[source.id] == null
              ? tr('模块')
              : sourceFolderGroup(byId[source.id]!),
        ),
    ],
    selected: store.source,
    grid: ChoiceGrid.sources,
    // 分类标签常显：模块 / Python / JS / 在线，type4 在线
    // 接口单独一类不挤 JS；不设「全部」，站源多时全量
    // 列表加载慢且难找，打开默认落在当前站源所在分类。
    fixedGroups: store.profile.admin ? sourceFolderGroups : const [],
    showAllGroup: false,
    // 站源页直接输入配置地址载入，不用进模块页输入。
    header: store.profile.admin && !store.locked
        ? _ConfigAddressInput(current: store.vodConfigAddress)
        : null,
    // 左上角弹窗恢复原样：底部只有一个「打开模块」跳模块页；
    // 影视配置在模块页「热加载」页签之后，不在弹窗里并列。
    action: store.profile.admin
        ? (
            label: tr('打开模块'),
            icon: Icons.extension_rounded,
            onPressed: () =>
                openPage<void>(anchor, (_) => ModulesPage(store: store)),
          )
        : null,
  );
  if (value != null && value.startsWith(_configSentinel)) {
    if (!anchor.mounted) return;
    await _loadConfigFromPicker(
      anchor,
      store,
      value.substring(_configSentinel.length),
    );
    return;
  }
  if (value == null || value == store.source) return;
  try {
    await store.setSource(value);
  } catch (_) {
    if (!anchor.mounted) return;
    ScaffoldMessenger.maybeOf(
      anchor,
    )?.showSnackBar(SnackBar(content: Text(tr('未能切换站源，请重试'))));
  }
}

/// 站源弹窗输入的配置地址载入：与扫码推送同口径
/// （loadVodConfigUrl），载完重开站源弹窗选新站；
/// 失败保留当前接口并提示，也重开方便改地址重试。
Future<void> _loadConfigFromPicker(
  BuildContext anchor,
  LocalStore store,
  String url,
) async {
  final repository = AppScope.of(anchor).repository;
  showDialog<void>(
    context: anchor,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      content: Row(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 16),
          Expanded(child: Text(tr('正在载入接口…'))),
        ],
      ),
    ),
  );
  String message;
  try {
    message = await loadVodConfigUrl(repository, store, url);
  } catch (failure) {
    message = '$failure';
  }
  if (!anchor.mounted) return;
  Navigator.of(anchor, rootNavigator: true).pop();
  ScaffoldMessenger.maybeOf(
    anchor,
  )?.showSnackBar(SnackBar(content: Text(message)));
  await pickSource(anchor, store);
}

/// 站源弹窗顶部的配置地址输入行：预填当前接口地址，
/// 粘贴或输入后点「载入」直接换接口，不用进模块页。
class _ConfigAddressInput extends StatefulWidget {
  const _ConfigAddressInput({required this.current});
  final String current;

  @override
  State<_ConfigAddressInput> createState() => _ConfigAddressInputState();
}

class _ConfigAddressInputState extends State<_ConfigAddressInput> {
  late final _controller = TextEditingController(
    text:
        widget.current.startsWith('http://') ||
            widget.current.startsWith('https://')
        ? widget.current
        : '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _controller.text.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(tr('请输入 http(s) 配置地址'))));
      return;
    }
    Navigator.pop(context, '$_configSentinel$url');
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: FormTextField(
          controller: _controller,
          url: true,
          onSubmitted: (_) => _submit(),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: tr('配置地址'),
            hintText: 'https://…/config.json',
            isDense: true,
          ),
        ),
      ),
      const SizedBox(width: 8),
      FocusRing(
        radius: 20,
        child: IconButton.outlined(
          tooltip: tr('粘贴'),
          icon: const Icon(Icons.content_paste_rounded, size: 18),
          onPressed: () async {
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            final text = data?.text?.trim() ?? '';
            if (text.isEmpty || !mounted) return;
            _controller.value = TextEditingValue(
              text: text,
              selection: TextSelection.collapsed(offset: text.length),
            );
            setState(() {});
          },
        ),
      ),
      const SizedBox(width: 8),
      FocusRing(
        radius: 20,
        child: FilledButton(
          onPressed: _controller.text.trim().isEmpty ? null : _submit,
          child: Text(tr('载入')),
        ),
      ),
    ],
  );
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query),
);
