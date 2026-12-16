// 红果剧评（本地补丁，同步上游时由 scripts/hongguo_local_patches.py 重放）：
// 官方评论接口整剧剧评，与弹幕同签名链、不同 comment_source/
// server_channel（弹幕 601/1000，剧评 1/34，group_type=1、
// comment_type=2）。作者/头像/评分/点赞/回复数/时间全部取接口
// 原文，游标分页（common_list_info.cursor + has_more），无登录态
// 也可读（2026-12-15 实证：真实剧评、第二页游标续拉、末页
// has_more=false）。听书 book- 条目未实证，不挂剧评。

function reviewCount(value) {
  const count = typeof value === "number" ? value : parseInteger(mapString({ value }, "value"));
  return Number.isInteger(count) && count > 0 ? count : 0;
}

function parseReviews(result, seriesId, pageCursor) {
  const data = nested(result, "data");
  const rows = data.data_list;
  if (!Array.isArray(rows)) {
    throw new Error("红果剧评格式已变化，请稍后重试");
  }
  const info = nested(data, "common_list_info");
  const nextCursor = mapString(info, "cursor");
  const page = {
    items: [],
    cursor: nextCursor.length <= 8192 ? nextCursor : "",
    hasMore: info.has_more === true && nextCursor !== "" && nextCursor !== pageCursor,
    total: reviewCount(info.total),
  };
  const seen = new Set();
  for (const row of rows) {
    const comment = nested(row, "comment");
    const common = nested(comment, "common");
    const groupId = mapString(common, "group_id");
    const status = mapString(common, "status");
    if ((status !== "" && status !== "1") || (groupId !== "" && groupId !== seriesId)) {
      continue;
    }
    const id = mapString(comment, "comment_id") || mapString(common, "comment_id");
    let text = (mapString(nested(common, "content"), "text") ||
      mapString(common, "text") || mapString(comment, "text"))
      .replace(/[\p{Cc}\u2028\u2029]/gu, " ")
      .trim();
    if (id === "" || id.length > 120 || text === "" || seen.has(id)) {
      continue;
    }
    const characters = Array.from(text);
    if (characters.length > 2000) {
      text = characters.slice(0, 2000).join("") + "…";
    }
    seen.add(id);
    const baseInfo = nested(common, "user_info", "base_info");
    const avatar = mapString(baseInfo, "user_avatar");
    const expand = nested(comment, "expand");
    const score = mapString(expand, "score");
    const scoreValue = parseNumber(score);
    let createdAt = reviewCount(common.create_timestamp);
    if (createdAt > 1000000000000) {
      createdAt = Math.floor(createdAt / 1000);
    }
    const stat = nested(comment, "stat");
    page.items.push({
      id,
      text,
      author: mapString(baseInfo, "user_name").slice(0, 60),
      avatar: avatar.length <= 2048 && httpAddress(avatar) ? avatar : "",
      score: scoreValue > 0 && scoreValue <= 10 ? score : "",
      scoreText: mapString(expand, "score_suffix_text").slice(0, 60),
      likeCount: reviewCount(stat.digg_count),
      replyCount: reviewCount(stat.reply_count),
      createdAt,
    });
    if (page.items.length >= 50) {
      break;
    }
  }
  return page;
}

function reviews(sourceId, cursor) {
  let seriesId = typeof sourceId === "string" ? sourceId.trim() : "";
  if (seriesId.startsWith(legacySeriesPrefix)) {
    seriesId = seriesId.slice(legacySeriesPrefix.length);
  }
  if (!numericId(seriesId)) {
    throw new Error("该剧暂不支持剧评");
  }
  const pageCursor = typeof cursor === "string" ? cursor : "";
  if (pageCursor.length > 8192 || /[\r\n\x00]/.test(pageCursor)) {
    throw new Error("剧评分页标记无效，请重新打开剧评");
  }
  const key = "reviews:" + seriesId + ":" + host.hexEncode(host.md5(pageCursor));
  const cached = cacheRead(key);
  if (cached !== null) {
    if (cached.error) {
      throw new Error(cached.error);
    }
    return cached.page;
  }
  const body = {
    comment_source: 1, server_channel: 34, group_id: seriesId, group_type: 1,
    comment_type: 2, sort: 1, count: 20, cursor: pageCursor, aid: 8662,
    compliance_status: 0,
    business_param: { book_id: seriesId, need_count: pageCursor === "" },
  };
  let page;
  try {
    const result = appRequest(
      "POST",
      "/novel/commentapi/comment/list/" + seriesId + "/v1/",
      null,
      body,
      { comment: true, background: true, commentSource: 1, serverChannel: 34 },
    );
    page = parseReviews(result, seriesId, pageCursor);
  } catch (error) {
    cacheWrite(key, { error: message(error) }, 15 * secondMs);
    throw error;
  }
  cacheWrite(key, { page }, 2 * minuteMs);
  return page;
}
