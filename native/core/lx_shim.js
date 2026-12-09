// 落雪音乐（LX Music）自定义音源兼容层：在 goja 内提供 globalThis.lx。
// 音源脚本只负责 musicUrl/lyric/pic 解析，搜索与歌单由应用侧平台接口完成，
// 与落雪本体分工一致。网络走宿主 __lxFetch（公网标准端口策略），
// 定时器走宿主泵，加密走宿主原语。脚本原文不做变换直接求值。

function __lxStr(value) {
  return value === undefined || value === null ? "" : String(value);
}
function __lxBytes(value) {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (Array.isArray(value)) return new Uint8Array(value);
  return host.utf8Encode(__lxStr(value));
}

// ---- Buffer（落雪 utils.buffer 与 Node 风格 Buffer.from 的共同底座）----
class LxBuffer extends Uint8Array {
  toString(encoding) {
    return __lxBufToString(this, encoding || "utf8");
  }
  static from(data, encoding) {
    if (data instanceof Uint8Array) return new LxBuffer(data);
    if (Array.isArray(data)) return new LxBuffer(data);
    if (data instanceof ArrayBuffer) return new LxBuffer(new Uint8Array(data));
    return new LxBuffer(__lxDecodeText(__lxStr(data), encoding || "utf8"));
  }
  static alloc(size, fill) {
    const buf = new LxBuffer(size);
    if (fill !== undefined) buf.fill(typeof fill === "number" ? fill : __lxBytes(fill)[0] || 0);
    return buf;
  }
  static concat(list) {
    let total = 0;
    for (const item of list) total += item.length;
    const out = new LxBuffer(total);
    let offset = 0;
    for (const item of list) { out.set(item, offset); offset += item.length; }
    return out;
  }
  static isBuffer(value) { return value instanceof Uint8Array; }
}
function __lxDecodeText(text, encoding) {
  switch (__lxStr(encoding).toLowerCase()) {
    case "base64": return host.base64Decode(text);
    case "hex": return host.hexDecode(text);
    case "binary": case "latin1": {
      const bytes = new Uint8Array(text.length);
      for (let i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i) & 0xff;
      return bytes;
    }
    default: return host.utf8Encode(text);
  }
}
function __lxBufToString(buf, encoding) {
  const bytes = __lxBytes(buf);
  switch (__lxStr(encoding).toLowerCase()) {
    case "base64": return host.base64Encode(bytes);
    case "hex": return host.hexEncode(bytes);
    case "binary": case "latin1": {
      let out = "";
      for (let i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
      return out;
    }
    default: return host.utf8Decode(bytes);
  }
}
if (typeof globalThis.Buffer === "undefined") globalThis.Buffer = LxBuffer;

// ---- Web 标准面补齐 ----
if (typeof globalThis.TextEncoder === "undefined") {
  globalThis.TextEncoder = class { encode(text) { return host.utf8Encode(__lxStr(text)); } };
}
if (typeof globalThis.TextDecoder === "undefined") {
  globalThis.TextDecoder = class {
    constructor(label) { this.encoding = __lxStr(label || "utf-8").toLowerCase(); }
    decode(data) { return host.utf8Decode(__lxBytes(data === undefined ? new Uint8Array(0) : data)); }
  };
}
if (typeof globalThis.atob === "undefined") {
  globalThis.atob = function (text) { return __lxBufToString(host.base64Decode(__lxStr(text)), "binary"); };
  globalThis.btoa = function (text) { return host.base64Encode(__lxDecodeText(__lxStr(text), "binary")); };
}
if (typeof globalThis.URLSearchParams === "undefined") {
  globalThis.URLSearchParams = class {
    constructor(init) {
      this.pairs = [];
      if (typeof init === "string") {
        for (const part of init.replace(/^\?/, "").split("&")) {
          if (!part) continue;
          const at = part.indexOf("=");
          const key = at < 0 ? part : part.slice(0, at);
          const value = at < 0 ? "" : part.slice(at + 1);
          this.pairs.push([decodeURIComponent(key.replace(/\+/g, " ")),
            decodeURIComponent(value.replace(/\+/g, " "))]);
        }
      } else if (init && typeof init === "object") {
        for (const key of Object.keys(init)) this.pairs.push([key, __lxStr(init[key])]);
      }
    }
    get(key) { const hit = this.pairs.find((p) => p[0] === key); return hit ? hit[1] : null; }
    set(key, value) { this.delete(key); this.pairs.push([key, __lxStr(value)]); }
    append(key, value) { this.pairs.push([key, __lxStr(value)]); }
    delete(key) { this.pairs = this.pairs.filter((p) => p[0] !== key); }
    has(key) { return this.pairs.some((p) => p[0] === key); }
    toString() {
      return this.pairs.map((p) => encodeURIComponent(p[0]) + "=" + encodeURIComponent(p[1])).join("&");
    }
  };
}
if (typeof globalThis.URL === "undefined") {
  globalThis.URL = class {
    constructor(url, base) {
      const href = base ? host.resolveUrl(__lxStr(base), __lxStr(url)) : __lxStr(url);
      const parsed = host.parseUrl(href);
      this.href = parsed.href;
      this.protocol = parsed.scheme ? parsed.scheme + ":" : "";
      this.host = parsed.host;
      this.hostname = parsed.hostname;
      this.port = parsed.port;
      this.pathname = parsed.path;
      this.search = parsed.query ? "?" + parsed.query : "";
      this.hash = parsed.fragment ? "#" + parsed.fragment : "";
      this.origin = parsed.scheme && parsed.host ? parsed.scheme + "://" + parsed.host : "null";
      this.searchParams = new URLSearchParams(parsed.query || "");
    }
    toString() { return this.href; }
  };
}
if (typeof globalThis.console === "undefined") {
  const log = function () {
    host.__lxLog(Array.prototype.map.call(arguments, __lxStr).join(" "));
  };
  globalThis.console = {log: log, info: log, warn: log, error: log, debug: log};
}
globalThis.setTimeout = function (callback, delay) {
  const args = Array.prototype.slice.call(arguments, 2);
  return host.__lxSetTimer(Math.max(0, Number(delay) || 0), false, function () {
    if (typeof callback === "function") callback.apply(undefined, args);
  });
};
globalThis.setInterval = function (callback, delay) {
  const args = Array.prototype.slice.call(arguments, 2);
  return host.__lxSetTimer(Math.max(1, Number(delay) || 0), true, function () {
    if (typeof callback === "function") callback.apply(undefined, args);
  });
};
globalThis.clearTimeout = function (id) { host.__lxClearTimer(id); };
globalThis.clearInterval = function (id) { host.__lxClearTimer(id); };

// ---- lx.request：回调式，resp.body 自动 JSON 解析，resp.raw 为原始字节 ----
function __lxRequest(url, options, callback) {
  if (typeof options === "function") { callback = options; options = {}; }
  options = options || {};
  const headers = {};
  const rawHeaders = options.headers || {};
  for (const key of Object.keys(rawHeaders)) headers[key] = __lxStr(rawHeaders[key]);
  let body = options.body;
  if (options.form && typeof options.form === "object") {
    body = new URLSearchParams(options.form).toString();
    if (!headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/x-www-form-urlencoded";
    }
  } else if (body !== undefined && body !== null && typeof body === "object" &&
      !(body instanceof Uint8Array)) {
    body = JSON.stringify(body);
    if (!headers["Content-Type"] && !headers["content-type"]) {
      headers["Content-Type"] = "application/json";
    }
  }
  let cancelled = false;
  host.__lxFetch({
    method: __lxStr(options.method || "GET").toUpperCase(),
    url: __lxStr(url),
    headers: headers,
    body: body === undefined || body === null ? null : __lxBytes(body),
    timeoutMs: Math.min(Math.max(Number(options.timeout) || 15000, 1000), 30000),
  }, function (result) {
    if (cancelled || typeof callback !== "function") return;
    if (result.error) { callback(new Error(result.error), null, null); return; }
    const text = host.utf8Decode(result.body);
    let parsed = text;
    try { parsed = JSON.parse(text); } catch (e) { /* 非 JSON 保持文本 */ }
    const resp = {
      statusCode: result.status,
      statusMessage: result.statusMessage || "",
      headers: result.headers || {},
      body: parsed,
      raw: new LxBuffer(result.body),
    };
    callback(null, resp, parsed);
  });
  return function () { cancelled = true; };
}
// 部分新脚本用 fetch，顺手提供最小实现。
if (typeof globalThis.fetch === "undefined") {
  globalThis.fetch = function (url, options) {
    return new Promise(function (resolve, reject) {
      __lxRequest(url, options || {}, function (error, resp) {
        if (error) { reject(error); return; }
        resolve({
          ok: resp.statusCode >= 200 && resp.statusCode < 300,
          status: resp.statusCode,
          headers: {get: function (name) {
            return resp.headers[__lxStr(name).toLowerCase()] || null;
          }},
          text: function () { return Promise.resolve(host.utf8Decode(resp.raw)); },
          json: function () {
            return Promise.resolve(typeof resp.body === "object" ? resp.body
              : JSON.parse(host.utf8Decode(resp.raw)));
          },
        });
      });
    });
  };
}

// ---- lx 全局与事件 ----
const __lxState = {handler: null, inited: null, updateAlert: null, initWaiters: []};
globalThis.lx = {
  EVENT_NAMES: {request: "request", inited: "inited", updateAlert: "updateAlert"},
  request: __lxRequest,
  send: function (eventName, data) {
    if (eventName === "inited") {
      __lxState.inited = data || {};
      const waiters = __lxState.initWaiters.splice(0);
      for (const resolve of waiters) resolve(__lxState.inited);
    } else if (eventName === "updateAlert") {
      __lxState.updateAlert = data || null;
    }
  },
  on: function (eventName, handler) {
    if (eventName === "request") __lxState.handler = handler;
  },
  utils: {
    crypto: {
      md5: function (data) { return host.__lxMd5(__lxBytes(data)); },
      randomBytes: function (size) { return new LxBuffer(host.__lxRandomBytes(Number(size) || 0)); },
      aesEncrypt: function (data, mode, key, iv) {
        return new LxBuffer(host.__lxAesEncrypt(
          __lxBytes(data), __lxStr(mode), __lxBytes(key),
          iv === undefined || iv === null ? new Uint8Array(0) : __lxBytes(iv)));
      },
      rsaEncrypt: function (data, key) {
        return new LxBuffer(host.__lxRsaEncrypt(__lxBytes(data), __lxStr(key)));
      },
    },
    buffer: {
      from: function (data, encoding) { return LxBuffer.from(data, encoding); },
      bufToString: function (buf, encoding) { return __lxBufToString(buf, encoding); },
    },
  },
  version: "2.0.0",
  env: "mobile",
  currentScriptInfo: host.__lxScriptInfo,
};
globalThis.__lxExports = {
  __lxInit: function () {
    if (__lxState.inited) {
      return {inited: __lxState.inited, updateAlert: __lxState.updateAlert};
    }
    return new Promise(function (resolve) {
      __lxState.initWaiters.push(function (inited) {
        resolve({inited: inited, updateAlert: __lxState.updateAlert});
      });
    });
  },
  __lxRequest: function (source, action, info) {
    if (typeof __lxState.handler !== "function") {
      throw new Error("音源脚本未注册 request 处理器");
    }
    return __lxState.handler({source: source, action: action, info: info});
  },
};
