package com.jiaguoliang.candy.runtime.js;

import android.content.Context;

import com.jiaguoliang.candy.runtime.api.JsSpiderRuntime;
import com.jiaguoliang.candy.runtime.api.SpiderDeadline;
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException;

import org.mozilla.javascript.ClassShutter;
import org.mozilla.javascript.EvaluatorException;
import org.mozilla.javascript.Function;
import org.mozilla.javascript.RhinoException;
import org.mozilla.javascript.Script;
import org.mozilla.javascript.Scriptable;
import org.mozilla.javascript.ScriptableObject;
import org.mozilla.javascript.WrappedException;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.io.FileInputStream;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * JS 爬虫（catvod .js）引擎实现：Rhino 纯 Java 解释器
 * （optimizationLevel=-1 解释模式，安卓无字节码生成）。
 *
 * 与 Python 引擎一致写死内置进壳子：源码与 assets（shim）
 * 都由 android/app 的 sourceSets 直接编进 APK，不再单独下载。
 *
 * 每个爬虫实例一个独立全局作用域：先求值 catvod_shim.js
 * （Spider 基类、__catvod、req、local、CryptoJS 等宿主面），
 * 再求值 JsTransform 变换后的爬虫脚本，__catvodAdapt 把默认
 * 导出类/对象/__jsEvalReturn 工厂归一化为五入口并 init(ext)。
 *
 * 同步模型：req 同步阻塞、async/await 已在变换层降级；入口若
 * 返回真 Promise，pump 微任务与 setTimeout 队列等它落定
 * （上限 30s）。死循环由 Rhino 指令级观察打断：每执行
 * 一段指令检查宿主桥设置的 SpiderDeadline/线程中断，
 * 过期抛 DeadlineExceeded（Error，脚本 try/catch 吞不掉），
 * 不再占满爬虫线程池。
 *
 * 安全提示：.js 是任意代码，与 App 同进程同权限运行，无沙箱
 * 隔离；ClassShutter 只放行 JsHost 原语、防脚本摸 Java 类库，
 * 不构成安全边界，来源可信由上层把关。
 */
public class JsSpiderEngine implements JsSpiderRuntime {

    private static final Set<String> ENTRY_METHODS = new HashSet<>(
            Arrays.asList("homeContent", "homeVideoContent",
                    "categoryContent", "detailContent", "searchContent",
                    "playerContent", "liveContent", "proxy", "danmaku",
                    "action", "manualVideoCheck", "isVideoFormat",
                    "destroy"));

    private static final String SHIM_ASSET = "js/catvod_shim.js";
    private static final long PUMP_TIMEOUT_MS = 30_000L;
    /** 指令观察粒度：约每 8192 条指令查一次 deadline。 */
    private static final int INSTRUCTION_THRESHOLD = 8192;

    /**
     * 本地代理并发上限：此前 accept 一条连接开一条线程无上限，
     * 分发又在实例锁上串行，慢上游时排队线程无界累积（每条
     * 带栈与 socket），叠播放内存被系统杀进程。超限直接关
     * 连接让播放器重试，与 Python 代理同口径封顶。
     */
    private static final int PROXY_MAX_CONCURRENT = 24;
    private final java.util.concurrent.Semaphore proxyPermits =
            new java.util.concurrent.Semaphore(PROXY_MAX_CONCURRENT);

    /**
     * deadline 到期时从指令观察抛出的 Error。用 Error 而非
     * Exception：Rhino 不会把它转成脚本可 catch 的 JS 异常，
     * 死循环脚本无法用 try/catch 吞掉中断继续跑。
     */
    static final class DeadlineExceeded extends Error {
        DeadlineExceeded() {
            super("JS 爬虫执行超时（deadline）");
        }
    }

    private static volatile boolean contextFactoryInstalled;

    private static final class DeadlineContextFactory
            extends org.mozilla.javascript.ContextFactory {
        @Override
        protected org.mozilla.javascript.Context makeContext() {
            return new DeadlineContext(this);
        }
    }

    private static final class DeadlineContext
            extends org.mozilla.javascript.Context {
        DeadlineContext(org.mozilla.javascript.ContextFactory factory) {
            super(factory);
        }

        @Override
        protected void observeInstructionCount(int instructionCount) {
            if (SpiderDeadline.expired()
                    || Thread.currentThread().isInterrupted()) {
                throw new DeadlineExceeded();
            }
        }
    }

    /**
     * 安装带指令观察的 ContextFactory（进程级一次）。若已被
     * 其他库占用全局工厂则放弃：pump/锁等待的 deadline 检查
     * 与宿主线程废弃仍兜底，只是死循环不能指令级打断。
     */
    private static void installContextFactory() {
        if (contextFactoryInstalled) return;
        synchronized (JsSpiderEngine.class) {
            if (contextFactoryInstalled) return;
            try {
                org.mozilla.javascript.ContextFactory.initGlobal(
                        new DeadlineContextFactory());
            } catch (IllegalStateException ignored) {
                // 全局工厂已被占用，见方法注释的兜底说明。
            }
            contextFactoryInstalled = true;
        }
    }

    /** shim 编译缓存：Script 可跨作用域复用执行。 */
    private static volatile Script shimScript;

    /** scriptPath|mtime|length|ext -> 已 init 的爬虫实例。 */
    private final ConcurrentHashMap<String, Instance> instances =
            new ConcurrentHashMap<>();
    private final ConcurrentHashMap<String, Object> creationLocks =
            new ConcurrentHashMap<>();

    private Context appContext;

    private static final class Instance {
        final Scriptable scope;
        Scriptable spider;
        volatile int proxyPort;
        volatile java.net.ServerSocket proxySocket;
        volatile java.net.ServerSocket proxyLanSocket;
        volatile String proxyLanBase;
        volatile String proxyToken;
        volatile JsHost host;

        Instance(Scriptable scope, Scriptable spider) {
            this.scope = scope;
            this.spider = spider;
        }
    }

    @Override
    public synchronized void init(Context context) {
        if (context != null) {
            appContext = context.getApplicationContext();
        }
    }

    @Override
    public void validate(String scriptPath) throws SpiderRuntimeException {
        // 只变换 + 编译 + 查入口，不执行脚本顶层代码、不 init，
        // 避免触发网络（比 Python runner 更严：.py 顶层会执行）。
        String transformed = JsTransform.transform(readScript(scriptPath));
        if (!JsTransform.hasEntry(transformed)) {
            throw new SpiderRuntimeException("spider_invalid",
                    "JS 爬虫未默认导出入口（export default 或 __jsEvalReturn）："
                            + scriptPath);
        }
        org.mozilla.javascript.Context cx = enterContext();
        try {
            if (appContext != null) {
                shimScript(cx);
            }
            cx.compileString(wrap(transformed), scriptPath, 1, null);
        } catch (DeadlineExceeded failure) {
            throw new SpiderRuntimeException("spider_timeout",
                    "JS 爬虫校验超时，已跳过该站点");
        } catch (EvaluatorException failure) {
            throw new SpiderRuntimeException("spider_invalid",
                    "JS 脚本语法错误（第 " + failure.lineNumber() + " 行）："
                            + trim(failure.details()));
        } finally {
            org.mozilla.javascript.Context.exit();
        }
    }

    @Override
    public String call(String siteId, String scriptPath, String ext,
                       String method, String argsJson)
            throws SpiderRuntimeException {
        if (!ENTRY_METHODS.contains(method)) {
            throw new SpiderRuntimeException("spider_method",
                    "不支持的爬虫方法：" + method);
        }
        Instance instance = instance(siteId, scriptPath, ext == null ? "" : ext);
        // 同一实例串行执行：多数 JS 爬虫有内部状态，不是线程安全的。
        synchronized (instance) {
            org.mozilla.javascript.Context cx = enterContext();
            try {
                Function callFn = function(instance.scope, "__catvodCall");
                Object marker = callFn.call(cx, instance.scope, instance.scope,
                        new Object[]{instance.spider, method,
                                argsJson == null ? "[]" : argsJson});
                pump(cx, instance.scope, (Scriptable) marker);
                Function resultFn =
                        function(instance.scope, "__catvodResultJson");
                Object json = resultFn.call(cx, instance.scope,
                        instance.scope, new Object[]{marker});
                String text = json == null ? "" : json.toString().trim();
                return text.isEmpty() ? "{}" : text;
            } catch (DeadlineExceeded failure) {
                throw new SpiderRuntimeException("spider_timeout",
                        "JS 爬虫执行超时，已跳过该站点");
            } catch (RhinoException failure) {
                throw mapFailure(failure);
            } finally {
                org.mozilla.javascript.Context.exit();
            }
        }
    }

    @Override
    public void dispose() {
        for (Instance instance : instances.values()) {
            if (instance.host != null) instance.host.wsCloseAll();
            for (java.net.ServerSocket socket : new java.net.ServerSocket[]{
                    instance.proxySocket, instance.proxyLanSocket}) {
                if (socket != null) {
                    try {
                        socket.close();
                    } catch (IOException ignored) {
                        // 关闭失败不挡释放。
                    }
                }
            }
        }
        instances.clear();
        creationLocks.clear();
    }

    // ---- 实例管理 ----

    private Instance instance(String siteId, String scriptPath, String ext)
            throws SpiderRuntimeException {
        File file = new File(scriptPath);
        String key = siteId + "|" + scriptPath + "|" + file.lastModified() + "|"
                + file.length() + "|" + ext;
        Instance existing = instances.get(key);
        if (existing != null) return existing;
        Object lock = creationLocks.computeIfAbsent(key, k -> new Object());
        synchronized (lock) {
            existing = instances.get(key);
            if (existing != null) return existing;
            Instance created = createInstance(siteId, scriptPath, ext);
            instances.put(key, created);
            return created;
        }
    }

    private Instance createInstance(String siteId, String scriptPath,
                                    String ext)
            throws SpiderRuntimeException {
        if (appContext == null) {
            throw new SpiderRuntimeException("spider_dependency",
                    "JS 引擎未 init（无 Context 读 shim assets）");
        }
        String transformed = JsTransform.transform(readScript(scriptPath));
        if (!JsTransform.hasEntry(transformed)) {
            throw new SpiderRuntimeException("spider_invalid",
                    "JS 爬虫未默认导出入口（export default 或 __jsEvalReturn）："
                            + scriptPath);
        }
        org.mozilla.javascript.Context cx = enterContext();
        try {
            Scriptable scope = cx.initStandardObjects();
            // 关掉 Rhino 默认的 Java 包访问面，只留 __host 原语。
            for (String name : new String[]{"Packages", "java", "javax",
                    "org", "com", "edu", "net", "JavaAdapter",
                    "JavaImporter", "getClass"}) {
                ScriptableObject.deleteProperty(scope, name);
            }
            Instance instance = new Instance(scope, null);
            JsHost host = new JsHost(scriptPath);
            // init 里调 proxyUrl 也能起服务；请求到达时实例已就绪，
            // 分发经 call() 串行进同一实例。
            instance.host = host;
            host.setProxyPortProvider(() -> ensureProxyServer(
                    instance, siteId, scriptPath, ext));
            host.setProxyLanProvider(() -> ensureProxyLan(
                    instance, siteId, scriptPath, ext));
            ScriptableObject.putProperty(scope, "__host",
                    org.mozilla.javascript.Context.javaToJS(host, scope));
            ScriptableObject.putProperty(scope, "__cvSiteKey",
                    siteId == null ? "" : siteId);
            shimScript(cx).exec(cx, scope);
            cx.evaluateString(scope, wrap(transformed), scriptPath, 1, null);
            Object exports = ScriptableObject.getProperty(
                    scope, "__catvodExports");
            Object defaultExport = exports instanceof Scriptable
                    ? ScriptableObject.getProperty(
                            (Scriptable) exports, "default")
                    : null;
            Function adaptFn = function(scope, "__catvodAdapt");
            Object spider = adaptFn.call(cx, scope, scope,
                    new Object[]{defaultExport, ext});
            if (!(spider instanceof Scriptable)) {
                throw new SpiderRuntimeException("spider_invalid",
                        "JS 爬虫入口适配失败：" + scriptPath);
            }
            Object initPending = ScriptableObject.getProperty(
                    (Scriptable) spider, "__initPending");
            if (initPending instanceof Scriptable) {
                pump(cx, scope, (Scriptable) initPending);
                checkMarkerError((Scriptable) initPending);
            }
            instance.spider = (Scriptable) spider;
            return instance;
        } catch (DeadlineExceeded failure) {
            throw new SpiderRuntimeException("spider_timeout",
                    "JS 爬虫初始化超时，已跳过该站点");
        } catch (RhinoException failure) {
            throw mapFailure(failure);
        } finally {
            org.mozilla.javascript.Context.exit();
        }
    }

    private static String wrap(String transformed) {
        return "(function (__catvod, __catvodExports) {\n"
                + transformed + "\n})(__catvod, __catvodExports);";
    }

    private String readScript(String scriptPath)
            throws SpiderRuntimeException {
        File file = new File(scriptPath);
        if (!file.isFile()) {
            throw new SpiderRuntimeException("spider_not_found",
                    "JS 脚本不存在：" + scriptPath);
        }
        try (InputStream input = new FileInputStream(file);
             ByteArrayOutputStream buffer = new ByteArrayOutputStream()) {
            byte[] chunk = new byte[8192];
            int read;
            while ((read = input.read(chunk)) > 0) {
                buffer.write(chunk, 0, read);
            }
            return buffer.toString(StandardCharsets.UTF_8.name());
        } catch (IOException failure) {
            throw new SpiderRuntimeException("spider_error",
                    "读取 JS 脚本失败：" + failure.getMessage());
        }
    }

    // ---- 本地代理服务（proxyUrl 分发回爬虫 proxy）----

    /**
     * 懒启动本实例的本地代理：127.0.0.1 随机端口，请求经 call()
     * 分发回爬虫 proxy/proxy2/localProxy（shim 已归一化返回）。
     * 与 Python/Go 核心同口径；回环形态，局域网形态见 ensureProxyLan。
     */
    private int ensureProxyServer(Instance instance, String siteId,
                                  String scriptPath, String ext) {
        synchronized (instance) {
            if (instance.proxyPort != 0) return instance.proxyPort;
            try {
                java.net.ServerSocket socket = new java.net.ServerSocket(
                        0, 50, java.net.InetAddress.getByName("127.0.0.1"));
                instance.proxySocket = socket;
                instance.proxyPort = socket.getLocalPort();
                Thread thread = new Thread(() -> {
                    while (!socket.isClosed()) {
                        try {
                            java.net.Socket client = socket.accept();
                            if (!proxyPermits.tryAcquire()) {
                                try {
                                    client.close();
                                } catch (IOException ignored) {
                                }
                                continue;
                            }
                            Thread worker = new Thread(() -> {
                                try {
                                    serveProxy(instance, client,
                                            siteId, scriptPath, ext);
                                } finally {
                                    proxyPermits.release();
                                }
                            });
                            worker.setDaemon(true);
                            worker.start();
                        } catch (IOException failure) {
                            break;
                        }
                    }
                }, "candy-js-proxy");
                thread.setDaemon(true);
                thread.start();
                return instance.proxyPort;
            } catch (IOException failure) {
                return 0;
            }
        }
    }

    /**
     * 局域网代理（proxyUrl local=false）：只绑私网 IPv4，投屏电视
     * 可达；非回环请求在 serveProxy 校验私网来源+令牌+siteKey。
     * 返回 JSON {base,token}，失败回空串。
     */
    private String ensureProxyLan(Instance instance, String siteId,
                                  String scriptPath, String ext) {
        synchronized (instance) {
            if (instance.proxyLanBase != null) {
                return "{\"base\":\"" + instance.proxyLanBase
                        + "\",\"token\":\"" + instance.proxyToken + "\"}";
            }
            try {
                java.net.InetAddress lan = null;
                java.util.Enumeration<java.net.NetworkInterface> interfaces =
                        java.net.NetworkInterface.getNetworkInterfaces();
                while (interfaces.hasMoreElements() && lan == null) {
                    java.util.Enumeration<java.net.InetAddress> addresses =
                            interfaces.nextElement().getInetAddresses();
                    while (addresses.hasMoreElements()) {
                        java.net.InetAddress address = addresses.nextElement();
                        if (address instanceof java.net.Inet4Address
                                && address.isSiteLocalAddress()
                                && !address.isLoopbackAddress()
                                && !address.isLinkLocalAddress()) {
                            lan = address;
                            break;
                        }
                    }
                }
                if (lan == null) return "";
                java.net.ServerSocket socket = new java.net.ServerSocket(
                        0, 50, lan);
                byte[] raw = new byte[16];
                new java.security.SecureRandom().nextBytes(raw);
                StringBuilder token = new StringBuilder();
                for (byte b : raw) token.append(String.format("%02x", b));
                instance.proxyLanSocket = socket;
                instance.proxyToken = token.toString();
                instance.proxyLanBase = "http://" + lan.getHostAddress()
                        + ":" + socket.getLocalPort() + "/proxy";
                Thread thread = new Thread(() -> {
                    while (!socket.isClosed()) {
                        try {
                            java.net.Socket client = socket.accept();
                            if (!proxyPermits.tryAcquire()) {
                                try {
                                    client.close();
                                } catch (IOException ignored) {
                                }
                                continue;
                            }
                            Thread worker = new Thread(() -> {
                                try {
                                    serveProxy(instance, client,
                                            siteId, scriptPath, ext);
                                } finally {
                                    proxyPermits.release();
                                }
                            });
                            worker.setDaemon(true);
                            worker.start();
                        } catch (IOException failure) {
                            break;
                        }
                    }
                }, "candy-js-proxy-lan");
                thread.setDaemon(true);
                thread.start();
                return "{\"base\":\"" + instance.proxyLanBase
                        + "\",\"token\":\"" + instance.proxyToken + "\"}";
            } catch (IOException failure) {
                return "";
            }
        }
    }

    private void serveProxy(Instance instance, java.net.Socket client,
                            String siteId,
                            String scriptPath, String ext) {
        try (java.net.Socket socket = client) {
            socket.setSoTimeout(30_000);
            java.io.InputStream input =
                    new java.io.BufferedInputStream(socket.getInputStream());
            String head = readHttpHead(input);
            if (head == null) return;
            String[] lines = head.split("\r\n");
            String[] requestLine = lines[0].split(" ");
            String method = requestLine.length > 0 ? requestLine[0] : "GET";
            String target = requestLine.length > 1 ? requestLine[1] : "/";
            java.util.LinkedHashMap<String, String> params =
                    new java.util.LinkedHashMap<>();
            int queryAt = target.indexOf('?');
            if (queryAt >= 0) {
                parseForm(target.substring(queryAt + 1), params);
            }
            java.util.LinkedHashMap<String, String> headers =
                    new java.util.LinkedHashMap<>();
            int contentLength = 0;
            String contentType = "";
            for (int i = 1; i < lines.length; i++) {
                int colon = lines[i].indexOf(':');
                if (colon <= 0) continue;
                String name = lines[i].substring(0, colon).trim();
                String value = lines[i].substring(colon + 1).trim();
                headers.put(name, value);
                if (name.equalsIgnoreCase("Content-Length")) {
                    try {
                        contentLength = Integer.parseInt(value);
                    } catch (NumberFormatException ignored) {
                        contentLength = 0;
                    }
                } else if (name.equalsIgnoreCase("Content-Type")) {
                    contentType = value;
                }
            }
            if ("POST".equalsIgnoreCase(method) && contentLength > 0) {
                byte[] body = readFully(input,
                        Math.min(contentLength, 4 << 20));
                if (contentType.startsWith(
                        "application/x-www-form-urlencoded")) {
                    parseForm(new String(body, StandardCharsets.UTF_8),
                            params);
                } else if (body.length > 0) {
                    params.put("body",
                            new String(body, StandardCharsets.UTF_8));
                }
            }
            // 非回环（局域网投屏）：只接受私网来源+令牌+本站 siteKey。
            java.net.InetAddress remote = socket.getInetAddress();
            if (remote != null && !remote.isLoopbackAddress()) {
                String token = instance.proxyToken;
                boolean allowed = remote.isSiteLocalAddress()
                        && token != null && !token.isEmpty()
                        && java.security.MessageDigest.isEqual(
                                token.getBytes(StandardCharsets.UTF_8),
                                params.getOrDefault("__cvToken", "")
                                        .getBytes(StandardCharsets.UTF_8))
                        && (siteId == null || siteId.isEmpty()
                                || siteId.equals(params.get("siteKey")));
                if (!allowed) {
                    writeProxyResponse(socket, 403, "text/plain",
                            new byte[0], null, method, null);
                    return;
                }
            }
            params.remove("__cvToken");
            // headers 后覆盖 query（Range/User-Agent 透传，同 Go/Python）。
            params.putAll(headers);
            params.putIfAbsent("do", "js");
            if (siteId != null && !siteId.isEmpty()) {
                params.putIfAbsent("siteKey", siteId);
            }
            com.google.gson.JsonArray args = new com.google.gson.JsonArray();
            com.google.gson.JsonObject paramJson =
                    new com.google.gson.JsonObject();
            for (java.util.Map.Entry<String, String> entry
                    : params.entrySet()) {
                paramJson.addProperty(entry.getKey(), entry.getValue());
            }
            args.add(paramJson);
            String resultJson;
            // 代理分发自带 30s deadline：proxy 入口死循环同样
            // 被指令观察打断，不占住代理工作线程。
            SpiderDeadline.set(System.currentTimeMillis() + 30_000L);
            try {
                resultJson = call(siteId, scriptPath, ext, "proxy",
                        args.toString());
            } catch (SpiderRuntimeException failure) {
                writeProxyResponse(socket, 502, "text/plain",
                        ("spider proxy failed: " + failure.getMessage())
                                .getBytes(StandardCharsets.UTF_8),
                        null, method, null);
                return;
            } finally {
                SpiderDeadline.clear();
            }
            com.google.gson.JsonObject result =
                    com.google.gson.JsonParser.parseString(resultJson)
                            .getAsJsonObject();
            int status = result.has("status")
                    ? result.get("status").getAsInt() : 200;
            if (status < 100 || status > 599) status = 200;
            String mime = result.has("mime")
                    ? result.get("mime").getAsString()
                    : "application/octet-stream";
            byte[] body;
            if (result.has("bodyBase64")
                    && !result.get("bodyBase64").getAsString().isEmpty()) {
                body = android.util.Base64.decode(
                        result.get("bodyBase64").getAsString(),
                        android.util.Base64.DEFAULT);
            } else {
                body = (result.has("body")
                        ? result.get("body").getAsString() : "")
                        .getBytes(StandardCharsets.UTF_8);
            }
            java.util.LinkedHashMap<String, java.util.List<String>> extra =
                    new java.util.LinkedHashMap<>();
            boolean hasContentRange = false;
            if (result.has("headers")
                    && result.get("headers").isJsonObject()) {
                for (java.util.Map.Entry<String,
                        com.google.gson.JsonElement> entry
                        : result.getAsJsonObject("headers").entrySet()) {
                    String lower = entry.getKey()
                            .toLowerCase(java.util.Locale.ROOT);
                    if (lower.equals("content-length")
                            || lower.equals("transfer-encoding")
                            || lower.equals("content-type")) {
                        continue;
                    }
                    if (lower.equals("content-range")) {
                        hasContentRange = true;
                    }
                    java.util.List<String> values =
                            new java.util.ArrayList<>();
                    if (entry.getValue().isJsonArray()) {
                        for (com.google.gson.JsonElement value
                                : entry.getValue().getAsJsonArray()) {
                            values.add(value.getAsString());
                        }
                    } else {
                        values.add(entry.getValue().getAsString());
                    }
                    extra.put(entry.getKey(), values);
                }
            }
            writeProxyResponse(socket, status, mime, body, extra, method,
                    hasContentRange ? null : headers.get("Range"));
        } catch (IOException | RuntimeException ignored) {
            // 单请求失败不拖垮代理服务。
        }
    }

    private static String readHttpHead(java.io.InputStream input)
            throws IOException {
        java.io.ByteArrayOutputStream buffer =
                new java.io.ByteArrayOutputStream();
        int matched = 0;
        int value;
        while ((value = input.read()) >= 0) {
            buffer.write(value);
            if (buffer.size() > 65536) return null;
            if ((matched == 0 || matched == 2) && value == '\r') {
                matched++;
            } else if ((matched == 1 || matched == 3) && value == '\n') {
                matched++;
                if (matched == 4) {
                    return buffer.toString(StandardCharsets.UTF_8.name());
                }
            } else {
                matched = value == '\r' ? 1 : 0;
            }
        }
        return null;
    }

    private static byte[] readFully(java.io.InputStream input, int length)
            throws IOException {
        byte[] body = new byte[length];
        int offset = 0;
        while (offset < length) {
            int read = input.read(body, offset, length - offset);
            if (read < 0) break;
            offset += read;
        }
        return offset == length ? body : Arrays.copyOf(body, offset);
    }

    private static void parseForm(
            String text, java.util.Map<String, String> params) {
        for (String pair : text.split("&")) {
            if (pair.isEmpty()) continue;
            int equals = pair.indexOf('=');
            try {
                String key = java.net.URLDecoder.decode(
                        equals >= 0 ? pair.substring(0, equals) : pair,
                        StandardCharsets.UTF_8.name());
                String value = equals >= 0
                        ? java.net.URLDecoder.decode(
                                pair.substring(equals + 1),
                                StandardCharsets.UTF_8.name())
                        : "";
                params.put(key, value);
            } catch (java.io.UnsupportedEncodingException ignored) {
                // UTF-8 恒可用。
            }
        }
    }

    /** 写代理响应；整段 body + Range 时本地切分回 206。 */
    private static void writeProxyResponse(
            java.net.Socket socket, int status, String mime, byte[] body,
            java.util.Map<String, java.util.List<String>> extra,
            String method, String range) throws IOException {
        long start = 0;
        long end = body.length - 1L;
        boolean partial = false;
        if (status == 200 && range != null && body.length > 0
                && range.startsWith("bytes=")) {
            String spec = range.substring(6).split(",")[0].trim();
            int dash = spec.indexOf('-');
            try {
                if (dash == 0) {
                    long suffix = Long.parseLong(spec.substring(1));
                    start = Math.max(0, body.length - suffix);
                } else if (dash > 0) {
                    start = Long.parseLong(spec.substring(0, dash));
                    if (dash + 1 < spec.length()) {
                        end = Long.parseLong(spec.substring(dash + 1));
                    }
                }
                if (start > body.length - 1L) {
                    status = 416;
                    start = 0;
                    end = -1;
                } else {
                    end = Math.min(end, body.length - 1L);
                    partial = true;
                    status = 206;
                }
            } catch (NumberFormatException ignored) {
                partial = false;
                start = 0;
                end = body.length - 1L;
            }
        }
        long length = Math.max(0, end - start + 1);
        StringBuilder head = new StringBuilder();
        head.append("HTTP/1.1 ").append(status).append(' ')
                .append(status == 206 ? "Partial Content"
                        : status == 416 ? "Range Not Satisfiable"
                        : status == 502 ? "Bad Gateway" : "OK")
                .append("\r\n");
        head.append("Content-Type: ").append(mime).append("\r\n");
        head.append("Accept-Ranges: bytes\r\n");
        if (partial) {
            head.append("Content-Range: bytes ").append(start)
                    .append('-').append(end).append('/')
                    .append(body.length).append("\r\n");
        } else if (status == 416) {
            head.append("Content-Range: bytes */")
                    .append(body.length).append("\r\n");
        }
        if (extra != null) {
            for (java.util.Map.Entry<String, java.util.List<String>> entry
                    : extra.entrySet()) {
                for (String value : entry.getValue()) {
                    head.append(entry.getKey()).append(": ")
                            .append(value.replace("\r", "").replace("\n", ""))
                            .append("\r\n");
                }
            }
        }
        head.append("Content-Length: ").append(length).append("\r\n");
        head.append("Connection: close\r\n\r\n");
        java.io.OutputStream output = socket.getOutputStream();
        output.write(head.toString().getBytes(StandardCharsets.UTF_8));
        if (!"HEAD".equalsIgnoreCase(method) && length > 0) {
            output.write(body, (int) start, (int) length);
        }
        output.flush();
    }

    // ---- Rhino 上下文与 Promise pump ----

    private org.mozilla.javascript.Context enterContext() {
        installContextFactory();
        org.mozilla.javascript.Context cx =
                org.mozilla.javascript.Context.enter();
        cx.setInstructionObserverThreshold(INSTRUCTION_THRESHOLD);
        // 解释模式：安卓不能生成 JVM 字节码；ES6 语言版本开
        // let/const、箭头、模板字符串、Promise 等已支持语法。
        cx.setOptimizationLevel(-1);
        cx.setLanguageVersion(
                org.mozilla.javascript.Context.VERSION_ES6);
        cx.setClassShutter(new ClassShutter() {
            @Override
            public boolean visibleToScripts(String className) {
                return className.equals(JsHost.class.getName());
            }
        });
        return cx;
    }

    private Script shimScript(org.mozilla.javascript.Context cx)
            throws SpiderRuntimeException {
        Script script = shimScript;
        if (script != null) return script;
        synchronized (JsSpiderEngine.class) {
            script = shimScript;
            if (script != null) return script;
            String source;
            try (InputStream input = appContext.getAssets().open(SHIM_ASSET);
                 ByteArrayOutputStream buffer = new ByteArrayOutputStream()) {
                byte[] chunk = new byte[8192];
                int read;
                while ((read = input.read(chunk)) > 0) {
                    buffer.write(chunk, 0, read);
                }
                source = buffer.toString(StandardCharsets.UTF_8.name());
            } catch (IOException failure) {
                throw new SpiderRuntimeException("spider_dependency",
                        "JS 引擎 shim 资源缺失（" + SHIM_ASSET + "）："
                                + failure.getMessage());
            }
            script = cx.compileString(source, SHIM_ASSET, 1, null);
            shimScript = script;
            return script;
        }
    }

    /**
     * 等 Promise marker 落定：跑微任务 + 到期定时器。
     * 无定时器且微任务已排空仍 pending，说明它在等同步模型里
     * 不存在的异步来源，直接报超时而非空转到上限。
     */
    private void pump(org.mozilla.javascript.Context cx, Scriptable scope,
                      Scriptable marker) throws SpiderRuntimeException {
        long deadline = System.currentTimeMillis() + PUMP_TIMEOUT_MS;
        long spiderDeadline = SpiderDeadline.deadlineMs();
        if (spiderDeadline > 0L) {
            deadline = Math.min(deadline, spiderDeadline);
        }
        while (isPending(marker)) {
            if (Thread.currentThread().isInterrupted()) {
                throw new SpiderRuntimeException("spider_timeout",
                        "JS 爬虫调用已中断（超时）");
            }
            cx.processMicrotasks();
            if (!isPending(marker)) break;
            long remaining = deadline - System.currentTimeMillis();
            if (remaining <= 0) {
                throw new SpiderRuntimeException("spider_timeout",
                        "JS 爬虫 Promise 未在 "
                                + (PUMP_TIMEOUT_MS / 1000) + " 秒内落定");
            }
            Function pumpFn = function(scope, "__catvodPumpTimers");
            // 定时器等待切小片，WebSocket 事件才能及时投递。
            Object timersLeft = pumpFn.call(cx, scope, scope,
                    new Object[]{(double) Math.min(remaining, 50)});
            cx.processMicrotasks();
            Object wsActive = function(scope, "__catvodPumpWs")
                    .call(cx, scope, scope, new Object[0]);
            cx.processMicrotasks();
            if (isPending(marker)
                    && timersLeft instanceof Number
                    && ((Number) timersLeft).intValue() == 0
                    && !(wsActive instanceof Number
                            && ((Number) wsActive).intValue() > 0)) {
                throw new SpiderRuntimeException("spider_timeout",
                        "JS 爬虫 Promise 无可等待的定时器/微任务（同步引擎不支持真异步）");
            }
        }
    }

    private boolean isPending(Scriptable marker) {
        Object pending = ScriptableObject.getProperty(marker, "__pending");
        return Boolean.TRUE.equals(pending);
    }

    private void checkMarkerError(Scriptable marker)
            throws SpiderRuntimeException {
        Object error = ScriptableObject.getProperty(marker, "__error");
        if (error instanceof String && !((String) error).isEmpty()) {
            throw new SpiderRuntimeException("spider_error",
                    "JS 爬虫初始化失败：" + trim((String) error));
        }
    }

    private Function function(Scriptable scope, String name) {
        Object value = ScriptableObject.getProperty(scope, name);
        return (Function) value;
    }

    // ---- 异常收敛 ----

    private SpiderRuntimeException mapFailure(RhinoException failure) {
        String message;
        if (failure instanceof WrappedException
                && ((WrappedException) failure).getWrappedException() != null) {
            Throwable cause =
                    ((WrappedException) failure).getWrappedException();
            message = cause.getMessage() != null
                    ? cause.getMessage() : cause.toString();
        } else if (failure instanceof EvaluatorException) {
            return new SpiderRuntimeException("spider_invalid",
                    "JS 脚本语法错误（第 " + failure.lineNumber() + " 行）："
                            + trim(failure.details()));
        } else {
            message = failure.details();
            if (message == null || message.isEmpty()) {
                message = failure.getMessage();
            }
        }
        message = trim(message);
        if (message.contains("未实现方法")) {
            return new SpiderRuntimeException("spider_method", message);
        }
        if (message.contains("未默认导出") || message.contains("未实现入口")) {
            return new SpiderRuntimeException("spider_invalid", message);
        }
        String location = failure.lineNumber() > 0
                ? "（第 " + failure.lineNumber() + " 行）" : "";
        return new SpiderRuntimeException("spider_error",
                "JS 爬虫执行失败" + location + "：" + message);
    }

    private static String trim(String text) {
        if (text == null) return "";
        String trimmed = text.trim();
        return trimmed.length() > 300
                ? trimmed.substring(0, 300) : trimmed;
    }
}
