// 红果官方榜单（本地补丁，同步上游时由 scripts/hongguo_local_patches.py 重放）：
// 官方 App 榜单接口（plan/v + cell/change 分页）替代旧网页抓取，
// 覆盖全部/真人/漫剧/AI 四个内容组的推荐/热播/臻果/预约/新剧/
// 热搜/追更/必看/收藏榜（各组实际有的榜单才声明，见 manifest）。
// 榜名/组名/口径文案与行指标全部取接口原文（selector
// show_name / sub_title、secondary_info_list / score），不自编；
// 接口缺字段时返回空，应用回退 manifest 声明。旧四热播榜 id 映射到
// 对应官方热播榜保持兼容；官方接口失败时热播类第一页回退旧
// 网页抓取（rankingPageLegacyWeb），其余如实报错走应用 stale 兜底。
// 榜单 id 格式：hongguo-rank:<内容组>:<榜单key>。

const officialRankingGroups = {
  all: {
    name: "全部", category: "", legacy: "hongguo-hot",
    boards: {
      ranklist_hot_sc: { name: "推荐榜", kind: "recommend" },
      ranklist_hot_play_sc: { name: "热播榜", kind: "hot" },
      ranklist_prestige: { name: "臻果榜", kind: "prestige" },
      ranklist_subscribe: { name: "预约榜", kind: "subscribe" },
      ranklist_new_rank_sc: { name: "新剧榜", kind: "new" },
      ranklist_hot_search_sc: { name: "热搜榜", kind: "hotsearch" },
      ranklist_chase_update: { name: "追更榜", kind: "chase" },
      ranklist_must_watch: { name: "必看榜", kind: "must" },
      ranklist_followed: { name: "收藏榜", kind: "followed" },
    },
  },
  human: {
    name: "真人剧", category: "真人剧", legacy: "hongguo-real",
    boards: {
      human_hot_sc: { name: "推荐榜", kind: "recommend" },
      human_hot_play: { name: "热播榜", kind: "hot" },
      human_new_rank: { name: "新剧榜", kind: "new" },
      human_subscribe: { name: "预约榜", kind: "subscribe" },
      human_hot_search: { name: "热搜榜", kind: "hotsearch" },
      human_must_watch: { name: "必看榜", kind: "must" },
      human_followed: { name: "收藏榜", kind: "followed" },
    },
  },
  comic_series_rank: {
    name: "漫剧", category: "漫剧", legacy: "hongguo-comic",
    boards: {
      comic_series_hot_rank: { name: "推荐榜", kind: "recommend" },
      comic_series_hot_play: { name: "热播榜", kind: "hot" },
      comic_series_new_rank: { name: "新剧榜", kind: "new" },
      comic_series_subscribe: { name: "预约榜", kind: "subscribe" },
      comic_series_hot_search: { name: "热搜榜", kind: "hotsearch" },
    },
  },
  ai_playlet: {
    name: "AI剧", category: "AI剧", legacy: "hongguo-ai",
    boards: {
      ai_playlet_hot_sc: { name: "推荐榜", kind: "recommend" },
      ai_playlet_hot_play: { name: "热播榜", kind: "hot" },
      ai_playlet_new_rank: { name: "新剧榜", kind: "new" },
      ai_playlet_subscribe: { name: "预约榜", kind: "subscribe" },
      ai_playlet_hot_search: { name: "热搜榜", kind: "hotsearch" },
      ai_playlet_must_watch: { name: "必看榜", kind: "must" },
      ai_playlet_followed: { name: "收藏榜", kind: "followed" },
    },
  },
};

// 旧四热播榜 id -> 官方热播榜，兼容老缓存与旧入口。
const legacyRankingAliases = {
  "hongguo-hot": ["all", "ranklist_hot_play_sc"],
  "hongguo-real": ["human", "human_hot_play"],
  "hongguo-comic": ["comic_series_rank", "comic_series_hot_play"],
  "hongguo-ai": ["ai_playlet", "ai_playlet_hot_play"],
};

function parseOfficialRankingId(boardId) {
  const alias = legacyRankingAliases[boardId];
  if (alias) {
    return { group: alias[0], sub: alias[1], legacyId: boardId };
  }
  const parts = String(boardId || "").split(":");
  if (parts.length !== 3 || parts[0] !== "hongguo-rank") {
    return null;
  }
  const group = officialRankingGroups[parts[1]];
  if (!group || !group.boards[parts[2]]) {
    return null;
  }
  return { group: parts[1], sub: parts[2], legacyId: "" };
}

function rankingSecondaryTexts(row) {
  const texts = [];
  for (const item of anyList(row.secondary_info_list)) {
    const text = mapString(item, "content");
    if (text !== "" && text !== "预告" && !texts.includes(text)) {
      texts.push(text);
    }
  }
  return texts;
}

function rankingMetricTypeOf(text) {
  if (text.includes("热度")) return "heat";
  if (text.includes("预约")) return "expect";
  if (text.includes("评分")) return "score";
  if (text.includes("分享")) return "share";
  if (text.includes("收藏")) return "collect";
  if (text.includes("点赞")) return "like";
  return "";
}

// 按榜单口径挑行指标：文案全部接口原文，只做挑选与拼接。
function rankingMetric(row, kind) {
  const texts = rankingSecondaryTexts(row);
  const find = (keyword) => texts.find((text) => text.includes(keyword)) || "";
  if (kind === "prestige") {
    const score = nativeScore(mapString(row, "score"));
    const parts = [];
    if (score !== "") parts.push("评分 " + score);
    const raters = find("人评分");
    if (raters !== "") parts.push(raters);
    if (parts.length > 0) return { metric: parts.join(" · "), metricType: "score" };
  }
  if (kind === "subscribe") {
    const parts = [find("预约"), find("预计")].filter((text) => text !== "");
    if (parts.length > 0) return { metric: parts.join(" · "), metricType: "expect" };
  }
  const preferred = {
    recommend: "热度", hotsearch: "热度", chase: "热度",
    hot: "收藏", new: "收藏", must: "收藏", followed: "分享",
  }[kind];
  const picked = (preferred && find(preferred)) || texts[0] || "";
  return { metric: picked, metricType: rankingMetricTypeOf(picked) };
}

// 预约榜「预计12月18日上线」-> 真实日期；只有月份/周内等模糊
// 文案不硬凑日期，返回空（文案仍在 metric 里展示）。
function rankingExpectedDate(texts) {
  for (const text of texts) {
    const match = text.match(/预计(\d{1,2})月(\d{1,2})日上线/);
    if (!match) continue;
    const month = parseInt(match[1], 10);
    const day = parseInt(match[2], 10);
    const today = chinaDate(Date.now());
    let year = parseInt(today.slice(0, 4), 10);
    if (!validDate(year, month, day)) return "";
    let date = year + "-" + pad2(month) + "-" + pad2(day);
    // 12 月看到「预计1月5日上线」是明年；刚过去几天的日期不回滚。
    const diffMs = Date.parse(date + "T00:00:00Z") - Date.parse(today + "T00:00:00Z");
    if (diffMs < -180 * 24 * 60 * minuteMs && validDate(year + 1, month, day)) {
      year += 1;
      date = year + "-" + pad2(month) + "-" + pad2(day);
    }
    return date;
  }
  return "";
}

function rankingPlayText(row) {
  const count = parseInteger(mapString(row, "play_cnt"));
  if (!(count > 0)) return "";
  if (count >= 100000000) return (count / 100000000).toFixed(1).replace(/\.0$/, "") + "亿播放";
  if (count >= 10000) return (count / 10000).toFixed(1).replace(/\.0$/, "") + "万播放";
  return count + "播放";
}

const rankingTypeLabels = ["真人剧", "漫剧", "AI剧", "短剧"];

function rankingDrama(row, group, kind) {
  const drama = dramaFromRow(row, group.category);
  if (drama === null || drama.title === drama.sourceId) {
    return null;
  }
  const labels = [];
  for (const item of anyList(row.sub_title_list)) {
    const text = mapString(item, "content");
    if (text !== "" && !labels.includes(text)) labels.push(text);
  }
  const genre = labels.find((text) => !rankingTypeLabels.includes(text)) || "";
  if (genre !== "") drama.categoryName = genre;
  if (labels.length > 0) drama.tags = labels;
  const cover = coverAddress(mapString(row, "cover"));
  if (cover !== "") {
    drama.cover = cover;
    drama.coverUrl = cover;
  }
  const texts = rankingSecondaryTexts(row);
  const heatText = texts.find((text) => text.includes("热度")) || "";
  drama.heat = heatText.replace(/热度$/, "");
  drama.views = rankingPlayText(row);
  const episodes = parseInteger(mapString(row, "episode_cnt"));
  if (!(episodes > 0)) {
    // 预约榜未上线 episode_cnt=0：不显「共0集」假集数。
    drama.totalEpisode = "";
    drama.episodeCount = "";
    drama.remark = "";
  }
  if (kind === "subscribe") {
    const expected = rankingExpectedDate(texts);
    if (expected !== "") drama.onlineDate = expected;
    drama.releaseStatus = "upcoming";
  }
  return drama;
}

function rankingCellVideos(cell) {
  const videos = [];
  const visit = (node) => {
    if (!isRecord(node)) return;
    for (const video of anyList(node.video_data)) {
      if (isRecord(video)) videos.push(video);
    }
    for (const child of anyList(node.cell_data)) visit(child);
  };
  visit(cell);
  return videos;
}

function rankingRequestParams(target) {
  return {
    scene: "10", from: "video_ranklist", bookstore_tab_type: "26",
    selected_items: target.group, sub_selected_items: target.sub,
    panel_selected_items: "", background_selected_items: "",
  };
}

// 第一页：plan/v 同时返回内容组/榜单目录与选中榜口径文案，
// 校验选中项与请求一致才收，避免接口回退默认榜冒充。
function rankingFirstCell(target, deadline) {
  const result = appRequest("GET", "/reading/bookapi/plan/v", rankingRequestParams(target), null, { deadline });
  const cells = anyList(result.data);
  const cell = cells.find((item) => isRecord(item) && mapString(item, "cell_id_str") !== "" && Array.isArray(item.cell_data));
  if (!cell) {
    throw new Error("红果官方榜单未返回榜单数据");
  }
  const groups = anyList(nested(cell, "cell_selector", "outer_row").items);
  const selectedGroup = groups.find((item) => isRecord(item) && item.is_selected === true);
  const boards = selectedGroup ? anyList(nested(selectedGroup, "sub_cell_selector", "outer_row").items) : [];
  const selectedBoard = boards.find((item) => isRecord(item) && item.is_selected === true);
  if (!selectedGroup || mapString(selectedGroup, "selector_item_id") !== target.group ||
      !selectedBoard || mapString(selectedBoard, "selector_item_id") !== target.sub) {
    throw new Error("红果官方榜单返回的榜单与请求不符");
  }
  return {
    videos: rankingCellVideos(cell),
    // 榜名/组名取 selector 原文（show_name 为官方字段，
    // title/name 兜底同义字段）；截断防异常长文案撑爆胶囊。
    boardName: mapString(selectedBoard, "show_name", "title", "name").slice(0, 40),
    groupName: mapString(selectedGroup, "show_name", "title", "name").slice(0, 40),
    updatedText: mapString(selectedBoard, "sub_title"),
    cellId: mapString(cell, "cell_id_str"),
    sessionId: mapString(cell, "session_id"),
    rankVersion: mapString(cell, "rank_version"),
    nextOffset: parseInteger(mapString(cell, "next_offset")),
    hasMore: cell.has_more === true,
  };
}

function rankingNextCell(target, context, deadline) {
  const params = Object.assign(rankingRequestParams(target), {
    tab_type: "26", cell_id: context.cellId, offset: String(context.nextOffset),
    session_id: context.sessionId, rank_version: context.rankVersion,
    limit: "40", change_type: "1",
  });
  const result = appRequest("GET", paths.bookmallCellChange, params, null, { deadline });
  const data = isRecord(result.data) ? result.data : {};
  const view = isRecord(data.cell_view) ? data.cell_view : null;
  if (view === null) {
    throw new Error("红果官方榜单分页未返回数据");
  }
  return {
    videos: rankingCellVideos(view),
    boardName: context.boardName || "",
    groupName: context.groupName || "",
    updatedText: context.updatedText,
    cellId: context.cellId,
    sessionId: firstNonEmpty(mapString(data, "session_id"), context.sessionId),
    rankVersion: firstNonEmpty(mapString(data, "rank_version"), context.rankVersion),
    nextOffset: parseInteger(mapString(data, "next_offset")),
    hasMore: data.has_more === true,
  };
}

function officialRankingPage(boardId, target, page) {
  const group = officialRankingGroups[target.group];
  const board = group.boards[target.sub];
  const deadline = Date.now() + rankingTimeoutMs;
  const cacheKey = "rankingCtx:" + target.group + ":" + target.sub;
  let cell = null;
  let rankBase = 0;
  if (page > 1) {
    let context = null;
    try {
      context = cacheRead(cacheKey);
    } catch (error) {
      context = null;
    }
    if (isRecord(context) && context.page === page - 1 && context.hasMore === true &&
        typeof context.cellId === "string" && context.cellId !== "" &&
        typeof context.nextOffset === "number" && context.nextOffset > 0) {
      rankBase = typeof context.rankBase === "number" ? context.rankBase : 0;
      cell = rankingNextCell(target, context, deadline);
    }
  }
  if (cell === null) {
    // 无分页上下文（冷启动直达第 N 页/缓存过期）：从第一页顺序
    // 走 cell/change 到目标页，名次按累计行数，不与上一页重号。
    cell = rankingFirstCell(target, deadline);
    for (let current = 1; current < page; current++) {
      if (!cell.hasMore || !(cell.nextOffset > 0)) {
        return { items: [], hasMore: false, totalPages: current, boardName: cell.boardName || "", groupName: cell.groupName || "", updatedText: cell.updatedText };
      }
      rankBase += cell.videos.length;
      cell = rankingNextCell(target, cell, deadline);
    }
  }
  const items = [];
  const seen = new Set();
  for (const row of cell.videos) {
    const drama = rankingDrama(row, group, board.kind);
    if (drama === null || seen.has(drama.sourceId)) continue;
    seen.add(drama.sourceId);
    const metric = rankingMetric(row, board.kind);
    items.push({
      rank: rankBase + items.length + 1,
      drama,
      metric: metric.metric,
      metricType: metric.metricType,
    });
  }
  if (items.length === 0) {
    throw new Error("红果官方榜单没有返回可展示的剧集");
  }
  try {
    cacheWrite(cacheKey, {
      page, rankBase: rankBase + items.length, boardName: cell.boardName || "", groupName: cell.groupName || "", updatedText: cell.updatedText,
      cellId: cell.cellId, sessionId: cell.sessionId, rankVersion: cell.rankVersion,
      nextOffset: cell.nextOffset, hasMore: cell.hasMore,
    }, 10 * minuteMs);
  } catch (error) {}
  return { items, hasMore: cell.hasMore, totalPages: 0, boardName: cell.boardName || "", groupName: cell.groupName || "", updatedText: cell.updatedText };
}

function rankingPage(boardId, page) {
  const target = parseOfficialRankingId(boardId);
  if (target === null) {
    throw new Error("未知的红果榜单");
  }
  const board = officialRankingGroups[target.group].boards[target.sub];
  try {
    return officialRankingPage(boardId, target, page);
  } catch (error) {
    // 热播类第一页可回退旧网页抓取；其余榜/分页如实报错，
    // 应用侧有 stale 兜底显示上次榜单，不拿别的榜冒充。
    if (board.kind !== "hot" || page !== 1) {
      throw error;
    }
    const legacyId = target.legacyId || officialRankingGroups[target.group].legacy;
    const fallback = rankingPageLegacyWeb(legacyId, 1);
    for (const item of fallback.items) {
      if (!item.metricType) item.metricType = "heat";
    }
    return fallback;
  }
}
