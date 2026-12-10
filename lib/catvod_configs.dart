import 'source_modules.dart';

/// 一个已导入的爬虫配置：地址 + 该配置装进来的站点。
/// 参考 FongMi 的配置管理：配置是管理单位，可查看/刷新/删除其站点。
class CatvodConfigGroup {
  const CatvodConfigGroup({
    required this.address,
    required this.sites,
    this.name = '',
  });

  /// 配置地址；粘贴 JSON 导入的站点没有地址，归到空地址组。
  final String address;
  final List<SourceModule> sites;

  /// 用户重命名（空 = 用地址主机名展示）。
  final String name;

  String get displayName {
    if (name.trim().isNotEmpty) return name.trim();
    if (address.isEmpty) return '';
    return Uri.tryParse(address)?.host ?? address;
  }
}

/// 按配置地址把已装爬虫站点分组；历史里有但没装站点的地址也保留
/// （可重命名/删除记录/重新导入）。顺序：装了站点的在前（站点多者
/// 在前），其余按历史顺序。空地址组（粘贴导入）排最后。
List<CatvodConfigGroup> groupCatvodConfigs({
  required List<SourceModule> modules,
  required List<String> history,
  Map<String, String> names = const {},
}) {
  final byAddress = <String, List<SourceModule>>{};
  for (final module in modules) {
    if (!module.isCatvod) continue;
    byAddress.putIfAbsent(module.configUrl, () => []).add(module);
  }
  final groups = <CatvodConfigGroup>[
    for (final entry in byAddress.entries)
      CatvodConfigGroup(
        address: entry.key,
        sites: entry.value,
        name: names[entry.key] ?? '',
      ),
    for (final address in history)
      if (!byAddress.containsKey(address))
        CatvodConfigGroup(
          address: address,
          sites: const [],
          name: names[address] ?? '',
        ),
  ];
  groups.sort((a, b) {
    if (a.address.isEmpty != b.address.isEmpty) {
      return a.address.isEmpty ? 1 : -1;
    }
    final byCount = b.sites.length.compareTo(a.sites.length);
    if (byCount != 0) return byCount;
    return history.indexOf(a.address).compareTo(history.indexOf(b.address));
  });
  return groups;
}

/// 同配置更新的增删同步：已装站点里属于 [configUrl]、但新配置
/// 站点 id 集合 [currentSiteIds] 里已没有的，就是配置方删掉的旧站，
/// 应随本次导入/刷新移除（参考 FongMi 换配置即换站点列表）。
/// 不同配置地址的站点一律保留、并存不误删；粘贴 JSON 导入没有
/// 地址身份（[configUrl] 为空）不判定，避免误删其他粘贴导入的站；
/// 新配置站点为空视为配置异常，同样不删，防一次坏配置清空站点。
/// 是否勾选安装不影响判定：只看新配置里还有没有这个站。
List<SourceModule> staleCatvodSites({
  required List<SourceModule> installed,
  required String configUrl,
  required Set<String> currentSiteIds,
}) {
  if (configUrl.isEmpty || currentSiteIds.isEmpty) return const [];
  return [
    for (final module in installed)
      if (module.isCatvod &&
          module.configUrl == configUrl &&
          !currentSiteIds.contains(module.id))
        module,
  ];
}
