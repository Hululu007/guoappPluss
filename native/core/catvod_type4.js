// type4 JSON 接口站适配器（TVBox type=4 / 苹果CMS provide JSON 协议）。
// 由糖果内置生成为 catvod-js 模块的 main.js：接口地址与站点配置经
// manifest 的 catvod 段注入 init(extend)，不下载任何第三方代码，全端可跑。
// 协议：{api}?ac=list&t=&pg= 分类与列表，ac=detail&ids= 详情，
// ac=list&wd=&pg= 搜索；响应 {code,page,pagecount,limit,total,list,class}。
import {Spider} from "catvod";

function t4Str(value) {
  return value === undefined || value === null ? "" : String(value);
}
function t4Obj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

export default class Type4Spider extends Spider {
  init(extend) {
    let cfg = {};
    try { cfg = JSON.parse(t4Str(extend)) || {}; } catch (_) { cfg = {}; }
    this.api = t4Str(cfg.api).trim();
    this.playUrl = t4Str(cfg.playUrl).trim();
    this.filterable = cfg.filterable;
    this.categories = Array.isArray(cfg.categories)
      ? cfg.categories.map(t4Str).filter(Boolean) : [];
    // ext 可能是对象（headers/filter 配置）、JSON 文本或筛选配置地址。
    let ext = cfg.ext;
    if (typeof ext === "string") {
      const text = ext.trim();
      if (text.startsWith("{") || text.startsWith("[")) {
        try { ext = JSON.parse(text); } catch (_) { ext = {}; }
      } else if (/^https?:\/\//i.test(text)) {
        this.extUrl = text;
        ext = {};
      } else {
        ext = {};
      }
    }
    this.ext = t4Obj(ext) ? ext : {};
    this.headers = {};
    const rawHeaders = this.ext.headers || this.ext.header || {};
    if (t4Obj(rawHeaders)) {
      for (const key of Object.keys(rawHeaders)) {
        this.headers[key] = t4Str(rawHeaders[key]);
      }
    }
    this.filters = this.filterable === 0 ? null
      : (this.ext.filters || this.ext.filter || null);
    this.extLoaded = null;
  }

  // ext 是地址时拉一次筛选配置（失败忽略，不阻断浏览）。
  loadExt() {
    if (!this.extUrl) return Promise.resolve();
    if (!this.extLoaded) {
      this.extLoaded = this.net.req(this.extUrl, {headers: this.headers, timeout: 15000})
        .then((response) => {
          const data = this.parseJson(response && response.content);
          if (t4Obj(data)) {
            if (!this.filters && this.filterable !== 0) {
              this.filters = data.filters || data.filter || data;
            }
            const rawHeaders = data.headers || data.header;
            if (t4Obj(rawHeaders)) {
              for (const key of Object.keys(rawHeaders)) {
                if (!(key in this.headers)) this.headers[key] = t4Str(rawHeaders[key]);
              }
            }
          }
        })
        .catch(() => {});
    }
    return this.extLoaded;
  }

  parseJson(content) {
    let text = t4Str(content).replace(/^﻿/, "").trim();
    if (!text) return null;
    // 容忍 JSONP 包裹与前后杂质，截取最外层对象。
    const start = text.indexOf("{");
    const end = text.lastIndexOf("}");
    if (start < 0 || end <= start) return null;
    text = text.slice(start, end + 1);
    try { return JSON.parse(text); } catch (_) { return null; }
  }

  async call(params) {
    if (!this.api) throw new Error("type4 站点缺少接口地址");
    await this.loadExt();
    const query = Object.keys(params)
      .filter((key) => params[key] !== undefined && params[key] !== null && params[key] !== "")
      .map((key) => encodeURIComponent(key) + "=" + encodeURIComponent(t4Str(params[key])))
      .join("&");
    const url = this.api + (this.api.includes("?") ? "&" : "?") + query;
    const response = await this.net.req(url, {headers: this.headers, timeout: 20000});
    if (response && response.error) throw new Error(response.error);
    if (response && response.code && (response.code < 200 || response.code >= 300)) {
      throw new Error("接口返回 HTTP " + response.code);
    }
    const data = this.parseJson(response && response.content);
    if (!t4Obj(data)) throw new Error("接口未返回 JSON 数据（该站可能不是 type4 JSON 接口）");
    const hasPayload = Array.isArray(data.list) || Array.isArray(data.class);
    if (!hasPayload && data.code !== undefined && Number(data.code) !== 1) {
      throw new Error(t4Str(data.msg) || "接口返回错误");
    }
    return data;
  }

  normalizeList(data, pg) {
    const list = Array.isArray(data.list) ? data.list : [];
    return {
      list: list.map((vod) => this.normalizeVod(vod)),
      page: Number(data.page) || Number(pg) || 1,
      pagecount: Number(data.pagecount) || 0,
      limit: Number(data.limit) || list.length || 20,
      total: Number(data.total) || list.length,
    };
  }

  normalizeVod(vod) {
    const item = Object.assign({}, t4Obj(vod) ? vod : {});
    item.vod_id = t4Str(item.vod_id);
    item.vod_name = t4Str(item.vod_name);
    if (item.vod_pic) {
      try { item.vod_pic = new URL(t4Str(item.vod_pic), this.api).href; } catch (_) {}
    }
    return item;
  }

  normalizeFilters() {
    // ext 筛选配置两种形态：{typeId: [组...]} 或直接 [组...]（全分类共用）。
    if (Array.isArray(this.filters)) return {"*": this.filters};
    if (t4Obj(this.filters)) return this.filters;
    return null;
  }

  async homeContent(filter) {
    let data = await this.call({ac: "list", pg: 1});
    if (!Array.isArray(data.class) || data.class.length === 0) {
      try {
        const retry = await this.call({ac: "videolist", pg: 1});
        if (Array.isArray(retry.class) && retry.class.length > 0) data = retry;
      } catch (_) {}
    }
    let classes = (Array.isArray(data.class) ? data.class : [])
      .map((item) => ({
        type_id: t4Str(item && item.type_id),
        type_name: t4Str(item && item.type_name).trim(),
        type_sort: Number(item && item.type_sort) || 0,
      }))
      .filter((item) => item.type_id && item.type_name);
    const seen = new Set();
    classes = classes.filter((item) => {
      if (seen.has(item.type_id)) return false;
      seen.add(item.type_id);
      return true;
    });
    if (this.categories.length > 0) {
      const wanted = new Set(this.categories);
      const picked = classes.filter(
        (item) => wanted.has(item.type_name) || wanted.has(item.type_id));
      if (picked.length > 0) classes = picked;
    }
    classes.sort((a, b) => a.type_sort - b.type_sort);
    const result = {class: classes, list: this.normalizeList(data, 1).list};
    if (filter) {
      const filters = this.normalizeFilters();
      if (filters) {
        result.filters = {};
        for (const item of classes) {
          const groups = filters[item.type_id] || filters["*"];
          if (Array.isArray(groups) && groups.length > 0) {
            result.filters[item.type_id] = groups;
          }
        }
      }
    }
    return result;
  }

  async categoryContent(tid, pg, filter, extend) {
    const params = {ac: "list", t: t4Str(tid), pg: t4Str(pg) || "1"};
    const chosen = {};
    if (t4Obj(extend)) {
      for (const key of Object.keys(extend)) {
        const value = t4Str(extend[key]);
        if (value) chosen[key] = value;
      }
    }
    if (Object.keys(chosen).length > 0) {
      // type4 筛选：f 传 JSON，同时展开为普通参数，两种服务端都兼容。
      params.f = JSON.stringify(chosen);
      for (const key of Object.keys(chosen)) {
        if (!(key in params)) params[key] = chosen[key];
      }
    }
    const data = await this.call(params);
    return this.normalizeList(data, pg);
  }

  async searchContent(key, quick, pg) {
    const keyword = t4Str(key).trim();
    let data = await this.call({ac: "list", wd: keyword, pg: t4Str(pg) || "1"});
    if (!Array.isArray(data.list) || data.list.length === 0) {
      try {
        const retry = await this.call({ac: "detail", wd: keyword, pg: t4Str(pg) || "1"});
        if (Array.isArray(retry.list) && retry.list.length > 0) data = retry;
      } catch (_) {}
    }
    return this.normalizeList(data, pg);
  }

  async detailContent(ids) {
    const joined = (Array.isArray(ids) ? ids : [ids]).map(t4Str).filter(Boolean).join(",");
    let data = await this.call({ac: "detail", ids: joined});
    if (!Array.isArray(data.list) || data.list.length === 0) {
      try {
        const retry = await this.call({ac: "videolist", ids: joined});
        if (Array.isArray(retry.list) && retry.list.length > 0) data = retry;
      } catch (_) {}
    }
    const result = this.normalizeList(data, 1);
    return {list: result.list};
  }

  playerContent(flag, id, vipFlags) {
    const url = t4Str(id).trim();
    const header = Object.assign({}, this.headers);
    if (!Object.keys(header).some((key) => key.toLowerCase() === "referer")) {
      try { header.Referer = new URL(this.api).origin + "/"; } catch (_) {}
    }
    const direct = /\.(m3u8|mp4|mkv|flv|ts|mov|webm)(\?|#|$)/i.test(url) ||
      /m3u8/i.test(url);
    if (direct) return {parse: 0, url, header};
    if (this.playUrl) {
      // 配置了解析前缀：拼解析地址，需网页嗅探，兼容层会明确报错不假装能播。
      return {parse: 1, url: this.playUrl + encodeURIComponent(url), header};
    }
    // 非直链且无解析配置：原样返回并标 parse=1，上层明确提示不支持嗅探。
    return {parse: 1, url, header};
  }
}
