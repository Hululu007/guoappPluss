package com.jiaguoliang.candy.runtime.js;

import android.util.Base64;
import android.util.Log;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jiaguoliang.candy.runtime.api.SpiderDeadline;

import java.io.IOException;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;

import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

import okhttp3.MediaType;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.ByteString;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

/**
 * 注入 JS 全局的 __host 原语（catvod_shim.js 的 Java 侧）。
 *
 * 全部方法只进出字符串/数字/布尔：字节统一走 hex 字符串，
 * 避免 Rhino 与 Java 数组互操作的签名/符号坑。public 类 +
 * public 方法是 Rhino 反射调用的要求；引擎用 ClassShutter
 * 只放行本类，脚本拿不到其它 Java 类。
 *
 * 安全提示：JS 爬虫是任意代码，与 App 同进程同权限运行，
 * 这里不做沙箱隔离（与 Python 引擎一致），来源可信与否
 * 由上层把关。ClassShutter 只防脚本顺手摸 Java 类库，
 * 不构成安全边界。
 */
public final class JsHost {

    private static final String TAG = "CandyJs";
    private static final Gson GSON = new Gson();
    private static final SecureRandom RANDOM = new SecureRandom();

    /** local 内存表：进程内共享，按脚本路径分命名空间。 */
    private static final ConcurrentHashMap<String, String> LOCAL =
            new ConcurrentHashMap<>();

    private static volatile OkHttpClient sharedClient;

    private final String localPrefix;

    /** 本地代理端口提供者（引擎注入，懒启动 127.0.0.1 服务）。 */
    private java.util.function.IntSupplier proxyPortProvider;

    /** 局域网代理基址提供者（引擎注入，返回 JSON {base,token}）。 */
    private java.util.function.Supplier<String> proxyLanProvider;

    // ---- WebSocket（net.ws/connect，与 Go/Python 同口径）----
    private final ConcurrentHashMap<Long, WsConn> wsConns =
            new ConcurrentHashMap<>();
    private final java.util.concurrent.ConcurrentLinkedQueue<String>
            wsEvents = new java.util.concurrent.ConcurrentLinkedQueue<>();
    private final java.util.concurrent.atomic.AtomicLong wsNextId =
            new java.util.concurrent.atomic.AtomicLong();

    JsHost(String localPrefix) {
        this.localPrefix = localPrefix == null ? "" : localPrefix;
    }

    void setProxyPortProvider(java.util.function.IntSupplier provider) {
        this.proxyPortProvider = provider;
    }

    void setProxyLanProvider(
            java.util.function.Supplier<String> provider) {
        this.proxyLanProvider = provider;
    }

    /** 代理基址 JSON：local=true 回环，false 局域网私网+令牌。 */
    public String proxyBase(boolean local) {
        if (local) {
            int port = (int) proxyPort();
            return port == 0 ? "" : "{\"base\":\"http://127.0.0.1:"
                    + port + "/proxy\",\"token\":\"\"}";
        }
        java.util.function.Supplier<String> provider = proxyLanProvider;
        String result = provider == null ? null : provider.get();
        return result == null ? "" : result;
    }

    private final class WsConn {
        final long id;
        final String url;
        final JsonObject options;
        volatile WebSocket socket;
        volatile boolean closed;
        volatile Thread heartbeat;

        WsConn(long id, String url, JsonObject options) {
            this.id = id;
            this.url = url;
            this.options = options;
        }
    }

    private void wsEmit(long id, JsonObject event) {
        event.addProperty("id", id);
        wsEvents.add(GSON.toJson(event));
    }

    /** 持续连接：立即返回 id，事件经 wsPoll 由引擎泵投递给 shim。 */
    public double wsConnect(String url, String optionsJson) {
        JsonObject options;
        try {
            options = JsonParser.parseString(
                    optionsJson == null ? "{}" : optionsJson)
                    .getAsJsonObject();
        } catch (RuntimeException failure) {
            options = new JsonObject();
        }
        long id = wsNextId.incrementAndGet();
        WsConn conn = new WsConn(id, url, options);
        wsConns.put(id, conn);
        Thread thread = new Thread(() -> wsRun(conn), "candy-js-ws");
        thread.setDaemon(true);
        thread.start();
        return id;
    }

    public boolean wsSend(double id, String text, String base64) {
        WsConn conn = wsConns.get((long) id);
        if (conn == null || conn.closed || conn.socket == null) {
            return false;
        }
        if (base64 != null && !base64.isEmpty()) {
            return conn.socket.send(ByteString.of(
                    Base64.decode(base64, Base64.DEFAULT)));
        }
        return conn.socket.send(text == null ? "" : text);
    }

    public void wsClose(double id) {
        WsConn conn = wsConns.get((long) id);
        if (conn != null) wsCloseConn(conn);
    }

    void wsCloseAll() {
        for (WsConn conn : wsConns.values()) wsCloseConn(conn);
    }

    private void wsCloseConn(WsConn conn) {
        conn.closed = true;
        Thread heartbeat = conn.heartbeat;
        if (heartbeat != null) heartbeat.interrupt();
        WebSocket socket = conn.socket;
        if (socket != null) socket.close(1000, "");
    }

    /** 取走排队事件（JSON 数组），引擎泵每轮调用。 */
    public String wsPoll() {
        JsonArray events = new JsonArray();
        String event;
        while ((event = wsEvents.poll()) != null) {
            events.add(JsonParser.parseString(event));
        }
        return GSON.toJson(events);
    }

    public double wsActive() {
        return wsConns.size();
    }

    private static long wsLong(JsonObject options, String name, long fallback) {
        return options.has(name) && options.get(name).isJsonPrimitive()
                ? options.get(name).getAsLong() : fallback;
    }

    private void wsRun(WsConn conn) {
        JsonObject options = conn.options;
        boolean reconnect = options.has("reconnect")
                && options.get("reconnect").getAsBoolean();
        long delay = Math.max(50, wsLong(options, "reconnectDelayMs", 1000));
        long maxDelay = Math.max(delay,
                wsLong(options, "reconnectMaxDelayMs", 30000));
        long maxAttempts = wsLong(options, "reconnectMaxAttempts", 0);
        int attempt = 0;
        while (true) {
            attempt++;
            int[] outcome = wsSession(conn);
            int code = outcome[0];
            if (conn.closed) {
                JsonObject event = new JsonObject();
                event.addProperty("type", "close");
                event.addProperty("code", code);
                wsEmit(conn.id, event);
                break;
            }
            if (!reconnect || (maxAttempts > 0 && attempt > maxAttempts)) {
                JsonObject event = new JsonObject();
                event.addProperty("type", "close");
                event.addProperty("code", code);
                wsEmit(conn.id, event);
                break;
            }
            // retry：心跳已随 session 停止，旧连接残包随连接丢弃。
            JsonObject event = new JsonObject();
            event.addProperty("type", "retry");
            event.addProperty("attempt", attempt);
            event.addProperty("delayMs", delay);
            wsEmit(conn.id, event);
            try {
                Thread.sleep(delay);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
            if (conn.closed) {
                JsonObject close = new JsonObject();
                close.addProperty("type", "close");
                close.addProperty("code", code);
                wsEmit(conn.id, close);
                break;
            }
            delay = Math.min(maxDelay, delay * 2);
        }
        wsConns.remove(conn.id);
    }

    /** 一轮连接，阻塞到断开；返回 {关闭码}，error 事件在此发出。 */
    private int[] wsSession(WsConn conn) {
        JsonObject options = conn.options;
        long timeout = wsLong(options, "timeoutMs", 15000);
        if (timeout <= 0) timeout = 15000;
        Request.Builder builder = new Request.Builder().url(conn.url);
        if (options.has("headers") && options.get("headers").isJsonObject()) {
            for (Map.Entry<String, JsonElement> entry
                    : options.getAsJsonObject("headers").entrySet()) {
                try {
                    builder.header(entry.getKey(),
                            entry.getValue().getAsString());
                } catch (IllegalArgumentException ignored) {
                    // OkHttp 禁止的头跳过，不让整连接失败。
                }
            }
        }
        if (options.has("protocols")
                && options.get("protocols").isJsonArray()
                && options.getAsJsonArray("protocols").size() > 0) {
            StringBuilder protocols = new StringBuilder();
            for (JsonElement item : options.getAsJsonArray("protocols")) {
                if (protocols.length() > 0) protocols.append(", ");
                protocols.append(item.getAsString());
            }
            builder.header("Sec-WebSocket-Protocol", protocols.toString());
        }
        java.util.concurrent.CountDownLatch done =
                new java.util.concurrent.CountDownLatch(1);
        int[] code = {0};
        OkHttpClient wsClient = client().newBuilder()
                .connectTimeout(Math.min(timeout, 120_000),
                        TimeUnit.MILLISECONDS)
                .readTimeout(0, TimeUnit.MILLISECONDS)
                .pingInterval(wsPingInterval(options),
                        TimeUnit.MILLISECONDS)
                .build();
        WebSocket socket = wsClient.newWebSocket(builder.build(),
                new WebSocketListener() {
                    @Override
                    public void onOpen(WebSocket webSocket,
                                       Response response) {
                        conn.socket = webSocket;
                        JsonObject event = new JsonObject();
                        event.addProperty("type", "open");
                        event.addProperty("code", 101);
                        wsEmit(conn.id, event);
                        if (options.has("initial")
                                && options.get("initial").isJsonArray()) {
                            for (JsonElement item
                                    : options.getAsJsonArray("initial")) {
                                JsonObject initial = item.getAsJsonObject();
                                if (initial.has("base64")
                                        && !initial.get("base64")
                                                .getAsString().isEmpty()) {
                                    webSocket.send(ByteString.of(Base64.decode(
                                            initial.get("base64").getAsString(),
                                            Base64.DEFAULT)));
                                } else {
                                    webSocket.send(initial.has("text")
                                            ? initial.get("text").getAsString()
                                            : "");
                                }
                            }
                        }
                        wsStartHeartbeat(conn, webSocket);
                    }

                    @Override
                    public void onMessage(WebSocket webSocket, String text) {
                        JsonObject event = new JsonObject();
                        event.addProperty("type", "message");
                        event.addProperty("content", text);
                        wsEmit(conn.id, event);
                    }

                    @Override
                    public void onMessage(WebSocket webSocket,
                                          ByteString bytes) {
                        JsonObject event = new JsonObject();
                        event.addProperty("type", "message");
                        event.addProperty("binary", true);
                        event.addProperty("contentBase64",
                                Base64.encodeToString(bytes.toByteArray(),
                                        Base64.NO_WRAP));
                        wsEmit(conn.id, event);
                    }

                    @Override
                    public void onClosing(WebSocket webSocket, int closeCode,
                                          String reason) {
                        code[0] = closeCode;
                        webSocket.close(closeCode, reason);
                    }

                    @Override
                    public void onClosed(WebSocket webSocket, int closeCode,
                                         String reason) {
                        code[0] = closeCode;
                        done.countDown();
                    }

                    @Override
                    public void onFailure(WebSocket webSocket,
                                          Throwable failure,
                                          Response response) {
                        if (response != null) code[0] = response.code();
                        if (!conn.closed) {
                            JsonObject event = new JsonObject();
                            event.addProperty("type", "error");
                            event.addProperty("code", code[0]);
                            event.addProperty("error",
                                    failure.getMessage() != null
                                            ? failure.getMessage()
                                            : failure.getClass()
                                                    .getSimpleName());
                            wsEmit(conn.id, event);
                        }
                        done.countDown();
                    }
                });
        conn.socket = socket;
        try {
            done.await();
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
        Thread heartbeat = conn.heartbeat;
        if (heartbeat != null) heartbeat.interrupt();
        conn.socket = null;
        return code;
    }

    /** 无文本心跳时用 OkHttp 协议 ping；heartbeatMs<0 关闭。 */
    private static long wsPingInterval(JsonObject options) {
        long interval = wsLong(options, "heartbeatMs", 0);
        if (interval < 0) return 0;
        String message = options.has("heartbeatMessage")
                ? options.get("heartbeatMessage").getAsString() : "";
        if (!message.isEmpty()) return 0;
        return interval == 0 ? 30000 : interval;
    }

    private void wsStartHeartbeat(WsConn conn, WebSocket socket) {
        long interval = wsLong(conn.options, "heartbeatMs", 0);
        if (interval < 0) return;
        if (interval == 0) interval = 30000;
        String message = conn.options.has("heartbeatMessage")
                ? conn.options.get("heartbeatMessage").getAsString() : "";
        if (message.isEmpty()) return; // 协议 ping 已由 OkHttp 负责
        long wait = interval;
        Thread thread = new Thread(() -> {
            while (!conn.closed) {
                try {
                    Thread.sleep(wait);
                } catch (InterruptedException interrupted) {
                    return;
                }
                boolean ok = socket.send(message);
                if (!ok) {
                    socket.cancel();
                    return;
                }
            }
        }, "candy-js-ws-heartbeat");
        thread.setDaemon(true);
        conn.heartbeat = thread;
        thread.start();
    }

    /** 本地代理端口：proxyUrl/getPort 用，请求分发回爬虫 proxy。 */
    public double proxyPort() {
        java.util.function.IntSupplier provider = proxyPortProvider;
        return provider == null ? 0 : provider.getAsInt();
    }

    private static OkHttpClient client() {
        OkHttpClient client = sharedClient;
        if (client == null) {
            synchronized (JsHost.class) {
                client = sharedClient;
                if (client == null) {
                    client = new OkHttpClient.Builder()
                            .connectTimeout(15, TimeUnit.SECONDS)
                            .readTimeout(30, TimeUnit.SECONDS)
                            .writeTimeout(30, TimeUnit.SECONDS)
                            .build();
                    sharedClient = client;
                }
            }
        }
        return client;
    }

    /**
     * 同步 HTTP 请求，返回 JSON 字符串：
     * {code,url,headers(小写名->合并值),setCookie[],content,
     *  contentBase64,error?}。网络失败不抛异常，code=0 + error，
     * 由 shim 的 req/json 决定怎么呈现（与 FongMi req 语义一致）。
     */
    public String http(String method, String url, String headersJson,
                       String body, boolean hasBody, double timeoutMs,
                       boolean followRedirects) {
        JsonObject result = new JsonObject();
        try {
            Request.Builder builder = new Request.Builder().url(url);
            String contentType = null;
            if (headersJson != null && !headersJson.isEmpty()) {
                JsonObject headers = JsonParser.parseString(headersJson)
                        .getAsJsonObject();
                for (Map.Entry<String, JsonElement> entry
                        : headers.entrySet()) {
                    String value = entry.getValue().isJsonPrimitive()
                            ? entry.getValue().getAsString() : "";
                    // OkHttp 禁止脚本设置部分头（Host/Content-Length 等），
                    // 跳过而非让整请求失败。
                    try {
                        builder.header(entry.getKey(), value);
                    } catch (IllegalArgumentException ignored) {
                        continue;
                    }
                    if (entry.getKey().equalsIgnoreCase("content-type")) {
                        contentType = value;
                    }
                }
            }
            String verb = method == null || method.isEmpty()
                    ? "GET" : method.toUpperCase(Locale.ROOT);
            RequestBody requestBody = null;
            if (hasBody) {
                MediaType mediaType = contentType != null
                        ? MediaType.parse(contentType) : null;
                if (mediaType == null) {
                    mediaType = MediaType.parse(
                            "text/plain; charset=utf-8");
                }
                requestBody = RequestBody.create(
                        body == null ? "" : body, mediaType);
            } else if (verb.equals("POST") || verb.equals("PUT")
                    || verb.equals("PATCH")) {
                requestBody = RequestBody.create(new byte[0], null);
            }
            builder.method(verb, requestBody);

            OkHttpClient client = client();
            long timeout = (long) timeoutMs;
            // 同步网络等待指令观察打不断：单请求超时按本次调用
            // deadline 剩余封顶，过期后请求尽快失败释放线程，
            // 不让废弃线程在 socket 上再挂 120 秒。
            long remaining = SpiderDeadline.remainingMs();
            if (remaining != Long.MAX_VALUE) {
                long budget = Math.max(1L, remaining);
                timeout = timeout > 0 ? Math.min(timeout, budget) : budget;
            }
            if (timeout > 0 || !followRedirects) {
                OkHttpClient.Builder derived = client.newBuilder()
                        .followRedirects(followRedirects)
                        .followSslRedirects(followRedirects);
                if (timeout > 0) {
                    long capped = Math.min(timeout, 120_000L);
                    derived.connectTimeout(capped, TimeUnit.MILLISECONDS)
                            .readTimeout(capped, TimeUnit.MILLISECONDS)
                            .writeTimeout(capped, TimeUnit.MILLISECONDS);
                }
                client = derived.build();
            }
            try (Response response = client.newCall(builder.build())
                    .execute()) {
                byte[] bytes = response.body() != null
                        ? response.body().bytes() : new byte[0];
                result.addProperty("code", response.code());
                result.addProperty("url", response.request().url().toString());
                JsonObject headers = new JsonObject();
                for (String name : response.headers().names()) {
                    StringBuilder joined = new StringBuilder();
                    for (String value : response.headers(name)) {
                        if (joined.length() > 0) joined.append(", ");
                        joined.append(value);
                    }
                    headers.addProperty(name.toLowerCase(Locale.ROOT),
                            joined.toString());
                }
                result.add("headers", headers);
                JsonArray setCookie = new JsonArray();
                for (String value : response.headers("Set-Cookie")) {
                    setCookie.add(value);
                }
                result.add("setCookie", setCookie);
                result.addProperty("content",
                        new String(bytes, StandardCharsets.UTF_8));
                result.addProperty("contentBase64",
                        Base64.encodeToString(bytes, Base64.NO_WRAP));
            }
        } catch (IOException | IllegalArgumentException failure) {
            result.addProperty("code", 0);
            result.addProperty("url", url == null ? "" : url);
            result.add("headers", new JsonObject());
            result.add("setCookie", new JsonArray());
            result.addProperty("content", "");
            result.addProperty("contentBase64", "");
            String message = failure.getMessage();
            result.addProperty("error",
                    message != null ? message : failure.getClass().getSimpleName());
        }
        return GSON.toJson(result);
    }

    // ---- local（内存版）----

    public String localGet(String key) {
        return LOCAL.get(localPrefix + "|" + key);
    }

    /** value 为 null 表示删除（shim 的 local.delete）。 */
    public void localSet(String key, String value) {
        String fullKey = localPrefix + "|" + key;
        if (value == null) {
            LOCAL.remove(fullKey);
        } else {
            LOCAL.put(fullKey, value);
        }
    }

    // ---- console / sleep ----

    public void log(String level, String message) {
        String text = message == null ? "" : message;
        if ("error".equals(level)) {
            Log.e(TAG, text);
        } else if ("warn".equals(level)) {
            Log.w(TAG, text);
        } else {
            Log.i(TAG, text);
        }
    }

    /** 同步睡眠，上限 30s，防爬虫 sleep 死宿主线程。 */
    public void sleep(double ms) {
        long wait = Math.min(Math.max(0L, (long) ms), 30_000L);
        if (wait <= 0) return;
        try {
            Thread.sleep(wait);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    // ---- 加密原语（hex 进出）----

    public String digestHex(String algorithm, String hex) {
        try {
            MessageDigest digest = MessageDigest.getInstance(algorithm);
            return toHex(digest.digest(fromHex(hex)));
        } catch (Exception failure) {
            throw new IllegalArgumentException(
                    "摘要算法不支持：" + algorithm, failure);
        }
    }

    public String hmacHex(String algorithm, String hexMessage, String hexKey) {
        try {
            String macAlgorithm = "Hmac" + algorithm.replace("-", "");
            Mac mac = Mac.getInstance(macAlgorithm);
            mac.init(new SecretKeySpec(fromHex(hexKey), macAlgorithm));
            return toHex(mac.doFinal(fromHex(hexMessage)));
        } catch (Exception failure) {
            throw new IllegalArgumentException(
                    "HMAC 算法不支持：" + algorithm, failure);
        }
    }

    /**
     * 分组密码：algorithm=AES/DES/DESede，mode=CBC/ECB/CFB/OFB/CTR/GCM，
     * padding=PKCS5Padding/NoPadding（ZeroPadding 由 shim 侧补齐）。
     * GCM 密文含尾部 tag（javax 形态），iv 为 nonce。
     */
    public String cipherHex(boolean encrypt, String algorithm, String mode,
                            String padding, String hexData, String hexKey,
                            String hexIv) {
        try {
            String transformation = algorithm + "/" + mode + "/" + padding;
            Cipher cipher = Cipher.getInstance(transformation);
            SecretKeySpec key = new SecretKeySpec(fromHex(hexKey), algorithm);
            int opMode = encrypt ? Cipher.ENCRYPT_MODE : Cipher.DECRYPT_MODE;
            if (mode.equals("ECB")) {
                cipher.init(opMode, key);
            } else if (mode.equals("GCM")) {
                cipher.init(opMode, key,
                        new GCMParameterSpec(128, fromHex(hexIv)));
            } else {
                cipher.init(opMode, key,
                        new IvParameterSpec(fromHex(hexIv)));
            }
            return toHex(cipher.doFinal(fromHex(hexData)));
        } catch (Exception failure) {
            throw new IllegalArgumentException("加解密失败（" + algorithm
                    + "/" + mode + "/" + padding + "）：" + failure.getMessage(),
                    failure);
        }
    }

    public String randomHex(double bytes) {
        int size = Math.max(1, Math.min(4096, (int) bytes));
        byte[] buffer = new byte[size];
        RANDOM.nextBytes(buffer);
        return toHex(buffer);
    }

    // ---- 编码转换（hex 中转）----

    public String utf8ToHex(String text) {
        return toHex((text == null ? "" : text)
                .getBytes(StandardCharsets.UTF_8));
    }

    public String hexToUtf8(String hex) {
        return new String(fromHex(hex), StandardCharsets.UTF_8);
    }

    /** 按指定字符集解码（如 GBK 页面），未知字符集回落 UTF-8。 */
    public String hexToString(String hex, String charset) {
        Charset cs;
        try {
            cs = Charset.forName(charset == null || charset.isEmpty()
                    ? "UTF-8" : charset);
        } catch (Exception unknown) {
            cs = StandardCharsets.UTF_8;
        }
        return new String(fromHex(hex), cs);
    }

    public String base64ToHex(String base64) {
        String text = base64 == null ? "" : base64.replaceAll("\\s", "");
        return toHex(Base64.decode(text, Base64.DEFAULT));
    }

    public String hexToBase64(String hex) {
        return Base64.encodeToString(fromHex(hex), Base64.NO_WRAP);
    }

    public String latin1ToHex(String text) {
        return toHex((text == null ? "" : text)
                .getBytes(StandardCharsets.ISO_8859_1));
    }

    public String hexToLatin1(String hex) {
        return new String(fromHex(hex), StandardCharsets.ISO_8859_1);
    }

    // ---- hex 工具 ----

    private static String toHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(Character.forDigit((b >> 4) & 0xf, 16));
            sb.append(Character.forDigit(b & 0xf, 16));
        }
        return sb.toString();
    }

    private static byte[] fromHex(String hex) {
        String text = hex == null ? "" : hex.trim();
        if (text.length() % 2 == 1) text = "0" + text;
        byte[] bytes = new byte[text.length() / 2];
        for (int i = 0; i < bytes.length; i++) {
            int high = Character.digit(text.charAt(i * 2), 16);
            int low = Character.digit(text.charAt(i * 2 + 1), 16);
            if (high < 0 || low < 0) {
                throw new IllegalArgumentException("hex 字符串不合法");
            }
            bytes[i] = (byte) ((high << 4) | low);
        }
        return bytes;
    }
}
