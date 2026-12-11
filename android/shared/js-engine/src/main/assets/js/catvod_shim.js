// 糖果 JS 爬虫引擎 catvod 兼容层（Rhino 宿主注入面）。
//
// 本文件由 JsSpiderEngine 在每个爬虫实例的全局作用域里先行求值，
// 再求值变换后的爬虫脚本。Java 侧只注入一个 __host 对象（见 JsHost），
// 全部原语走字符串/hex 传递，避免 Rhino Java 数组互操作的坑：
//   __host.http(method,url,headersJson,body,hasBody,timeoutMs,follow)
//     -> JSON 字符串 {code,url,headers,setCookie,content,contentBase64,error}
//   __host.localGet/localSet、log、sleep
//   __host.digestHex/hmacHex/cipherHex/randomHex 与 hex<->utf8/base64/latin1 转换
//
// 同步模型：Rhino 无事件循环，req 是同步阻塞的；爬虫的 async/await 已被
// JsTransform 降级去掉，线性代码直接拿到结果。setTimeout 只进队列，
// 仅当入口返回 Promise（pending）时引擎才 pump 定时器+微任务等它落定；
// fire-and-forget 的长定时器不会被执行（见 JsSpiderEngine 注释）。
//
// 语法约束：Rhino 1.7.15 不支持 class/async/await/?. /??，本文件只用
// ES5 + 少量已确认支持的 ES6（let/const、Map/Set、Promise、Object.assign）。

var __catvodExports = {};

function __cvStr(value) {
  return value === undefined || value === null ? "" : String(value);
}
function __cvObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
function __cvIsHex(text) {
  return typeof text === "string" && text.length > 0 && text.length % 2 === 0 &&
    /^[0-9a-fA-F]+$/.test(text);
}
function __cvPadHex(hex) {
  return hex.length % 2 === 1 ? "0" + hex : hex;
}
// 任意字节载体 -> hex：WordArray(_hex)、Uint8Array、ArrayBuffer、
// 数字数组、字符串（按 UTF-8）。
function __cvHexOf(value) {
  if (value === undefined || value === null) return "";
  if (typeof value === "object" && typeof value._hex === "string") {
    return value._hex;
  }
  if (typeof Uint8Array !== "undefined" && value instanceof Uint8Array) {
    var out = "";
    for (var i = 0; i < value.length; i++) {
      var h = value[i].toString(16);
      out += h.length === 1 ? "0" + h : h;
    }
    return out;
  }
  if (typeof ArrayBuffer !== "undefined" && value instanceof ArrayBuffer) {
    return __cvHexOf(new Uint8Array(value));
  }
  if (Array.isArray(value)) {
    var hex = "";
    for (var j = 0; j < value.length; j++) {
      var b = Number(value[j]) & 0xff;
      var s = b.toString(16);
      hex += s.length === 1 ? "0" + s : s;
    }
    return hex;
  }
  return __host.utf8ToHex(__cvStr(value));
}
function __cvBytesOfHex(hex) {
  var clean = __cvPadHex(__cvStr(hex).toLowerCase());
  var bytes = new Uint8Array(clean.length / 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(clean.substr(i * 2, 2), 16);
  }
  return bytes;
}

// ---- Web 标准面补齐（Rhino 缺失部分）----
if (typeof globalThis === "undefined") {
  var globalThis = this;
}
if (typeof console === "undefined" || !console.log) {
  var __cvWrite = function (level) {
    return function () {
      var parts = [];
      for (var i = 0; i < arguments.length; i++) {
        var v = arguments[i];
        if (typeof v === "string") parts.push(v);
        else {
          try { parts.push(JSON.stringify(v)); }
          catch (e) { parts.push(String(v)); }
        }
      }
      __host.log(level, parts.join(" "));
    };
  };
  globalThis.console = {
    log: __cvWrite("info"), info: __cvWrite("info"),
    warn: __cvWrite("warn"), error: __cvWrite("error"),
    debug: __cvWrite("debug")
  };
}
if (typeof atob === "undefined") {
  globalThis.atob = function (text) {
    return __host.hexToLatin1(__host.base64ToHex(__cvStr(text)));
  };
  globalThis.btoa = function (text) {
    return __host.hexToBase64(__host.latin1ToHex(__cvStr(text)));
  };
}
if (typeof TextEncoder === "undefined") {
  globalThis.TextEncoder = function () {};
  globalThis.TextEncoder.prototype.encode = function (text) {
    return __cvBytesOfHex(__host.utf8ToHex(__cvStr(text)));
  };
}
if (typeof TextDecoder === "undefined") {
  globalThis.TextDecoder = function (label) {
    this.encoding = __cvStr(label || "utf-8").toLowerCase();
  };
  globalThis.TextDecoder.prototype.decode = function (data) {
    var hex = data === undefined ? "" : __cvHexOf(data);
    return __host.hexToString(hex, this.encoding);
  };
}
if (typeof structuredClone === "undefined") {
  globalThis.structuredClone = function (value) {
    return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
  };
}
if (typeof URLSearchParams === "undefined") {
  globalThis.URLSearchParams = function (init) {
    this._pairs = [];
    if (typeof init === "string") {
      var text = init.charAt(0) === "?" ? init.slice(1) : init;
      var parts = text ? text.split("&") : [];
      for (var i = 0; i < parts.length; i++) {
        if (!parts[i]) continue;
        var at = parts[i].indexOf("=");
        var k = at < 0 ? parts[i] : parts[i].slice(0, at);
        var v = at < 0 ? "" : parts[i].slice(at + 1);
        this._pairs.push([decodeURIComponent(k.replace(/\+/g, " ")),
          decodeURIComponent(v.replace(/\+/g, " "))]);
      }
    } else if (__cvObj(init)) {
      for (var key in init) {
        if (Object.prototype.hasOwnProperty.call(init, key)) {
          this._pairs.push([key, __cvStr(init[key])]);
        }
      }
    }
  };
  globalThis.URLSearchParams.prototype.get = function (name) {
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === name) return this._pairs[i][1];
    }
    return null;
  };
  globalThis.URLSearchParams.prototype.has = function (name) {
    return this.get(name) !== null;
  };
  globalThis.URLSearchParams.prototype.set = function (name, value) {
    this.delete(name);
    this._pairs.push([name, __cvStr(value)]);
  };
  globalThis.URLSearchParams.prototype.append = function (name, value) {
    this._pairs.push([name, __cvStr(value)]);
  };
  globalThis.URLSearchParams.prototype.delete = function (name) {
    this._pairs = this._pairs.filter(function (p) { return p[0] !== name; });
  };
  globalThis.URLSearchParams.prototype.toString = function () {
    return this._pairs.map(function (p) {
      return encodeURIComponent(p[0]) + "=" + encodeURIComponent(p[1]);
    }).join("&");
  };
}
if (typeof URL === "undefined") {
  globalThis.URL = function (url, base) {
    var text = __cvStr(url);
    if (base && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(text)) {
      var b = new globalThis.URL(base);
      if (text.indexOf("//") === 0) text = b.protocol + text;
      else if (text.charAt(0) === "/") text = b.origin + text;
      else text = b.origin + b.pathname.replace(/[^/]*$/, "") + text;
    }
    var m = text.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/);
    if (!m) throw new Error("Invalid URL: " + text);
    this.protocol = m[1].toLowerCase();
    this.host = m[2];
    var colon = this.host.lastIndexOf(":");
    this.hostname = colon > 0 ? this.host.slice(0, colon) : this.host;
    this.port = colon > 0 ? this.host.slice(colon + 1) : "";
    this.pathname = m[3] || "/";
    this.search = m[4] || "";
    this.hash = m[5] || "";
    this.origin = this.protocol + "//" + this.host;
    this.href = text;
    this.searchParams = new globalThis.URLSearchParams(this.search);
  };
  globalThis.URL.prototype.toString = function () { return this.href; };
}
if (typeof crypto === "undefined" || !crypto.getRandomValues) {
  globalThis.crypto = {
    getRandomValues: function (array) {
      var bytes = __cvBytesOfHex(__host.randomHex(array.byteLength));
      new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(bytes);
      return array;
    },
    randomUUID: function () {
      var hex = __host.randomHex(16);
      var chars = hex.split("");
      chars[12] = "4";
      chars[16] = "89ab".charAt(parseInt(chars[16], 16) & 0x3);
      hex = chars.join("");
      return hex.slice(0, 8) + "-" + hex.slice(8, 12) + "-" + hex.slice(12, 16) +
        "-" + hex.slice(16, 20) + "-" + hex.slice(20);
    }
  };
}

// ---- 定时器：只进队列，引擎在入口 Promise pending 时 pump ----
// 同步上限：pump 总等待由引擎封顶（30s）；setInterval 最小 10ms，
// pump 轮次封顶防死循环。入口直接返回值的爬虫，其 setTimeout
// 回调不会被执行——这是同步模型的明确局限，不静默假装异步。
var __cvTimers = [];
var __cvTimerSeq = 0;
function __cvAddTimer(callback, delay, args, interval) {
  var id = ++__cvTimerSeq;
  var wait = Math.max(interval ? 10 : 0, Number(delay) || 0);
  __cvTimers.push({
    id: id, due: Date.now() + wait, callback: callback,
    args: args, interval: interval ? wait : 0
  });
  return id;
}
function setTimeout(callback, delay) {
  var args = Array.prototype.slice.call(arguments, 2);
  return __cvAddTimer(callback, delay, args, false);
}
function setInterval(callback, delay) {
  var args = Array.prototype.slice.call(arguments, 2);
  return __cvAddTimer(callback, delay, args, true);
}
function clearTimeout(id) {
  __cvTimers = __cvTimers.filter(function (t) { return t.id !== id; });
}
var clearInterval = clearTimeout;
globalThis.setTimeout = setTimeout;
globalThis.setInterval = setInterval;
globalThis.clearTimeout = clearTimeout;
globalThis.clearInterval = clearInterval;
// 引擎调用：跑到期定时器；没有到期的就睡到下一个到期（不超过
// maxWaitMs）。返回剩余定时器个数。
function __catvodPumpTimers(maxWaitMs) {
  var budget = Math.max(0, Number(maxWaitMs) || 0);
  var rounds = 0;
  while (__cvTimers.length > 0 && rounds < 1000) {
    rounds++;
    var now = Date.now();
    var due = [];
    var nextDue = Infinity;
    for (var i = 0; i < __cvTimers.length; i++) {
      if (__cvTimers[i].due <= now) due.push(__cvTimers[i]);
      else if (__cvTimers[i].due < nextDue) nextDue = __cvTimers[i].due;
    }
    if (due.length === 0) {
      var wait = nextDue - now;
      if (wait > budget) break;
      __host.sleep(wait);
      budget -= wait;
      continue;
    }
    for (var j = 0; j < due.length; j++) {
      var timer = due[j];
      if (timer.interval > 0) timer.due = Date.now() + timer.interval;
      else clearTimeout(timer.id);
      if (typeof timer.callback === "function") {
        timer.callback.apply(null, timer.args);
      }
    }
    // 只跑一轮到期回调就回引擎，让它先查 Promise 是否落定。
    break;
  }
  return __cvTimers.length;
}

// Promise 同步降级：await 已被去掉，await Promise.all([...]) 变成直接
// 取值——输入全是非 thenable 时同步返回数组/值，线性代码才能跑通。
// 输入含真 Promise 时回落原生实现（结果仍是 Promise，引擎 pump 等待）。
// 代价：Promise.all(...).then(...) 这种不 await 的链式写法会拿到数组
// 而非 Promise——降级局限，注释在此。
if (typeof Promise !== "undefined" && Promise.all) {
  var __cvNativeAll = Promise.all;
  var __cvNativeRace = Promise.race;
  var __cvNativeAllSettled = Promise.allSettled;
  var __cvIsThenable = function (v) {
    return v !== null && (typeof v === "object" || typeof v === "function") &&
      typeof v.then === "function";
  };
  Promise.all = function (items) {
    var list = Array.prototype.slice.call(items || []);
    for (var i = 0; i < list.length; i++) {
      if (__cvIsThenable(list[i])) return __cvNativeAll.call(Promise, list);
    }
    return list;
  };
  Promise.race = function (items) {
    var list = Array.prototype.slice.call(items || []);
    for (var i = 0; i < list.length; i++) {
      if (__cvIsThenable(list[i])) return __cvNativeRace.call(Promise, list);
    }
    return list[0];
  };
  if (__cvNativeAllSettled) {
    Promise.allSettled = function (items) {
      var list = Array.prototype.slice.call(items || []);
      for (var i = 0; i < list.length; i++) {
        if (__cvIsThenable(list[i])) {
          return __cvNativeAllSettled.call(Promise, list);
        }
      }
      return list.map(function (v) { return {status: "fulfilled", value: v}; });
    };
  }
}

// ---- local：内存版（进程内，JsHost 静态表，按脚本路径分命名空间）----
function __cvMakeLocal() {
  return {
    get: function (key) {
      var raw = __host.localGet(__cvStr(key));
      if (raw === null || raw === undefined) return null;
      try { return JSON.parse(raw); } catch (e) { return raw; }
    },
    set: function (key, value) {
      __host.localSet(__cvStr(key),
        JSON.stringify(value === undefined ? null : value));
    },
    delete: function (key) { __host.localSet(__cvStr(key), null); },
    remove: function (key) { __host.localSet(__cvStr(key), null); }
  };
}

// ---- CryptoJS 高频面（assets://js/lib/crypto-js.js 的等价全局）----
// WordArray 内部只存 hex；words/sigBytes 按 CryptoJS 形态给出，
// 脚本读 .words/.sigBytes、调 clone/concat/toString(enc) 都成立。
// 未覆盖：RC4、Rabbit、SHA3、enc.Utf16、format.OpenSSL 之外的
// CipherParams 序列化细节——用到会明确抛错或返回 undefined，不假装。
function __cvWordArray(hex) {
  var clean = __cvPadHex(__cvStr(hex).toLowerCase());
  var words = [];
  for (var i = 0; i < clean.length; i += 8) {
    var chunk = clean.substr(i, 8);
    while (chunk.length < 8) chunk += "0";
    var word = parseInt(chunk, 16);
    words.push(word > 0x7fffffff ? word - 0x100000000 : word);
  }
  return {
    _hex: clean,
    words: words,
    sigBytes: clean.length / 2,
    toString: function (encoder) {
      if (encoder && encoder.stringify) return encoder.stringify(this);
      return clean;
    },
    clone: function () { return __cvWordArray(clean); },
    concat: function (other) {
      return __cvWordArray(clean + __cvHexOf(other));
    }
  };
}
var __cvEnc = {
  Utf8: {
    parse: function (text) {
      return __cvWordArray(__host.utf8ToHex(__cvStr(text)));
    },
    stringify: function (word) { return __host.hexToUtf8(__cvHexOf(word)); }
  },
  Hex: {
    parse: function (text) { return __cvWordArray(__cvStr(text)); },
    stringify: function (word) { return __cvHexOf(word); }
  },
  Base64: {
    parse: function (text) {
      return __cvWordArray(__host.base64ToHex(__cvStr(text)));
    },
    stringify: function (word) { return __host.hexToBase64(__cvHexOf(word)); }
  },
  Base64url: {
    parse: function (text) {
      var b64 = __cvStr(text).replace(/-/g, "+").replace(/_/g, "/");
      while (b64.length % 4) b64 += "=";
      return __cvWordArray(__host.base64ToHex(b64));
    },
    stringify: function (word) {
      return __host.hexToBase64(__cvHexOf(word))
        .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    }
  },
  Latin1: {
    parse: function (text) {
      return __cvWordArray(__host.latin1ToHex(__cvStr(text)));
    },
    stringify: function (word) { return __host.hexToLatin1(__cvHexOf(word)); }
  }
};
function __cvDigest(algo, value) {
  return __cvWordArray(__host.digestHex(algo, __cvHexOf(value)));
}
function __cvHmac(algo, message, key) {
  return __cvWordArray(
    __host.hmacHex(algo, __cvHexOf(message), __cvHexOf(key)));
}
// key/iv 规整：WordArray/字节数组取原字节；字符串若是合法 hex 且
// 长度命中期望字节数按 hex 解，否则按 UTF-8（catvod aesX 同规则）。
function __cvKeyHex(value, lengths) {
  if (value !== null && typeof value === "object") return __cvHexOf(value);
  var text = __cvStr(value);
  if (__cvIsHex(text) && lengths.indexOf(text.length / 2) >= 0) {
    return text.toLowerCase();
  }
  return __host.utf8ToHex(text);
}
function __cvCipherHex(encrypt, algo, mode, padName, dataHex, keyHex, ivHex) {
  // ZeroPadding/NoPadding 在 JS 侧补齐后走 NoPadding；Pkcs7 交给
  // javax.crypto 的 PKCS5Padding（块长 8/16 时与 PKCS7 等价）。
  var data = dataHex;
  var blockBytes = algo === "AES" ? 16 : 8;
  var transformationPad = "PKCS5Padding";
  if (padName === "NoPadding" || padName === "ZeroPadding" ||
      mode === "CFB" || mode === "OFB" || mode === "CTR" || mode === "GCM") {
    transformationPad = "NoPadding";
  }
  if (encrypt && padName === "ZeroPadding") {
    var rem = (data.length / 2) % blockBytes;
    if (rem !== 0) {
      var zeros = "";
      for (var i = 0; i < (blockBytes - rem) * 2; i++) zeros += "0";
      data += zeros;
    }
  }
  var result = __host.cipherHex(encrypt, algo, mode, transformationPad,
    data, keyHex, ivHex || "");
  if (!encrypt && padName === "ZeroPadding") {
    result = result.replace(/(00)+$/, "");
  }
  return result;
}
function __cvEvpBytesToKey(passwordHex, saltHex, keyBytes, ivBytes) {
  // OpenSSL EVP_BytesToKey（MD5、无迭代），CryptoJS 口令模式同款。
  var derived = "";
  var prev = "";
  while (derived.length < (keyBytes + ivBytes) * 2) {
    prev = __host.digestHex("MD5", prev + passwordHex + saltHex);
    derived += prev;
  }
  return {
    key: derived.slice(0, keyBytes * 2),
    iv: derived.slice(keyBytes * 2, (keyBytes + ivBytes) * 2)
  };
}
function __cvBlockCrypt(encrypt, algo, message, key, cfg) {
  var options = __cvObj(cfg) ? cfg : {};
  var mode = __cvStr(options.mode && options.mode._name || "CBC").toUpperCase();
  var padName = __cvStr(options.padding && options.padding._name || "Pkcs7");
  var keyLengths = algo === "AES" ? [16, 24, 32]
    : algo === "DESede" ? [24] : [8];
  var dataHex = __cvHexOf(message);
  var ivHex = options.iv !== undefined && options.iv !== null
    ? __cvKeyHex(options.iv, [8, 12, 16]) : "";
  var saltHex = "";
  var keyHex;
  if (typeof key === "string" && !ivHex) {
    // 口令模式：Salted__ + 8 字节盐，EVP_BytesToKey 派生 key+iv。
    var blockBytes = algo === "AES" ? 16 : 8;
    var keyBytes = algo === "AES" ? 32 : algo === "DESede" ? 24 : 8;
    if (encrypt) {
      saltHex = __host.randomHex(8);
    } else {
      if (__host.hexToUtf8(dataHex.slice(0, 16)) !== "Salted__") {
        throw new Error("CryptoJS 口令解密缺少 Salted__ 头");
      }
      saltHex = dataHex.slice(16, 32);
      dataHex = dataHex.slice(32);
    }
    var derived = __cvEvpBytesToKey(
      __host.utf8ToHex(key), saltHex, keyBytes, blockBytes);
    keyHex = derived.key;
    ivHex = derived.iv;
    var raw = __cvCipherHex(encrypt, algo, mode, padName,
      dataHex, keyHex, ivHex);
    if (!encrypt) return __cvWordArray(raw);
    var packed = __host.utf8ToHex("Salted__") + saltHex + raw;
    return __cvCipherParams(raw, keyHex, ivHex, saltHex, packed);
  }
  keyHex = __cvKeyHex(key, keyLengths);
  var result = __cvCipherHex(encrypt, algo, mode, padName,
    dataHex, keyHex, ivHex);
  if (!encrypt) return __cvWordArray(result);
  return __cvCipherParams(result, keyHex, ivHex, "", result);
}
function __cvCipherParams(cipherHex, keyHex, ivHex, saltHex, packedHex) {
  return {
    ciphertext: __cvWordArray(cipherHex),
    key: __cvWordArray(keyHex),
    iv: ivHex ? __cvWordArray(ivHex) : undefined,
    salt: saltHex ? __cvWordArray(saltHex) : undefined,
    toString: function (encoder) {
      if (encoder && encoder.stringify) {
        return encoder.stringify(__cvWordArray(packedHex));
      }
      return __host.hexToBase64(packedHex);
    }
  };
}
function __cvBlockCipher(algo) {
  return {
    encrypt: function (message, key, cfg) {
      return __cvBlockCrypt(true, algo, message, key, cfg);
    },
    decrypt: function (message, key, cfg) {
      var data = message;
      if (typeof message === "string") {
        data = __cvWordArray(__host.base64ToHex(message));
      } else if (__cvObj(message) && message.ciphertext) {
        // CipherParams：口令模式要带 Salted__ 头，优先用 toString 还原。
        var packed = __cvStr(message.toString());
        data = __cvWordArray(__host.base64ToHex(packed));
      }
      return __cvBlockCrypt(false, algo, data, key, cfg);
    }
  };
}
var CryptoJS = {
  enc: __cvEnc,
  lib: {
    WordArray: {
      create: function (words, sigBytes) {
        if (Array.isArray(words)) {
          var hex = "";
          for (var i = 0; i < words.length; i++) {
            var h = (words[i] >>> 0).toString(16);
            while (h.length < 8) h = "0" + h;
            hex += h;
          }
          if (typeof sigBytes === "number") hex = hex.slice(0, sigBytes * 2);
          return __cvWordArray(hex);
        }
        return __cvWordArray(__cvHexOf(words));
      },
      random: function (bytes) {
        return __cvWordArray(__host.randomHex(Number(bytes) || 16));
      }
    }
  },
  mode: {
    CBC: {_name: "CBC"}, ECB: {_name: "ECB"}, CFB: {_name: "CFB"},
    OFB: {_name: "OFB"}, CTR: {_name: "CTR"}
  },
  pad: {
    Pkcs7: {_name: "Pkcs7"}, ZeroPadding: {_name: "ZeroPadding"},
    NoPadding: {_name: "NoPadding"}
  },
  MD5: function (v) { return __cvDigest("MD5", v); },
  SHA1: function (v) { return __cvDigest("SHA-1", v); },
  SHA224: function (v) { return __cvDigest("SHA-224", v); },
  SHA256: function (v) { return __cvDigest("SHA-256", v); },
  SHA384: function (v) { return __cvDigest("SHA-384", v); },
  SHA512: function (v) { return __cvDigest("SHA-512", v); },
  HmacMD5: function (m, k) { return __cvHmac("MD5", m, k); },
  HmacSHA1: function (m, k) { return __cvHmac("SHA-1", m, k); },
  HmacSHA256: function (m, k) { return __cvHmac("SHA-256", m, k); },
  HmacSHA512: function (m, k) { return __cvHmac("SHA-512", m, k); },
  PBKDF2: function (password, salt, cfg) {
    var options = __cvObj(cfg) ? cfg : {};
    var keyBytes = (Number(options.keySize) || 4) * 4;
    var iterations = Math.max(1, Number(options.iterations) || 1);
    var algo = "SHA-1";
    if (options.hasher === CryptoJS.algo.SHA256) algo = "SHA-256";
    else if (options.hasher === CryptoJS.algo.SHA512) algo = "SHA-512";
    else if (options.hasher === CryptoJS.algo.MD5) algo = "MD5";
    var passHex = __cvHexOf(password);
    var saltHex = __cvHexOf(salt);
    var derived = "";
    var block = 1;
    while (derived.length < keyBytes * 2) {
      var indexHex = ("00000000" + block.toString(16)).slice(-8);
      var u = __host.hmacHex(algo, saltHex + indexHex, passHex);
      var t = u;
      for (var i = 1; i < iterations; i++) {
        u = __host.hmacHex(algo, u, passHex);
        var xored = "";
        for (var j = 0; j < t.length; j += 2) {
          var byte = parseInt(t.substr(j, 2), 16) ^
            parseInt(u.substr(j, 2), 16);
          var s = byte.toString(16);
          xored += s.length === 1 ? "0" + s : s;
        }
        t = xored;
      }
      derived += t;
      block++;
    }
    return __cvWordArray(derived.slice(0, keyBytes * 2));
  },
  AES: __cvBlockCipher("AES"),
  DES: __cvBlockCipher("DES"),
  TripleDES: __cvBlockCipher("DESede")
};
CryptoJS.algo = {
  MD5: CryptoJS.MD5, SHA1: CryptoJS.SHA1, SHA256: CryptoJS.SHA256,
  SHA512: CryptoJS.SHA512, HMAC: null
};
globalThis.CryptoJS = CryptoJS;

// ---- catvod 工具导出（import {md5X,...} from "catvod"）----
function md5X(text) { return __host.digestHex("MD5", __host.utf8ToHex(__cvStr(text))); }
function sha256X(text) {
  return __host.digestHex("SHA-256", __host.utf8ToHex(__cvStr(text)));
}
function randomX(length) {
  var size = Math.max(1, Math.min(1024, Number(length) || 16));
  return __host.randomHex(Math.ceil(size / 2)).slice(0, size);
}
function aesX(mode, encrypt, input, inBase64, key, iv, outBase64) {
  var name = __cvStr(mode).toUpperCase();
  var keyHex = __cvKeyHex(key, [16, 24, 32]);
  var dataHex;
  if (input !== null && typeof input === "object") dataHex = __cvHexOf(input);
  else if (inBase64) dataHex = __host.base64ToHex(__cvStr(input));
  else if (!encrypt && __cvIsHex(__cvStr(input))) {
    dataHex = __cvStr(input).toLowerCase();
  } else dataHex = __host.utf8ToHex(__cvStr(input));
  var result;
  if (name.indexOf("GCM") >= 0) {
    result = __host.cipherHex(!!encrypt, "AES", "GCM", "NoPadding",
      dataHex, keyHex, __cvKeyHex(iv, [12, 16]));
  } else if (name.indexOf("CBC") >= 0) {
    result = __cvCipherHex(!!encrypt, "AES", "CBC", "Pkcs7",
      dataHex, keyHex, __cvKeyHex(iv, [16]));
  } else if (name.indexOf("ECB") >= 0) {
    result = __cvCipherHex(!!encrypt, "AES", "ECB", "Pkcs7",
      dataHex, keyHex, "");
  } else {
    throw new Error("aesX 暂不支持模式 " + mode);
  }
  return outBase64 ? __host.hexToBase64(result) : result;
}
function page(list, pg, size) {
  var items = Array.isArray(list) ? list : [];
  var pageSize = Math.max(1, Number(size) || 20);
  var current = Math.max(1, parseInt(pg, 10) || 1);
  var pageCount = Math.max(1, Math.ceil(items.length / pageSize));
  return {
    list: items.slice((current - 1) * pageSize, current * pageSize),
    page: current, pagecount: pageCount, limit: pageSize,
    total: items.length
  };
}
function link(name, extra) {
  var out = {vod_id: __cvStr(name), vod_name: __cvStr(name)};
  if (__cvObj(extra)) {
    for (var key in extra) {
      if (Object.prototype.hasOwnProperty.call(extra, key)) out[key] = extra[key];
    }
  }
  return out;
}
function htmlQuery() {
  // 本引擎未带 HTML 解析器（无 jsoup 依赖）；明确抛错，不静默返回空。
  throw new Error("JS 引擎暂不支持 htmlQuery（无 HTML 解析器）");
}

// ---- net：同步 req（OkHttp），cookie jar 存 local ----
var __cvUserAgent =
  "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) " +
  "Chrome/120.0 Mobile Safari/537.36";
function __cvCookieJar(local) {
  function load() {
    var saved = local.get("__cookies");
    return __cvObj(saved) ? saved : {};
  }
  function hostname(url) {
    var m = __cvStr(url).match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^/?#:]+)/);
    return m ? m[1].toLowerCase() : "";
  }
  return {
    header: function (url) {
      var owned = load()[hostname(url)];
      if (!__cvObj(owned)) return "";
      var pairs = [];
      for (var name in owned) {
        if (Object.prototype.hasOwnProperty.call(owned, name)) {
          pairs.push(name + "=" + owned[name]);
        }
      }
      return pairs.join("; ");
    },
    store: function (url, setCookieValues) {
      var host = hostname(url);
      if (!host || !setCookieValues || !setCookieValues.length) return;
      var all = load();
      var owned = __cvObj(all[host]) ? all[host] : {};
      for (var i = 0; i < setCookieValues.length; i++) {
        var line = __cvStr(setCookieValues[i]);
        var pair = line.split(";")[0];
        var at = pair.indexOf("=");
        if (at <= 0) continue;
        var name = pair.slice(0, at).replace(/^\s+|\s+$/g, "");
        var value = pair.slice(at + 1).replace(/^\s+|\s+$/g, "");
        if (/max-age=0/i.test(line) || value === "") delete owned[name];
        else owned[name] = value;
      }
      all[host] = owned;
      local.set("__cookies", all);
    },
    get: function (url) { return this.header(url); },
    set: function (url, cookie) { this.store(url, [cookie]); }
  };
}
function __cvFormEncode(data) {
  var pairs = [];
  for (var key in data || {}) {
    if (!Object.prototype.hasOwnProperty.call(data, key)) continue;
    var value = data[key];
    if (value === null || value === undefined) continue;
    var items = Array.isArray(value) ? value : [value];
    for (var i = 0; i < items.length; i++) {
      if (items[i] === null || items[i] === undefined) continue;
      pairs.push(encodeURIComponent(key) + "=" +
        encodeURIComponent(__cvStr(items[i])));
    }
  }
  return pairs.join("&");
}

// ---- WebSocket（net.ws 单次 / net.connect 持续，与 Go/Python 同口径）----
// 宿主 __host.wsConnect/wsSend/wsClose/wsPoll：事件排队，引擎泵
// __catvodPumpWs 投递；无入口调用在跑时排队，下次调用泵出。
var __cvWsSockets = {};
function __cvWsInitial(value) {
  if (value === undefined || value === null) return [];
  var items = Array.isArray(value) ? value : [value];
  return items.map(function (item) {
    if (typeof item === "string") return {text: item};
    if (typeof Uint8Array !== "undefined" && item instanceof Uint8Array ||
        typeof ArrayBuffer !== "undefined" && item instanceof ArrayBuffer) {
      return {base64: __host.hexToBase64(__cvHexOf(item))};
    }
    return {text: JSON.stringify(item)};
  });
}
function __cvWsOptions(url, options, jar) {
  var opts = __cvObj(options) ? options : {};
  var target = __cvStr(url);
  var params = __cvObj(opts.params) ? opts.params
    : (__cvObj(opts.query) ? opts.query : null);
  if (params) {
    var query = __cvFormEncode(params);
    if (query) target += (target.indexOf("?") >= 0 ? "&" : "?") + query;
  }
  var headers = {};
  var given = __cvObj(opts.headers || opts.header)
    ? (opts.headers || opts.header) : {};
  for (var key in given) {
    if (Object.prototype.hasOwnProperty.call(given, key)) {
      headers[key] = __cvStr(given[key]);
    }
  }
  function hasHeader(name) {
    for (var k in headers) {
      if (Object.prototype.hasOwnProperty.call(headers, k) &&
          k.toLowerCase() === name) return true;
    }
    return false;
  }
  if (!hasHeader("user-agent")) headers["User-Agent"] = __cvUserAgent;
  var cookie = jar.header(target.replace(/^ws/, "http"));
  if (cookie && !hasHeader("cookie")) headers["Cookie"] = cookie;
  var heartbeatMs = 0;
  var heartbeatMessage = __cvStr(opts.pingMessage || "");
  var heartbeat = opts.heartbeat !== undefined ? opts.heartbeat
    : opts.pingInterval;
  if (typeof heartbeat === "number") heartbeatMs = heartbeat;
  else if (__cvObj(heartbeat)) {
    heartbeatMs = Number(heartbeat.interval || heartbeat.ms) || 0;
    heartbeatMessage = __cvStr(heartbeat.message || heartbeat.data ||
      heartbeatMessage);
  } else if (heartbeat === false) heartbeatMs = -1;
  var reconnect = false;
  var reconnectDelayMs = 0;
  var reconnectMaxDelayMs = 0;
  var reconnectMaxAttempts = 0;
  if (opts.reconnect === true) {
    reconnect = true;
    reconnectDelayMs = Number(opts.reconnectDelayMs ||
      opts.reconnectDelay) || 0;
    reconnectMaxDelayMs = Number(opts.reconnectMaxDelayMs) || 0;
    reconnectMaxAttempts = Number(opts.reconnectMaxAttempts) || 0;
  }
  else if (__cvObj(opts.reconnect)) {
    reconnect = opts.reconnect.enabled !== false;
    reconnectDelayMs = Number(opts.reconnect.delay ||
      opts.reconnect.delayMs || opts.reconnect.interval) || 0;
    reconnectMaxDelayMs = Number(opts.reconnect.maxDelay ||
      opts.reconnect.maxDelayMs) || 0;
    reconnectMaxAttempts = Number(opts.reconnect.maxAttempts ||
      opts.reconnect.attempts) || 0;
  }
  var protocols = Array.isArray(opts.protocols)
    ? opts.protocols.map(function (v) { return __cvStr(v); })
    : (opts.protocol || opts.subprotocol
      ? [__cvStr(opts.protocol || opts.subprotocol)] : []);
  var initial = __cvWsInitial(opts.data !== undefined ? opts.data
    : opts.body !== undefined ? opts.body
    : opts.message !== undefined ? opts.message : opts.send);
  return {target: target, normalized: {
    headers: headers,
    timeoutMs: Number(opts.callTimeout || opts.timeout) || 0,
    heartbeatMs: heartbeatMs, heartbeatMessage: heartbeatMessage,
    reconnect: reconnect, reconnectDelayMs: reconnectDelayMs,
    reconnectMaxDelayMs: reconnectMaxDelayMs,
    reconnectMaxAttempts: reconnectMaxAttempts,
    protocols: protocols, initial: initial
  }};
}
function __cvWsConnect(url, options, jar, listener) {
  if (!__host.wsConnect) throw new Error("JS 引擎暂不支持 WebSocket");
  var prepared = __cvWsOptions(url, options, jar);
  var socket = {
    id: 0, readyState: 0, listener: listener,
    send: function (data) {
      if (typeof data === "string") return __host.wsSend(socket.id, data, "");
      if (typeof Uint8Array !== "undefined" && data instanceof Uint8Array ||
          typeof ArrayBuffer !== "undefined" && data instanceof ArrayBuffer) {
        return __host.wsSend(socket.id, "",
          __host.hexToBase64(__cvHexOf(data)));
      }
      return __host.wsSend(socket.id, JSON.stringify(data), "");
    },
    close: function () {
      socket.readyState = 3;
      delete __cvWsSockets[socket.id];
      __host.wsClose(socket.id);
    }
  };
  socket.cancel = socket.close;
  socket.id = __host.wsConnect(prepared.target,
    JSON.stringify(prepared.normalized));
  __cvWsSockets[socket.id] = socket;
  return socket;
}
function __cvWsCloseAll() {
  for (var id in __cvWsSockets) {
    if (Object.prototype.hasOwnProperty.call(__cvWsSockets, id)) {
      __cvWsSockets[id].close();
    }
  }
}
// 引擎泵：投递排队事件，返回仍活跃连接数。
function __catvodPumpWs() {
  if (!__host.wsPoll) return 0;
  var events = JSON.parse(__host.wsPoll() || "[]");
  for (var i = 0; i < events.length; i++) {
    var raw = events[i];
    var socket = __cvWsSockets[raw.id];
    if (!socket) continue;
    var event = {type: raw.type, code: raw.code, reason: raw.reason,
      error: raw.error, attempt: raw.attempt, delayMs: raw.delayMs};
    if (raw.type === "open") socket.readyState = 1;
    if (raw.type === "message") {
      event.content = raw.binary
        ? __cvBytesOfHex(__host.base64ToHex(__cvStr(raw.contentBase64)))
        : raw.content;
      event.data = event.content;
    }
    if (raw.type === "close") {
      socket.readyState = 3;
      delete __cvWsSockets[raw.id];
    }
    if (typeof socket.listener === "function") {
      socket.listener(socket, event);
    }
  }
  return __host.wsActive ? __host.wsActive() : 0;
}

function __cvMakeNet(local) {
  var jar = __cvCookieJar(local);
  var cache = {};
  var netSockets = [];
  var net = {
    getUserAgent: function () { return __cvUserAgent; },
    sleep: function (ms) {
      // 同步睡眠（上限 30s 在 __host 侧封顶）：await 已降级，
      // 线性代码直接阻塞等完再往下走。
      __host.sleep(Math.max(0, Number(ms) || 0));
    },
    getCookie: function (url) { return jar.get(url); },
    setCookie: function (url, cookie) { jar.set(url, cookie); },
    session: function () { return __cvMakeNet(local); },
    req: function (url, options) {
      var opts = __cvObj(options) ? options : {};
      var target = __cvStr(url);
      if (__cvObj(opts.params)) {
        var query = __cvFormEncode(opts.params);
        if (query) target += (target.indexOf("?") >= 0 ? "&" : "?") + query;
      }
      var headers = {};
      var given = __cvObj(opts.headers) ? opts.headers : {};
      for (var key in given) {
        if (Object.prototype.hasOwnProperty.call(given, key)) {
          headers[key] = __cvStr(given[key]);
        }
      }
      function hasHeader(name) {
        for (var k in headers) {
          if (Object.prototype.hasOwnProperty.call(headers, k) &&
              k.toLowerCase() === name) return true;
        }
        return false;
      }
      if (!hasHeader("user-agent")) headers["User-Agent"] = __cvUserAgent;
      var body = opts.body !== undefined ? opts.body : opts.data;
      var postType = __cvStr(opts.postType || "").toLowerCase();
      if (body !== undefined && body !== null && typeof body === "object" &&
          !(typeof Uint8Array !== "undefined" && body instanceof Uint8Array) &&
          !(typeof ArrayBuffer !== "undefined" && body instanceof ArrayBuffer)) {
        if (postType === "form") {
          body = __cvFormEncode(body);
          if (!hasHeader("content-type")) {
            headers["Content-Type"] = "application/x-www-form-urlencoded";
          }
        } else if (postType === "form-data") {
          var boundary = "----candy" + __host.randomHex(8);
          var packed = "";
          for (var field in body) {
            if (Object.prototype.hasOwnProperty.call(body, field)) {
              packed += "--" + boundary +
                "\r\nContent-Disposition: form-data; name=\"" + field +
                "\"\r\n\r\n" + __cvStr(body[field]) + "\r\n";
            }
          }
          body = packed + "--" + boundary + "--\r\n";
          if (!hasHeader("content-type")) {
            headers["Content-Type"] =
              "multipart/form-data; boundary=" + boundary;
          }
        } else {
          body = JSON.stringify(body);
          if (!hasHeader("content-type")) {
            headers["Content-Type"] = "application/json";
          }
        }
      }
      var ownedCookie = jar.header(target);
      if (ownedCookie && !hasHeader("cookie")) headers["Cookie"] = ownedCookie;
      var hasBody = body !== undefined && body !== null;
      var method = __cvStr(opts.method || (hasBody ? "POST" : "GET"))
        .toUpperCase();
      var bodyText = "";
      if (hasBody) {
        bodyText = typeof body === "string" ? body
          : (typeof Uint8Array !== "undefined" && body instanceof Uint8Array) ||
            (typeof ArrayBuffer !== "undefined" && body instanceof ArrayBuffer)
            ? __host.hexToLatin1(__cvHexOf(body)) : __cvStr(body);
      }
      var timeoutMs = Number(opts.callTimeout || opts.timeout) || 0;
      var raw = __host.http(method, target, JSON.stringify(headers),
        bodyText, hasBody, timeoutMs, opts.redirect !== false && opts.redirect !== 0);
      var response = JSON.parse(raw);
      var responseHeaders = __cvObj(response.headers) ? response.headers : {};
      jar.store(response.url || target, response.setCookie || []);
      var mode = Number(opts.buffer) || 0;
      var content;
      if (mode === 1) {
        var bytes = __cvBytesOfHex(
          __host.base64ToHex(__cvStr(response.contentBase64)));
        content = Array.prototype.slice.call(bytes).map(function (b) { return b > 127 ? b - 256 : b; });
      } else if (mode === 2) {
        content = __cvStr(response.contentBase64);
      } else if (mode === 3) {
        content = __cvBytesOfHex(
          __host.base64ToHex(__cvStr(response.contentBase64))).buffer;
      } else {
        var charset = __cvStr(opts.charset || "").toLowerCase();
        if (!charset) {
          var matched = __cvStr(responseHeaders["content-type"])
            .match(/charset=([\w-]+)/i);
          charset = matched ? matched[1].toLowerCase() : "";
        }
        content = charset && charset !== "utf-8" && charset !== "utf8"
          ? __host.hexToString(
              __host.base64ToHex(__cvStr(response.contentBase64)), charset)
          : __cvStr(response.content);
      }
      var code = Number(response.code) || 0;
      return {
        code: code,
        status: code,
        ok: code >= 200 && code < 300,
        headers: responseHeaders,
        content: content,
        data: content,
        body: content,
        text: content,
        url: __cvStr(response.url || target),
        contentType: __cvStr(responseHeaders["content-type"]),
        error: response.error ? __cvStr(response.error) : undefined
      };
    },
    json: function (url, options) {
      var response = net.req(url, options);
      if (response.error) throw new Error(response.error);
      if (response.code < 200 || response.code >= 300) {
        throw new Error("HTTP " + response.code);
      }
      return JSON.parse(typeof response.content === "string"
        ? response.content : __host.hexToUtf8(__cvHexOf(response.content)));
    },
    get: function (url, options) {
      var opts = __cvObj(options) ? options : {};
      if (!opts.method) opts.method = "GET";
      return net.req(url, opts);
    },
    post: function (url, data, options) {
      var opts = __cvObj(options) ? options : {};
      opts.method = "POST";
      if (data !== undefined) opts.data = data;
      return net.req(url, opts);
    },
    batch: function (requests) {
      // 同步串行执行（limit 参数忽略）：结果顺序与输入一致。
      var list = Array.isArray(requests) ? requests : [];
      return list.map(function (item) {
        return net.req(item.url, item.options || item);
      });
    },
    map: function (items, mapper) {
      var list = Array.isArray(items) ? items : [];
      return list.map(function (item, index) { return mapper(item, index); });
    },
    cached: function (key, options, producer) {
      var opts = __cvObj(options) ? options : {};
      var hit = cache[key];
      if (hit && hit.expires > Date.now()) return hit.value;
      var value = producer();
      cache[key] = {
        value: value, expires: Date.now() + (Number(opts.ttl) || 60000)
      };
      return value;
    },
    peek: function (key) {
      var hit = cache[key];
      return hit && hit.expires > Date.now() ? hit.value : null;
    },
    refresh: function (key, options, producer) {
      var opts = __cvObj(options) ? options : {};
      var value = producer();
      cache[key] = {
        value: value, expires: Date.now() + (Number(opts.ttl) || 60000)
      };
      return value;
    },
    clearCache: function (key) {
      if (key === undefined) cache = {};
      else delete cache[key];
    },
    download: function (url, options) {
      // 降级：拉回内容返回，不落盘。
      var opts = {};
      var given = __cvObj(options) ? options : {};
      for (var k in given) {
        if (Object.prototype.hasOwnProperty.call(given, k)) opts[k] = given[k];
      }
      opts.buffer = 2;
      var response = net.req(url, opts);
      if (response.error) throw new Error(response.error);
      return response;
    },
    openStream: function (url, options) {
      var opts = {};
      var given = __cvObj(options) ? options : {};
      for (var k in given) {
        if (Object.prototype.hasOwnProperty.call(given, k)) opts[k] = given[k];
      }
      opts.buffer = 3;
      var response = net.req(url, opts);
      if (response.error) throw new Error(response.error);
      var bytes = new Uint8Array(response.content);
      var offset = 0;
      return {
        code: response.code, headers: response.headers,
        contentType: response.contentType,
        read: function (size) {
          if (offset >= bytes.length) return null;
          var n = Math.max(1, Math.min(1048576, Number(size) || 65536));
          var chunk = bytes.slice(offset, offset + n);
          offset += chunk.length;
          return chunk.buffer.slice(chunk.byteOffset,
            chunk.byteOffset + chunk.byteLength);
        },
        close: function () { offset = bytes.length; }
      };
    },
    stream: function (source, options) {
      if (typeof source !== "string") {
        throw new Error("JS 引擎暂不支持生成器 stream");
      }
      var reader = net.openStream(source, options);
      var chunks = [];
      var chunk;
      var total = 0;
      while ((chunk = reader.read()) !== null) {
        var part = new Uint8Array(chunk);
        chunks.push(part);
        total += part.length;
      }
      var bytes = new Uint8Array(total);
      var at = 0;
      for (var i = 0; i < chunks.length; i++) {
        bytes.set(chunks[i], at);
        at += chunks[i].length;
      }
      return {code: reader.code, contentType: reader.contentType,
        headers: reader.headers, stream: bytes};
    },
    close: function () {
      for (var i = 0; i < netSockets.length; i++) netSockets[i].close();
      netSockets = [];
    },
    connect: function (url, options, listener) {
      var socket = __cvWsConnect(url, options, jar, listener);
      netSockets.push(socket);
      return socket;
    },
    ws: function (url, options) {
      // 单次交换：同步引擎直接泵事件等首个消息（上限 timeout）。
      var opts = __cvObj(options) ? options : {};
      var timeoutMs = Number(opts.callTimeout || opts.timeout) || 15000;
      var merged = {};
      for (var k in opts) {
        if (Object.prototype.hasOwnProperty.call(opts, k)) merged[k] = opts[k];
      }
      merged.reconnect = false;
      var outcome = null;
      var socket = net.connect(url, merged, function (sock, event) {
        if (outcome) return;
        if (event.type === "message") {
          outcome = {code: 101, content: event.content};
        } else if (event.type === "error") {
          outcome = {code: event.code || 0, content: "",
            error: event.error || "WebSocket 失败"};
        } else if (event.type === "close") {
          outcome = {code: event.code || 0, content: "",
            error: "WebSocket 已关闭" +
              (event.reason ? "：" + event.reason : "")};
        }
      });
      var deadline = Date.now() + timeoutMs;
      while (!outcome && Date.now() < deadline) {
        __catvodPumpWs();
        if (!outcome) __host.sleep(20);
      }
      socket.close();
      if (!outcome) {
        return {code: 0, content: "", headers: {}, url: __cvStr(url),
          error: "WebSocket 超时"};
      }
      var content = outcome.content;
      var mode = Number(opts.buffer) || 0;
      if (mode === 3 && typeof content === "string") {
        content = __cvBytesOfHex(__host.utf8ToHex(content)).buffer;
      } else if (mode === 1) {
        var bytes = typeof content === "string"
          ? __cvBytesOfHex(__host.utf8ToHex(content)) : content;
        content = Array.prototype.slice.call(bytes).map(function (b) {
          return b > 127 ? b - 256 : b;
        });
      } else if (mode === 2) {
        content = typeof content === "string"
          ? __host.hexToBase64(__host.utf8ToHex(content))
          : __host.hexToBase64(__cvHexOf(content));
      }
      var result = {code: outcome.code, content: content, headers: {},
        url: __cvStr(url)};
      if (outcome.error) result.error = outcome.error;
      return result;
    }
  };
  return net;
}

// dialog：新版可调用 this.dialog(options, callback)，旧版 .show；
 // 无交互界面按取消返回 null。
var __cvDialog = function (options, callback) { return null; };
__cvDialog.show = function () { return null; };


// ---- 本地代理（proxyUrl/getProxyUrl/js2Proxy + proxy 分发）----
// 宿主 __host.proxyPort() 懒启动 127.0.0.1 随机端口服务，请求
// 分发回爬虫 proxy/proxy2/localProxy（与 Python/Go 核心同口径）。
function __cvProxyPort() {
  if (!__host.proxyPort) throw new Error("JS 引擎暂不支持本机代理");
  var port = __host.proxyPort();
  if (!port) throw new Error("JS 引擎本机代理启动失败");
  return port;
}
function __cvProxyUrl(params, local) {
  var merged = {};
  if (__cvObj(params)) {
    for (var key in params) {
      if (Object.prototype.hasOwnProperty.call(params, key) &&
          params[key] !== undefined && params[key] !== null) {
        merged[key] = __cvStr(params[key]);
      }
    }
  } else if (params !== undefined && params !== null &&
      typeof params !== "boolean") {
    merged.url = __cvStr(params);
  }
  if (merged.do === undefined) merged.do = "js";
  var siteKey = typeof __cvSiteKey === "string" ? __cvSiteKey : "";
  if (merged.siteKey === undefined && siteKey) merged.siteKey = siteKey;
  var parts = [];
  for (var name in merged) {
    if (Object.prototype.hasOwnProperty.call(merged, name)) {
      parts.push(encodeURIComponent(name) + "=" +
        encodeURIComponent(merged[name]));
    }
  }
  var base = "http://127.0.0.1:" + __cvProxyPort() + "/proxy";
  if (local === false && __host.proxyBase) {
    var lan = JSON.parse(__host.proxyBase(false) || "{}");
    if (lan && lan.base) {
      base = lan.base;
      if (lan.token) {
        parts.push("__cvToken=" + encodeURIComponent(lan.token));
      }
    }
  }
  return base + "?" + parts.join("&");
}
// 旧 js2Proxy 形态容错：js2Proxy(params) / js2Proxy(url) /
// js2Proxy(local, siteKey, key, value, ...) / js2Proxy(siteKey, k, v...)。
function __cvJs2Proxy() {
  var args = Array.prototype.slice.call(arguments);
  if (args.length === 0) return __cvProxyUrl();
  if (__cvObj(args[0])) return __cvProxyUrl(args[0]);
  var index = 0;
  var local = true;
  if (typeof args[0] === "boolean") { local = args[0]; index = 1; }
  if (typeof args[index] === "string" && args.length - index > 1 &&
      (args.length - index) % 2 === 1) {
    index++;
  }
  var rest = args.slice(index);
  if (rest.length === 1) return __cvProxyUrl(rest[0], local);
  var params = {};
  for (var i = 0; i + 1 < rest.length; i += 2) {
    params[__cvStr(rest[i])] = rest[i + 1];
  }
  return __cvProxyUrl(params, local);
}
function __cvDanmakuUrl(id) {
  return __cvProxyUrl({type: "danmu", id: __cvStr(id)});
}
// proxy 返回归一化：新数组 [status,mime,body,headers]、旧五格
// （第五格 base64 旗标）、Res 对象 {code,type,content,header}、
// net.stream 的 {code,contentType,stream,headers}、裸 string/bytes。
// body 统一成 body（文本）或 bodyBase64（二进制），供宿主写回。
function __cvNormalizeProxy(result) {
  var status = 200;
  var mime = "application/octet-stream";
  var body = result;
  var headers = {};
  var base64Flag = false;
  if (Array.isArray(result)) {
    if (result.length > 0 && result[0] !== undefined) {
      status = Number(result[0]) || 200;
    }
    if (result.length > 1 && result[1]) mime = __cvStr(result[1]);
    body = result.length > 2 ? result[2] : "";
    if (result.length > 3 && __cvObj(result[3])) headers = result[3];
    base64Flag = result.length > 4 && !!result[4];
  } else if (__cvObj(result) && (result.stream !== undefined ||
      result.content !== undefined || result.body !== undefined ||
      result.data !== undefined || result.code !== undefined ||
      result.status !== undefined)) {
    status = Number(result.code !== undefined ? result.code
      : result.status) || 200;
    mime = __cvStr(result.contentType || result.type || result.mime || mime);
    body = result.stream !== undefined ? result.stream
      : result.content !== undefined ? result.content
      : result.body !== undefined ? result.body : result.data;
    headers = result.headers || result.header || {};
    base64Flag = !!result.base64;
  }
  if (body !== null && typeof body === "object" &&
      typeof body.read === "function") {
    var chunks = [];
    var chunk;
    var total = 0;
    while ((chunk = body.read()) !== null && chunk !== undefined) {
      var part = new Uint8Array(chunk);
      chunks.push(part);
      total += part.length;
    }
    if (typeof body.close === "function") body.close();
    var joined = new Uint8Array(total);
    var at = 0;
    for (var i = 0; i < chunks.length; i++) {
      joined.set(chunks[i], at);
      at += chunks[i].length;
    }
    body = joined;
  }
  var outHeaders = {};
  if (__cvObj(headers)) {
    for (var key in headers) {
      if (Object.prototype.hasOwnProperty.call(headers, key)) {
        var value = headers[key];
        outHeaders[key] = Array.isArray(value)
          ? value.map(function (v) { return __cvStr(v); })
          : [__cvStr(value)];
      }
    }
  }
  var out = {status: status, mime: mime, body: "", bodyBase64: "",
    headers: outHeaders};
  if (body === undefined || body === null) return out;
  if (typeof body === "string") {
    if (base64Flag) out.bodyBase64 = body.replace(/\s+/g, "");
    else out.body = body;
    return out;
  }
  out.bodyBase64 = __host.hexToBase64(__cvHexOf(body));
  return out;
}

// ---- Spider 基类（class 形态经变换后 extends 本函数）----
function Spider() {
  this.local = __cvMakeLocal();
  this.net = __cvMakeNet(this.local);
  this.dialog = __cvDialog;
  this.js = __catvod.js;
  this.siteKey = typeof __cvSiteKey === "string" ? __cvSiteKey : "";
}
Spider.prototype.init = function (extend) {};
Spider.prototype.fetch = function (url, options) {
  return this.net.req(url, options).content;
};
Spider.prototype.req = function (url, options) {
  return this.net.req(url, options);
};
Spider.prototype.getUserAgent = function () { return __cvUserAgent; };
Spider.prototype.sleep = function (ms) { this.net.sleep(ms); };
Spider.prototype.homeContent = function (filter) { return {class: []}; };
Spider.prototype.homeVideoContent = function () { return {list: []}; };
Spider.prototype.categoryContent = function (tid, pg, filter, extend) {
  return {list: [], page: 1, pagecount: 1};
};
Spider.prototype.detailContent = function (ids) { return {list: []}; };
Spider.prototype.searchContent = function (key, quick, pg) {
  return {list: [], page: 1, pagecount: 1};
};
Spider.prototype.playerContent = function (flag, id, vipFlags) {
  return {parse: 0, url: ""};
};
Spider.prototype.action = function (value) { return {}; };
Spider.prototype.liveContent = function (url) { return ""; };
Spider.prototype.proxy = function (params) { return [404, "text/plain", ""]; };
Spider.prototype.danmaku = function (id, emit) { return function () {}; };
Spider.prototype.manualVideoCheck = function () { return false; };
Spider.prototype.isVideoFormat = function (url) {
  return /\.(m3u8|mp4|flv|mkv|avi|mov|ts|mpd|webm)(\?|#|$)/i.test(__cvStr(url));
};
Spider.prototype.destroy = function () {};
Spider.prototype.proxyUrl = function (params, local) {
  return __cvProxyUrl(params, local);
};
Spider.prototype.getProxyUrl = function (params, local) {
  return __cvProxyUrl(params, local);
};
Spider.prototype.getProxy = function (local) {
  return __cvProxyUrl(null, local !== false);
};
Spider.prototype.js2Proxy = function () {
  return __cvJs2Proxy.apply(undefined, arguments);
};
Spider.prototype.danmakuUrl = function (id) { return __cvDanmakuUrl(id); };
Spider.prototype.getDanmakuUrl = function (id) {
  return __cvDanmakuUrl(id);
};
Spider.prototype.getPort = function () { return __cvProxyPort(); };

var __catvodLocal = __cvMakeLocal();
var __catvod = {
  Spider: Spider,
  net: __cvMakeNet(__catvodLocal),
  local: __catvodLocal,
  aesX: aesX,
  md5X: md5X,
  sha256X: sha256X,
  randomX: randomX,
  page: page,
  link: link,
  htmlQuery: htmlQuery,
  crypto: {
    md5: md5X, sha256: sha256X, aes: aesX, random: randomX,
    CryptoJS: CryptoJS
  },
  dialog: __cvDialog,
  js: {
    eval: function (code) { return (0, eval)(__cvStr(code)); }
  },
  proxyUrl: __cvProxyUrl,
  getProxyUrl: function (params, local) { return __cvProxyUrl(params, local); },
  getProxy: function (local) { return __cvProxyUrl(null, local !== false); },
  js2Proxy: __cvJs2Proxy,
  danmakuUrl: __cvDanmakuUrl,
  getDanmakuUrl: __cvDanmakuUrl,
  getPort: __cvProxyPort,
  joinUrl: function (parent, child) {
    try { return new URL(__cvStr(child), __cvStr(parent)).href; }
    catch (e) { return __cvStr(child); }
  }
};

// 旧式爬虫用全局 req/local/Spider（FongMi QuickJS 宿主注入面）。
var req = __catvod.net.req;
var local = __catvod.local;
globalThis.req = req;
globalThis.local = local;
globalThis.Spider = Spider;
globalThis.ws = function (url, options) { return __catvod.net.ws(url, options); };
globalThis.connect = function (url, options, listener) {
  return __catvod.net.connect(url, options, listener);
};
globalThis.getProxyUrl = function (params, local) { return __cvProxyUrl(params, local); };
globalThis.js2Proxy = __cvJs2Proxy;
globalThis.getPort = __cvProxyPort;
globalThis.getDanmakuUrl = __cvDanmakuUrl;
globalThis.__catvod = __catvod;

// ---- 入口适配：默认导出类 / 对象 / __jsEvalReturn 工厂 -> 五入口 ----
// 归一化对象的方法签名与宿主契约一致（homeContent(filter) 等）；
// 旧式对象（home/homeVod/category/detail/search/play）在此翻译，
// detail 旧式只收单个 id、play 只收 flag+id。
function __cvParseEntry(value) {
  if (typeof value === "string") {
    try { return JSON.parse(value); } catch (e) { return value; }
  }
  return value;
}
function __catvodAdapt(defaultExport, extend) {
  var entries = null;
  var isClass = typeof defaultExport === "function" &&
    defaultExport.prototype &&
    (typeof defaultExport.prototype.homeContent === "function" ||
     typeof defaultExport.prototype.categoryContent === "function" ||
     typeof defaultExport.prototype.detailContent === "function" ||
     typeof defaultExport.prototype.searchContent === "function" ||
     typeof defaultExport.prototype.playerContent === "function");
  if (isClass) {
    entries = new defaultExport();
  } else if (typeof defaultExport === "function") {
    // __jsEvalReturn 工厂或直接挂了入口函数的函数对象。
    if (typeof defaultExport.homeContent === "function" ||
        typeof defaultExport.home === "function" ||
        typeof defaultExport.category === "function") {
      entries = defaultExport;
    } else {
      entries = defaultExport();
    }
  } else if (__cvObj(defaultExport)) {
    entries = defaultExport;
  }
  if (!entries || (typeof entries !== "object" &&
      typeof entries !== "function")) {
    throw new Error("JS 爬虫未默认导出 Spider 子类或五入口对象");
  }
  var hasNew = typeof entries.homeContent === "function" ||
    typeof entries.categoryContent === "function" ||
    typeof entries.detailContent === "function";
  var hasOld = typeof entries.home === "function" ||
    typeof entries.category === "function" ||
    typeof entries.detail === "function";
  if (!hasNew && !hasOld) {
    throw new Error("JS 爬虫未实现入口方法（homeContent 等）");
  }
  function missing(name) {
    return function () {
      throw new Error("JS 爬虫未实现方法：" + name);
    };
  }
  var spider = {
    __initPending: null,
    homeContent: hasNew && entries.homeContent
      ? function (filter) { return entries.homeContent(filter); }
      : hasOld && entries.home
        ? function (filter) { return __cvParseEntry(entries.home(filter)); }
        : missing("homeContent"),
    homeVideoContent: hasNew && entries.homeVideoContent
      ? function () { return entries.homeVideoContent(); }
      : hasOld && entries.homeVod
        ? function () { return __cvParseEntry(entries.homeVod()); }
        : function () { return {list: []}; },
    categoryContent: hasNew && entries.categoryContent
      ? function (tid, pg, filter, extend2) {
          return entries.categoryContent(tid, pg, filter, extend2);
        }
      : hasOld && entries.category
        ? function (tid, pg, filter, extend2) {
            return __cvParseEntry(entries.category(tid, pg, filter, extend2));
          }
        : missing("categoryContent"),
    detailContent: hasNew && entries.detailContent
      ? function (ids) { return entries.detailContent(ids); }
      : hasOld && entries.detail
        ? function (ids) { return __cvParseEntry(entries.detail(ids[0])); }
        : missing("detailContent"),
    searchContent: hasNew && entries.searchContent
      ? function (key, quick, pg) {
          return entries.searchContent(key, quick,
            pg === undefined || pg === null ? "1" : pg);
        }
      : hasOld && entries.search
        ? function (key, quick, pg) {
            return __cvParseEntry(entries.search(key, quick, pg));
          }
        : missing("searchContent"),
    playerContent: hasNew && entries.playerContent
      ? function (flag, id, vipFlags) {
          return entries.playerContent(flag, id, vipFlags);
        }
      : hasOld && entries.play
        ? function (flag, id, vipFlags) {
            return __cvParseEntry(entries.play(flag, id));
          }
        : missing("playerContent"),
    liveContent: function (url) {
      return entries.liveContent ? entries.liveContent(url) : "";
    },
    proxy: function (params) {
      var fn = null;
      if (typeof entries.proxy === "function" &&
          entries.proxy !== Spider.prototype.proxy) {
        fn = entries.proxy;
      } else if (typeof entries.proxy2 === "function") {
        fn = entries.proxy2;
      } else if (typeof entries.localProxy === "function") {
        fn = entries.localProxy;
      } else if (typeof entries.proxy === "function") {
        fn = entries.proxy;
      }
      var result = fn ? fn.call(entries, params || {})
        : [404, "text/plain", ""];
      if (result !== null &&
          (typeof result === "object" || typeof result === "function") &&
          typeof result.then === "function") {
        return result.then(__cvNormalizeProxy);
      }
      return __cvNormalizeProxy(result);
    },
    danmaku: function (id, emit) {
      return entries.danmaku ? entries.danmaku(id, emit)
        : function () {};
    },
    action: function (value) {
      return entries.action ? __cvParseEntry(entries.action(value)) : {};
    },
    manualVideoCheck: function () {
      if (entries.manualVideoCheck) return !!entries.manualVideoCheck();
      if (entries.sniffer) return !!entries.sniffer();
      return false;
    },
    isVideoFormat: function (url) {
      if (entries.isVideoFormat) return !!entries.isVideoFormat(url);
      if (entries.isVideo) return !!entries.isVideo(url);
      return false;
    },
    destroy: function () {
      __cvWsCloseAll();
      if (entries.destroy) return entries.destroy();
    }
  };
  if (typeof entries.init === "function") {
    var initResult = entries.init(extend);
    if (initResult !== null &&
        (typeof initResult === "object" ||
         typeof initResult === "function") &&
        typeof initResult.then === "function") {
      spider.__initPending = __cvTrackPromise(initResult);
    }
  }
  return spider;
}
// Promise 结果跟踪：返回 marker，then 回调落定后更新字段；
// 引擎 pump 微任务/定时器直到 pending=false 或超时。
function __cvTrackPromise(promise) {
  var marker = {__pending: true, __value: undefined, __error: ""};
  promise.then(function (value) {
    marker.__pending = false;
    marker.__value = value;
  }, function (error) {
    marker.__pending = false;
    marker.__error = error && error.message ? __cvStr(error.message)
      : __cvStr(error);
  });
  return marker;
}
// 参数规整（与 Python runner _adapt_args 同形态）：页码转字符串、
// extend 保证对象、ids/vipFlags 保证字符串数组。
function __cvAdaptArgs(method, args) {
  var list = Array.isArray(args) ? args : [];
  function at(index, fallback) {
    return index < list.length && list[index] !== null &&
      list[index] !== undefined ? list[index] : fallback;
  }
  if (method === "homeContent") return [!!at(0, true)];
  if (method === "homeVideoContent") return [];
  if (method === "categoryContent") {
    var extend = at(3, {});
    if (!__cvObj(extend)) extend = {};
    return [__cvStr(at(0, "")), __cvStr(at(1, "1")), !!at(2, true), extend];
  }
  if (method === "detailContent") {
    var ids = at(0, []);
    if (!Array.isArray(ids)) ids = [ids];
    return [ids.map(function (item) { return __cvStr(item); })];
  }
  if (method === "searchContent") {
    return [__cvStr(at(0, "")), !!at(1, false), __cvStr(at(2, "1"))];
  }
  if (method === "playerContent") {
    var vipFlags = at(2, []);
    if (!Array.isArray(vipFlags)) vipFlags = [];
    return [__cvStr(at(0, "")), __cvStr(at(1, "")),
      vipFlags.map(function (item) { return __cvStr(item); })];
  }
  if (method === "liveContent") return [__cvStr(at(0, ""))];
  if (method === "proxy") {
    var params = at(0, {});
    return [__cvObj(params) ? params : {}];
  }
  if (method === "action") return [__cvStr(at(0, ""))];
  if (method === "isVideoFormat") return [__cvStr(at(0, ""))];
  if (method === "manualVideoCheck" || method === "destroy") return [];
  if (method === "danmaku") {
    var collected = [];
    return [__cvStr(at(0, "")), function (item) { collected.push(item); },
      collected];
  }
  throw new Error("不支持的爬虫方法：" + method);
}
// 引擎调用入口：返回 marker {__pending,__value,__error}，
// 同步结果直接落定，Promise 结果等引擎 pump。
function __catvodCall(spider, method, argsJson) {
  var args = [];
  try { args = argsJson ? JSON.parse(argsJson) : []; } catch (e) { args = []; }
  var values = __cvAdaptArgs(method, args);
  var result = spider[method].apply(spider, values.slice(0, 2));
  if (method === "danmaku" && !Array.isArray(result) &&
      !__cvObj(result)) {
    result = values[2] || [];
  }
  if (result !== null &&
      (typeof result === "object" || typeof result === "function") &&
      typeof result.then === "function") {
    return __cvTrackPromise(result);
  }
  return {__pending: false, __value: result, __error: ""};
}
// marker 落定后转 JSON 字符串：字符串结果原样（空串归 {}），
// 对象 JSON.stringify，null/undefined 归 {}（与 Python runner 一致）。
function __catvodResultJson(marker) {
  if (marker.__error) throw new Error(marker.__error);
  var value = marker.__value;
  if (value === undefined || value === null) return "{}";
  if (typeof value === "string") {
    return value.replace(/^\s+|\s+$/g, "") ? value : "{}";
  }
  var text = JSON.stringify(value);
  return text === undefined ? "{}" : text;
}
