// 红果账号同步（本地补丁，同步上游时由 scripts/hongguo_local_patches.py 重放）：
// 官方账号登录（官网扫码 / 短信）+ 观看记录与追剧的双向同步协议面。
// 思路借鉴唐三果的云端账号实现（接口形状为官方公开协议面），代码为本项目新写。
// 模块无状态：登录 cookie 由应用侧保管，每次命令随 payload 传入，
// 模块只负责签名请求与响应解析，不落盘任何凭据。
// 已知限制：官方没有服务端删除观看记录的入口（唐三果完整探测过
// read_history/update 与 read_progress/upload 的删除字段组合，均无效），
// deleteHistory 如实返回 unsupported，由应用侧用墓碑+回收站处理，
// 不假装删成功。追剧（视频书架）增删有正式入口，可双向同步。

const accountWebBase = "https://hongguoduanju.com";
const accountPaths = {
  profile: "/reading/user/info/v1/",
  history: "/reading/bookapi/read_progress/list/v1/",
  multiDetail: "/reading/bookapi/multi-detail/v1/",
  shelfInfo: "/reading/bookapi/bookshelf/video/info/v1/",
  shelfUpdate: "/reading/bookapi/bookshelf/video/update/v1/",
  progressUpload: "/reading/bookapi/read_progress/upload/v1/",
};

function accountJarParse(text) {
  const jar = {};
  for (const part of String(text || "").split(";")) {
    const eq = part.indexOf("=");
    if (eq <= 0) continue;
    const name = part.slice(0, eq).trim();
    const value = part.slice(eq + 1).trim();
    if (name !== "") jar[name] = value;
  }
  return jar;
}

function accountJarText(jar) {
  return Object.keys(jar)
    .filter((name) => jar[name] !== "")
    .map((name) => name + "=" + jar[name])
    .join("; ");
}

function accountAbsorbCookies(jar, headers) {
  if (!isRecord(headers)) return jar;
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() !== "set-cookie") continue;
    const values = Array.isArray(headers[key]) ? headers[key] : [headers[key]];
    for (const raw of values) {
      const first = String(raw).split(";")[0];
      const eq = first.indexOf("=");
      if (eq <= 0) continue;
      const name = first.slice(0, eq).trim();
      const value = first.slice(eq + 1).trim();
      if (name === "") continue;
      if (value === "" || value === "deleted") delete jar[name];
      else jar[name] = value;
    }
  }
  return jar;
}

function accountMix(value) {
  // 官网 passport 的 mix_mode 编码：UTF-8 字节逐个异或 5 后转十六进制。
  return Array.from(host.utf8Encode(String(value)))
    .map((byte) => (byte ^ 5).toString(16).padStart(2, "0"))
    .join("");
}

function accountWebCall(path, jar, params, form) {
  const query = Object.assign(
    {
      aid: "513755",
      passport_jssdk_version: "3.4.10",
      passport_jssdk_type: "normal",
      account_sdk_source: "web",
      is_from_ttaccountsdk: "1",
      language: "zh",
    },
    params || {},
  );
  const url = accountWebBase + path + "?" + encodeQuery(query);
  const headers = {
    "User-Agent":
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
    Referer: accountWebBase + "/",
    Origin: accountWebBase,
    Accept: "application/json, text/javascript",
  };
  const cookie = accountJarText(jar);
  if (cookie !== "") headers.Cookie = cookie;
  if (jar.passport_csrf_token) {
    headers["x-tt-passport-csrf-token"] = jar.passport_csrf_token;
  }
  let body = "";
  if (form) {
    body = encodeQuery(form);
    headers["Content-Type"] = "application/x-www-form-urlencoded";
  }
  const ticket = host.reserve({ url });
  const response = host.fetch({
    method: form ? "POST" : "GET",
    url,
    headers,
    body,
    ticket,
    limit: 1024 * 1024,
    timeoutMs: appRequestTimeoutMs,
    followRedirects: false,
    anyStatus: true,
  });
  accountAbsorbCookies(jar, response.headers);
  let result = null;
  try {
    result = parseJson(response.body);
  } catch (error) {
    result = null;
  }
  if (!isRecord(result)) {
    throw new Error("红果官网登录接口返回异常（HTTP " + response.status + "）");
  }
  if (result.message !== "success") {
    const data = nested(result, "data");
    const code = mapString(data, "error_code");
    if (data.verify_center_decision_conf !== undefined) {
      throw new Error("红果要求完成滑块验证，请改用扫码登录");
    }
    const description = mapString(data, "description");
    throw new Error(
      (description || "红果官网登录失败") + (code ? "（错误码 " + code + "）" : ""),
    );
  }
  return nested(result, "data");
}

function accountQr(jar) {
  const data = accountWebCall("/passport/web/get_qrcode/", jar, {
    next: accountWebBase + "/",
  });
  const token = mapString(data, "token");
  const image = mapString(data, "qrcode");
  if (token === "" || image === "") {
    throw new Error("红果官网未返回登录二维码");
  }
  let expiresIn = parseInteger(mapString(data, "expire_time"));
  if (!(expiresIn > 0)) expiresIn = 180;
  if (expiresIn > 1000000000) {
    expiresIn = Math.max(0, Math.min(600, expiresIn - Math.floor(Date.now() / 1000)));
  } else {
    expiresIn = Math.max(0, Math.min(600, expiresIn));
  }
  return { token, image, expiresIn, cookies: accountJarText(jar) };
}

function accountFollowRedirect(jar, value) {
  let url = value.startsWith("http") ? value : accountWebBase + value;
  for (let hop = 0; hop < 5; hop++) {
    const parsed = parseAddress(url);
    if (parsed === null || parsed.scheme !== "https" || parsed.hostname !== "hongguoduanju.com") {
      throw new Error("红果登录确认跳转到不支持的站点");
    }
    const headers = {
      "User-Agent":
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
      Referer: accountWebBase + "/",
    };
    const cookie = accountJarText(jar);
    if (cookie !== "") headers.Cookie = cookie;
    const ticket = host.reserve({ url });
    const response = host.fetch({
      method: "GET",
      url,
      headers,
      body: "",
      ticket,
      limit: 1024 * 1024,
      timeoutMs: appRequestTimeoutMs,
      followRedirects: false,
      anyStatus: true,
    });
    accountAbsorbCookies(jar, response.headers);
    if (response.status < 300 || response.status >= 400) {
      if (response.status >= 400) {
        throw new Error("红果登录确认失败（HTTP " + response.status + "）");
      }
      return;
    }
    let location = "";
    if (isRecord(response.headers)) {
      for (const key of Object.keys(response.headers)) {
        if (key.toLowerCase() === "location") {
          const values = response.headers[key];
          location = String(Array.isArray(values) ? values[0] : values);
        }
      }
    }
    if (location === "") return;
    url = location.startsWith("http") ? location : accountWebBase + location;
  }
  throw new Error("红果登录确认跳转次数过多");
}

function accountHasSession(jar) {
  return Boolean(jar.sessionid || jar.sessionid_ss);
}

function accountRequest(cookie, path, extra, payload) {
  // 账号接口走 App 通道签名（与唐三果一致的版本口径：读 7.2.2.32、写 7.3.9.32）。
  // 设备身份优先用模块已注册设备；官方拒绝时退空 device_id/iid 再试一次
  // （官网登录态在唐三果实现里即以空设备号请求）。此点未经真机验证。
  ensureDevice(false, "");
  const [deviceId, installId] = deviceOf(currentState(), false);
  const body =
    payload === null || payload === undefined
      ? null
      : typeof payload === "string"
        ? payload
        : JSON.stringify(payload);
  let lastError = null;
  for (const identity of [
    [deviceId, installId],
    ["", ""],
  ]) {
    const query = Object.assign(appQuery(identity[0], identity[1]), extra || {});
    query.version_code = body !== null ? "73932" : "72232";
    query.manifest_version_code = query.version_code;
    query.update_version_code = query.version_code;
    query.version_name = body !== null ? "7.3.9.32" : "7.2.2.32";
    query._rticket = String(Date.now());
    const rawQuery = encodeQuery(query);
    const url = playbackBaseUrl + path + "?" + rawQuery;
    const headers = {
      "User-Agent": appUserAgent,
      Accept: "application/json",
      "X-XS-From-Web": "0",
      "Sdk-Version": "2",
      Cookie: cookie,
    };
    Object.assign(
      headers,
      signPlayer(rawQuery, body, query.aid, identity[0], Date.now(), host.randomBytes(11)),
    );
    if (body !== null) headers["Content-Type"] = "application/json; charset=utf-8";
    const ticket = host.reserve({ url });
    const response = host.fetch({
      method: body !== null ? "POST" : "GET",
      url,
      headers,
      body: body === null ? "" : body,
      ticket,
      limit: responseLimit,
      timeoutMs: appRequestTimeoutMs,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status !== 200 || response.body.length === 0) {
      lastError = new Error("红果账号接口 HTTP " + response.status);
      continue;
    }
    let result = null;
    try {
      result = parseJson(response.body);
    } catch (error) {
      result = null;
    }
    if (!isRecord(result)) {
      lastError = new Error("红果账号接口返回格式异常");
      continue;
    }
    const code = mapString(result, "code", "Code", "status_code");
    if (code !== "" && code !== "0") {
      const hint = mapString(result, "message", "msg");
      lastError = failure(
        "红果账号接口不可用（错误码 " + truncate(code, 20) + (hint ? "：" + truncate(hint, 60) : "") + "），请重新登录或稍后重试",
        { apiCode: code },
      );
      continue;
    }
    return result;
  }
  throw lastError || new Error("红果账号接口未返回有效数据");
}

function accountStampMs(value) {
  const stamp = parseInteger(String(value === undefined || value === null ? "" : value));
  if (!(stamp > 0)) return 0;
  return stamp <= 9999999999 ? stamp * 1000 : stamp;
}

function accountEpisodeCount(row) {
  for (const key of ["episode_cnt", "episode_count", "drama_chapter_number"]) {
    const count = parseInteger(mapString(row, key));
    if (count > 0) return count;
  }
  return 0;
}

function accountHistory(cookie) {
  const result = accountRequest(cookie, accountPaths.history, {
    book_types: "2",
    limit: "50",
  });
  const rows = Array.isArray(result.video_data)
    ? result.video_data
    : Array.isArray(nested(result, "data").video_data)
      ? nested(result, "data").video_data
      : null;
  if (rows === null) throw new Error("红果云端历史数据格式已变化");
  const progress = [];
  const seen = new Set();
  for (const row of rows) {
    if (!isRecord(row)) continue;
    const sourceId = firstNonEmpty(mapString(row, "series_id"), mapString(row, "book_id"));
    const episodeId = mapString(row, "vid");
    if (!numericId(sourceId) || !numericId(episodeId) || seen.has(sourceId)) continue;
    seen.add(sourceId);
    const vidIndex = parseInteger(mapString(row, "vid_index"));
    progress.push({
      sourceId,
      episodeId,
      episode: vidIndex > 0 ? vidIndex : 1,
      position: Math.max(0, parseInteger(mapString(row, "current_play_time")) || 0),
      duration: Math.max(0, parseInteger(mapString(row, "current_total_time")) || 0),
      updatedAtMs: accountStampMs(row.last_watch_time),
      episodes: Math.max(0, parseInteger(mapString(row, "episode_count")) || 0),
      title: "",
      cover: "",
      description: "",
    });
  }
  progress.sort((a, b) => b.updatedAtMs - a.updatedAtMs);
  if (progress.length === 0) return { items: [] };
  const details = accountRequest(cookie, accountPaths.multiDetail, {
    book_id: progress.map((item) => item.sourceId).join(","),
    book_type: "2",
  });
  const detailRows = Array.isArray(details.data) ? details.data : [];
  const byId = {};
  for (const row of detailRows) {
    if (!isRecord(row)) continue;
    const id = mapString(row, "book_id");
    if (id !== "") byId[id] = row;
  }
  for (const item of progress) {
    const row = byId[item.sourceId];
    if (!row) continue;
    item.title = mapString(row, "book_name");
    item.cover = mapString(row, "thumb_url");
    item.description = mapString(row, "abstract");
    const count = accountEpisodeCount(row);
    if (count > 0) item.episodes = count;
  }
  return { items: progress };
}

function accountFavorites(cookie) {
  const result = accountRequest(cookie, accountPaths.shelfInfo, {});
  const data = nested(result, "data");
  if (!("video_shelf_info" in data)) throw new Error("红果账户收藏列表格式已变化");
  const rows = Array.isArray(data.video_shelf_info) ? data.video_shelf_info : [];
  const items = [];
  const seen = new Set();
  for (const row of rows) {
    if (!isRecord(row)) continue;
    const video = isRecord(row.video_data) ? row.video_data : row;
    const sourceId = firstNonEmpty(
      mapString(video, "series_id"),
      mapString(row, "series_id"),
      mapString(row, "book_id"),
    );
    const title = firstNonEmpty(
      mapString(row, "series_title"),
      mapString(video, "title"),
      mapString(row, "book_name"),
    );
    if (!numericId(sourceId) || title === "" || seen.has(sourceId)) continue;
    seen.add(sourceId);
    items.push({
      sourceId,
      title,
      cover: firstNonEmpty(
        mapString(row, "series_cover_url"),
        mapString(video, "cover"),
        mapString(video, "cover_url"),
        mapString(video, "thumb_url"),
        mapString(row, "thumb_url"),
      ),
      description: firstNonEmpty(
        mapString(row, "series_intro"),
        mapString(video, "video_desc"),
        mapString(row, "abstract"),
      ),
      episodes: accountEpisodeCount(video) || accountEpisodeCount(row),
      collectedAtMs: accountStampMs(row.collect_time),
    });
  }
  if (rows.length > 0 && items.length === 0) {
    throw new Error("红果账户收藏条目格式已变化");
  }
  items.sort((a, b) => b.collectedAtMs - a.collectedAtMs);
  return { items };
}

function accountPushProgress(cookie, items) {
  const books = [];
  for (const item of Array.isArray(items) ? items : []) {
    if (!isRecord(item)) continue;
    const sourceId = String(item.sourceId || "");
    const episodeId = String(item.episodeId || "");
    if (!numericId(sourceId) || !numericId(episodeId)) continue;
    const position = Math.max(0, Math.trunc(Number(item.position) || 0));
    const duration = Math.max(0, Math.trunc(Number(item.duration) || 0));
    books.push({
      book_id: sourceId,
      item_id: episodeId,
      vid_index: Math.max(1, Math.trunc(Number(item.episode) || 1)),
      current_play_time: position,
      current_total_time: duration,
      episode_count: Math.max(0, Math.trunc(Number(item.episodes) || 0)),
      read_timestamp_ms: Math.max(0, Math.trunc(Number(item.updatedAtMs) || Date.now())),
      book_type: 2,
      progress_rate: duration > 0 ? String(Math.min(1, Math.max(0, position / duration))) : "0",
      player_cumulative_total_duration: position,
    });
  }
  if (books.length === 0) return { pushed: 0 };
  accountRequest(cookie, accountPaths.progressUpload, {}, { books, write_mode: 1 });
  return { pushed: books.length };
}

function accountSetFavorite(cookie, sourceId, add) {
  if (!numericId(String(sourceId || ""))) throw new Error("红果剧集编号无效");
  const entry = {
    book_id: String(sourceId),
    book_type: 2,
    modify_time: Date.now(),
    video_shelf_operate_type: add ? 0 : 1,
  };
  if (!add) entry.group_name = "";
  const body = { is_cancelled: false, update_bookshelf_video_list: [entry] };
  if (add) {
    body.shark_extra = {
      enter_from: "MainFragmentActivity",
      previous_page: "",
      page_list: "MainFragmentActivity",
      is_active_behavior: "true",
      inactive_type: "0",
    };
  }
  accountRequest(cookie, accountPaths.shelfUpdate, {}, body);
  return { ok: true };
}

function account(command, payload) {
  const input = isRecord(payload) ? payload : {};
  const cookie = String(input.cookie || "");
  switch (command) {
    case "":
    case "status":
      return { loggedIn: cookie !== "", name: "", fields: [] };
    case "qr":
      return accountQr(accountJarParse(input.cookies));
    case "qrPoll": {
      const jar = accountJarParse(input.cookies);
      const token = String(input.token || "");
      if (token === "") throw new Error("请先获取二维码");
      const data = accountWebCall("/passport/web/check_qrconnect/", jar, {
        next: accountWebBase + "/",
        token,
      });
      const status = mapString(data, "status");
      if (status === "5" || status === "expired") {
        throw new Error("二维码已过期，请重新获取");
      }
      if (status === "3" || status === "confirmed") {
        const redirect = mapString(data, "redirect_url");
        if (redirect !== "") accountFollowRedirect(jar, redirect);
      }
      return {
        done: accountHasSession(jar),
        cookie: accountHasSession(jar) ? accountJarText(jar) : "",
        cookies: accountJarText(jar),
      };
    }
    case "sendCode": {
      const jar = accountJarParse(input.cookies);
      if (!jar.passport_csrf_token) accountQr(jar);
      const mobile = String(input.mobile || "").trim();
      if (mobile === "") throw new Error("请输入手机号");
      const data = accountWebCall("/passport/web/send_code/", jar, {}, {
        mobile: accountMix(mobile.startsWith("+") ? mobile : "+86 " + mobile),
        type: accountMix("24"),
        mix_mode: "1",
        fixed_mix_mode: "1",
      });
      const retry = parseInteger(mapString(data, "retry_time"));
      return {
        cookies: accountJarText(jar),
        masked: mapString(data, "mobile"),
        retrySeconds: retry > 0 ? retry : 60,
      };
    }
    case "verifyCode": {
      const jar = accountJarParse(input.cookies);
      const mobile = String(input.mobile || "").trim();
      const code = String(input.code || "").trim();
      if (mobile === "" || code === "") throw new Error("请输入手机号和验证码");
      accountWebCall("/passport/web/sms_login/", jar, {}, {
        mobile: accountMix(mobile.startsWith("+") ? mobile : "+86 " + mobile),
        code: accountMix(code),
        login_only: "true",
        mix_mode: "1",
        fixed_mix_mode: "1",
      });
      if (!accountHasSession(jar)) {
        throw new Error("红果官网尚未下发登录态，请重试或改用扫码登录");
      }
      return { cookie: accountJarText(jar), cookies: accountJarText(jar) };
    }
    case "profile": {
      if (cookie === "") throw new Error("请先登录红果账号");
      const result = accountRequest(cookie, accountPaths.profile, {});
      const data = nested(result, "data");
      const id = mapString(data, "biz_user_id");
      if (id === "") {
        throw new Error("该手机号还没有红果账号资料，请先用官方红果 App 登录一次再回来试");
      }
      return { id, name: mapString(data, "user_name") || "红果用户" };
    }
    case "history":
      if (cookie === "") throw new Error("请先登录红果账号");
      return accountHistory(cookie);
    case "favorites":
      if (cookie === "") throw new Error("请先登录红果账号");
      return accountFavorites(cookie);
    case "pushProgress":
      if (cookie === "") throw new Error("请先登录红果账号");
      return accountPushProgress(cookie, input.items);
    case "setFavorite":
      if (cookie === "") throw new Error("请先登录红果账号");
      return accountSetFavorite(cookie, input.sourceId, input.add === true);
    case "deleteHistory":
      // 官方无服务端删除入口（见文件头注释），如实返回，不假装成功。
      return { deleted: false, unsupported: true };
    default:
      throw new Error("红果账号命令不支持：" + command);
  }
}
