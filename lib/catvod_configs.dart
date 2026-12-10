import 'source_modules.dart';

/// 单接口模型（参考 FongMi）：影视配置只有一个当前接口，
/// 站点全部来自这个接口。换接口时，旧接口的站点消失、不保留；
/// 同一接口刷新时，配置里删掉的站点同样消失。
///
/// [currentSiteIds] 是新接口里可运行站点的 id 集合；已装爬虫站点
/// 里不在集合中的就是要移除的旧站（不看它来自哪个旧地址，
/// 粘贴 JSON 载入的旧站也一样）。非爬虫站源（红果等）
/// 不受影响。新接口站点为空视为配置异常，不删任何站，
/// 防一次坏配置把站点清空。
List<SourceModule> replacedCatvodSites({
  required List<SourceModule> installed,
  required Set<String> currentSiteIds,
}) {
  if (currentSiteIds.isEmpty) return const [];
  return [
    for (final module in installed)
      if (module.isCatvod && !currentSiteIds.contains(module.id)) module,
  ];
}
