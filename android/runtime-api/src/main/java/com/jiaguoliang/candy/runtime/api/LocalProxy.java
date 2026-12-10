package com.jiaguoliang.candy.runtime.api;

import android.content.Context;
import android.os.Environment;
import android.util.Log;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Function;

/**
 * 宿主本地代理服务（自写，兼容 FongMi/TVBox 的 9978 约定）：
 * 许多 csp_* jar 的 playerContent 返回
 * http://127.0.0.1:9978/proxy?do=... 形式的播放地址，靠宿主把请求
 * 分发回该爬虫的 proxy(params) 方法拿到真实分片/直链；配置里的
 * wallpaper/danmaku 以及 ext 里的 cookie 文件也走 9978 的 /proxy 与
 * /file。糖果此前没有这个服务，这类站点能出详情但播不了。
 *
 * 路由：
 *  - GET/HEAD /proxy?do=...：按参数 Map 分发给已注册爬虫实例的
 *    proxy(Map)，最近一次 playerContent 的实例优先，其余按注册
 *    逆序兜底，第一个返回非空结果的胜出。爬虫返回
 *    Object[]{状态码, Content-Type, InputStream/byte[]/String[, 头 Map]}。
 *  - GET/HEAD /file/<相对路径>：依次在外部存储根、App files、cache
 *    下找文件并回送（支持 Range），如 /file/TVBox/bili_cookie.txt。
 *    路径规范化后必须仍在候选根目录内，防 ../ 穿越。
 *  - do=appSignature/appName/packageName 等身份查询与
 *    SpiderCompatContext 的白名单呈现同一口径（jar 内 Go 代理会问）。
 *
 * 本类放在 runtime-api：该库在模块 DexClassLoader 里父优先，
 * 宿主与 jar/Python 模块共用同一份注册表与服务，不会因各引擎
 * 副本不同而抢 9978 端口、互相看不见已注册爬虫。catvod 侧
 * com.github.catvod.net.LocalProxy 只是委托壳，jar 爬虫面不变。
 * Python 爬虫经 registerProxyHandler 接入（do=py 优先分发）。
 *
 * 监听 0.0.0.0，端口从 9978 起逐个试到 9998（与参考宿主
 * Server 一致）：9978 被占（真 FongMi 在跑）时换下一个，
 * getAddress/getPort 返回实际端口，jar 拼的地址才指回本服务，
 * 而不是指到占用方。代价是局域网内可读 /file 下外部存储
 * 文件，与 FongMi 行为相同。
 *
 * 路由补充（对照参考宿主 server/process）：
 *  - /cache?do=get/set/del&rule=&key=&value=：爬虫跨进程缓存，
 *    落同一份 SharedPreferences（cache_<rule>_<key>）。
 *  - /proxy 参数合并请求头（参考宿主 params.putAll(headers)），
 *    部分 jar 靠 header 里的 range/cookie 分发。
 *  - jar 静态入口 com.github.catvod.spider.Proxy.proxy(Map)
 *    经 registerStaticProxyHandler 接入（最近 jar 优先），
 *    与实例 proxy 同等分发；siteKey 参数命中实例时该实例优先。
 */
public final class LocalProxy {

    public static final int PORT = 9978;

    // 与 SpiderCompatContext / GoProxyCompatServer 同一兼容呈现口径。
    private static final String COMPAT_PACKAGE = "com.fongmi.android.tv";
    private static final String COMPAT_LABEL = "影视";
    private static final String COMPAT_SIGNATURE = "U36Xil5JeJDMqa1ITLif24wiZOI=";

    private static final LocalProxy INSTANCE = new LocalProxy();

    /** 已注册爬虫实例，队首为最近播放的（proxy 路由优先）。 */
    private final List<Object> spiders =
            Collections.synchronizedList(new ArrayList<>());

    /** 外部引擎（Python 等）的 proxy 处理器，返回同爬虫约定。 */
    private final List<Function<Map<String, String>, Object[]>>
            proxyHandlers = Collections.synchronizedList(new ArrayList<>());

    /** jar 静态 Proxy.proxy 处理器，队首为最近 jar。 */
    private final List<Function<Map<String, String>, Object[]>>
            staticProxyHandlers =
            Collections.synchronizedList(new ArrayList<>());

    /** /file 候选根（各引擎 start 时的 files/cache 目录累积）。 */
    private final List<File> fileRoots =
            Collections.synchronizedList(new ArrayList<>());

    private ServerSocket server;
    private ExecutorService executor;
    private volatile boolean running;
    private volatile int port = PORT;
    private volatile Context appContext;

    private LocalProxy() {
    }

    /** 引擎 init 时启动（幂等）；context 的 files/cache 进 /file 根。 */
    public static void start(Context context) {
        if (context != null) {
            INSTANCE.appContext = context.getApplicationContext();
            INSTANCE.addFileRootLocked(context.getFilesDir());
            INSTANCE.addFileRootLocked(context.getCacheDir());
        }
        INSTANCE.startLocked();
    }

    /** 追加 /file 候选根（如 catvod Path 的 files/cache）。 */
    public static void addFileRoot(File dir) {
        INSTANCE.addFileRootLocked(dir);
    }

    private void addFileRootLocked(File dir) {
        if (dir == null) return;
        synchronized (fileRoots) {
            for (File existing : fileRoots) {
                if (existing.equals(dir)) return;
            }
            fileRoots.add(dir);
        }
    }

    public static void stop() {
        INSTANCE.stopLocked();
    }

    public static boolean isRunning() {
        return INSTANCE.running;
    }

    /** 注册已 init 的爬虫实例（同一实例不重复注册）。 */
    public static void registerSpider(Object spider) {
        if (spider == null) return;
        synchronized (INSTANCE.spiders) {
            for (Object existing : INSTANCE.spiders) {
                if (existing == spider) return;
            }
            INSTANCE.spiders.add(spider);
        }
    }

    /** playerContent 后调用：把该实例提到路由队首。 */
    public static void touchSpider(Object spider) {
        if (spider == null) return;
        synchronized (INSTANCE.spiders) {
            INSTANCE.spiders.remove(spider);
            INSTANCE.spiders.add(0, spider);
        }
    }

    /** 注册外部引擎 proxy 处理器（同一处理器不重复注册）。 */
    public static void registerProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        if (handler == null) return;
        synchronized (INSTANCE.proxyHandlers) {
            for (Function<Map<String, String>, Object[]> existing
                    : INSTANCE.proxyHandlers) {
                if (existing == handler) return;
            }
            INSTANCE.proxyHandlers.add(handler);
        }
    }

    public static void unregisterProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        if (handler == null) return;
        synchronized (INSTANCE.proxyHandlers) {
            INSTANCE.proxyHandlers.removeIf(existing -> existing == handler);
        }
    }

    /** 注册 jar 静态 Proxy.proxy 处理器（同一处理器不重复注册）。 */
    public static void registerStaticProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        if (handler == null) return;
        synchronized (INSTANCE.staticProxyHandlers) {
            for (Function<Map<String, String>, Object[]> existing
                    : INSTANCE.staticProxyHandlers) {
                if (existing == handler) return;
            }
            INSTANCE.staticProxyHandlers.add(handler);
        }
    }

    /** 最近使用的 jar 静态处理器提到队首（playerContent 后）。 */
    public static void touchStaticProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        if (handler == null) return;
        synchronized (INSTANCE.staticProxyHandlers) {
            INSTANCE.staticProxyHandlers.remove(handler);
            INSTANCE.staticProxyHandlers.add(0, handler);
        }
    }

    /** SpiderApi.getAddress：local=true 回环，false 局域网地址。 */
    public static String getAddress(boolean local) {
        int actual = INSTANCE.port;
        if (local) return "http://127.0.0.1:" + actual;
        String lan = lanAddress();
        return "http://" + (lan == null ? "127.0.0.1" : lan) + ":" + actual;
    }

    public static String getPort() {
        return String.valueOf(INSTANCE.port);
    }

    /** 实际监听端口（9978 被占时顺延，见类注释）。 */
    public static int getPortInt() {
        return INSTANCE.port;
    }

    private static String lanAddress() {
        try {
            Enumeration<NetworkInterface> interfaces =
                    NetworkInterface.getNetworkInterfaces();
            while (interfaces.hasMoreElements()) {
                NetworkInterface iface = interfaces.nextElement();
                if (!iface.isUp() || iface.isLoopback()) continue;
                Enumeration<InetAddress> addresses = iface.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address
                            && address.isSiteLocalAddress()) {
                        return address.getHostAddress();
                    }
                }
            }
        } catch (Exception ignored) {
        }
        return null;
    }

    private synchronized void startLocked() {
        if (running) return;
        // 9978 起逐个试（参考宿主 Server 同口径）：被真 FongMi
        // 占时换端口继续服务，getAddress 返回实际端口。
        for (int candidate = PORT; candidate < PORT + 21; candidate++) {
            try {
                server = new ServerSocket(candidate, 64);
                port = candidate;
                break;
            } catch (IOException failure) {
                server = null;
            }
        }
        if (server == null) {
            Log.w("LocalProxy", "9978-9998 all bind failed");
            return;
        }
        running = true;
        executor = Executors.newCachedThreadPool(runnable -> {
            Thread thread = new Thread(runnable, "guoapp-local-proxy");
            thread.setDaemon(true);
            return thread;
        });
        Thread accept = new Thread(this::acceptLoop, "guoapp-local-proxy-accept");
        accept.setDaemon(true);
        accept.start();
    }

    private synchronized void stopLocked() {
        running = false;
        if (server != null) {
            try {
                server.close();
            } catch (IOException ignored) {
            }
            server = null;
        }
        if (executor != null) {
            executor.shutdownNow();
            executor = null;
        }
    }

    private void acceptLoop() {
        while (running) {
            try {
                Socket socket = server.accept();
                ExecutorService pool = executor;
                if (pool == null) {
                    socket.close();
                    return;
                }
                pool.execute(() -> handle(socket));
            } catch (IOException failure) {
                return;
            }
        }
    }

    private void handle(Socket socket) {
        try (Socket client = socket) {
            // 播放分片是长连接，超时放宽；请求头阶段靠读行自然结束。
            client.setSoTimeout(120_000);
            InputStream in = new BufferedInputStream(client.getInputStream());
            String requestLine = readLine(in);
            if (requestLine == null) return;
            Map<String, String> headers = new HashMap<>();
            String line;
            while ((line = readLine(in)) != null && !line.isEmpty()) {
                int colon = line.indexOf(':');
                if (colon > 0) {
                    headers.put(line.substring(0, colon).trim().toLowerCase(),
                            line.substring(colon + 1).trim());
                }
            }
            String[] parts = requestLine.split(" ");
            if (parts.length < 2) return;
            String method = parts[0];
            String target = parts[1];
            OutputStream out = new BufferedOutputStream(client.getOutputStream());
            boolean headOnly = "HEAD".equals(method);
            if (!"GET".equals(method) && !headOnly
                    && !"POST".equals(method)) {
                writeText(out, 405, "text/plain; charset=utf-8", "", headOnly);
                return;
            }
            Map<String, String> bodyParams = new HashMap<>();
            if ("POST".equals(method)) {
                bodyParams = parseQuery(readBody(in, headers));
            }
            String path = target;
            String query = "";
            int mark = target.indexOf('?');
            if (mark >= 0) {
                path = target.substring(0, mark);
                query = target.substring(mark + 1);
            }
            if (path.equals("/proxy")) {
                Map<String, String> params = parseQuery(query);
                // 参考宿主把请求头与表单参数一并给爬虫 proxy，
                // 部分 jar 靠 header 的 range/cookie 分发；不覆盖
                // query 已有参数。
                for (Map.Entry<String, String> entry : bodyParams.entrySet()) {
                    params.putIfAbsent(entry.getKey(), entry.getValue());
                }
                for (Map.Entry<String, String> entry : headers.entrySet()) {
                    params.putIfAbsent(entry.getKey(), entry.getValue());
                }
                handleProxy(out, params, headOnly);
            } else if (path.equals("/cache")) {
                Map<String, String> params = parseQuery(query);
                for (Map.Entry<String, String> entry : bodyParams.entrySet()) {
                    params.putIfAbsent(entry.getKey(), entry.getValue());
                }
                handleCache(out, params, headOnly);
            } else if (path.startsWith("/file/")) {
                handleFile(out, decode(path.substring("/file/".length())),
                        headers.get("range"), headOnly);
            } else if (path.equals("/") || path.isEmpty()) {
                writeText(out, 200, "text/plain; charset=utf-8", "ok", headOnly);
            } else {
                writeText(out, 404, "text/plain; charset=utf-8", "", headOnly);
            }
            out.flush();
        } catch (IOException ignored) {
            // 单连接失败（播放器断开等）不影响服务。
        }
    }

    private void handleProxy(OutputStream out, Map<String, String> params,
                             boolean headOnly) throws IOException {
        String action = params.get("do");
        String identity = identityFor(action);
        if (identity != null) {
            writeText(out, 200, "text/plain; charset=utf-8", identity, headOnly);
            return;
        }
        Object[] result = dispatchProxy(params);
        if (result == null || result.length < 3) {
            writeText(out, 404, "text/plain; charset=utf-8", "", headOnly);
            return;
        }
        int code = result[0] instanceof Number
                ? ((Number) result[0]).intValue() : 200;
        String type = result[1] == null
                ? "application/octet-stream" : result[1].toString();
        Map<String, String> extra = new HashMap<>();
        if (result.length > 3 && result[3] instanceof Map) {
            for (Map.Entry<?, ?> entry : ((Map<?, ?>) result[3]).entrySet()) {
                if (entry.getKey() != null && entry.getValue() != null) {
                    extra.put(entry.getKey().toString(),
                            entry.getValue().toString());
                }
            }
        }
        Object body = result[2];
        if (body instanceof InputStream) {
            // 长度未知，Connection: close 收尾；Range 不处理，
            // 播放器按 200 全量流也能播（分片多为短流）。
            writeHead(out, code, type, -1, extra);
            if (!headOnly) copy((InputStream) body, out);
            closeQuietly((InputStream) body);
        } else if (body instanceof byte[]) {
            byte[] payload = (byte[]) body;
            writeHead(out, code, type, payload.length, extra);
            if (!headOnly) out.write(payload);
        } else {
            byte[] payload = (body == null ? "" : body.toString())
                    .getBytes(StandardCharsets.UTF_8);
            writeHead(out, code, type, payload.length, extra);
            if (!headOnly) out.write(payload);
        }
    }

    /**
     * 分发 /proxy：do=py/python（Python getProxyUrl 拼的）先试外部
     * 处理器，其余先试 jar 爬虫实例（队首最近播放优先），另一边
     * 兜底；首个返回非空 Object[] 的胜出。
     */
    private Object[] dispatchProxy(Map<String, String> params) {
        String action = params.get("do");
        boolean pythonFirst = "py".equals(action) || "python".equals(action);
        if (pythonFirst) {
            Object[] result = dispatchHandlers(params);
            if (result != null) return result;
            result = dispatchSpiders(params);
            return result != null ? result : dispatchStatic(params);
        }
        // siteKey 命中的实例优先（参考宿主 BaseLoader 同口径），
        // 其余实例、jar 静态 Proxy、外部处理器依次兜底。
        Object[] result = dispatchSpiders(params);
        if (result != null) return result;
        result = dispatchStatic(params);
        return result != null ? result : dispatchHandlers(params);
    }

    private Object[] dispatchStatic(Map<String, String> params) {
        List<Function<Map<String, String>, Object[]>> snapshot;
        synchronized (staticProxyHandlers) {
            snapshot = new ArrayList<>(staticProxyHandlers);
        }
        for (Function<Map<String, String>, Object[]> handler : snapshot) {
            try {
                Object[] value = handler.apply(new HashMap<>(params));
                if (isUsable(value)) return value;
            } catch (Throwable failure) {
                Log.w("LocalProxy", "static proxy failed", failure);
            }
        }
        return null;
    }

    /** 404 空正文视为不处理，继续试下一个（Guard 静态入口常用）。 */
    private static boolean isUsable(Object[] value) {
        if (value == null || value.length < 3) return false;
        if (value[0] instanceof Number
                && ((Number) value[0]).intValue() == 404) {
            Object body = value[2];
            if (body == null) return false;
            if (body instanceof byte[] && ((byte[]) body).length == 0) {
                return false;
            }
            if (body instanceof String && ((String) body).isEmpty()) {
                return false;
            }
        }
        return true;
    }

    private Object[] dispatchHandlers(Map<String, String> params) {
        List<Function<Map<String, String>, Object[]>> snapshot;
        synchronized (proxyHandlers) {
            snapshot = new ArrayList<>(proxyHandlers);
        }
        for (Function<Map<String, String>, Object[]> handler : snapshot) {
            try {
                Object[] value = handler.apply(new HashMap<>(params));
                if (isUsable(value)) return value;
            } catch (Throwable failure) {
                Log.w("LocalProxy", "proxy handler failed", failure);
            }
        }
        return null;
    }

    private Object[] dispatchSpiders(Map<String, String> params) {
        List<Object> snapshot;
        synchronized (spiders) {
            snapshot = new ArrayList<>(spiders);
        }
        String siteKey = params.get("siteKey");
        if (siteKey != null && !siteKey.isEmpty()) {
            snapshot.sort((left, right) -> Boolean.compare(
                    !siteKey.equals(siteKeyOf(left)),
                    !siteKey.equals(siteKeyOf(right))));
        }
        for (Object spider : snapshot) {
            Method method = findProxyMethod(spider.getClass());
            if (method == null) continue;
            try {
                // 不加实例锁：爬虫入口方法内部可能同步请求自己的
                // 9978 代理地址，加锁会自死锁。
                Object value = method.invoke(spider, new HashMap<>(params));
                if (value instanceof Object[]
                        && isUsable((Object[]) value)) {
                    return (Object[]) value;
                }
            } catch (InvocationTargetException e) {
                Log.w("LocalProxy", "spider proxy failed",
                        e.getTargetException() != null
                                ? e.getTargetException() : e);
            } catch (Throwable failure) {
                Log.w("LocalProxy", "spider proxy failed", failure);
            }
        }
        return null;
    }

    private static Method findProxyMethod(Class<?> clazz) {
        for (Class<?> current = clazz;
             current != null; current = current.getSuperclass()) {
            try {
                Method method = current.getDeclaredMethod("proxy", Map.class);
                method.setAccessible(true);
                return method;
            } catch (NoSuchMethodException ignored) {
            }
        }
        return null;
    }

    private static String identityFor(String action) {
        if (action == null) return null;
        switch (action) {
            case "appSignature":
            case "signature":
                return COMPAT_SIGNATURE;
            case "appName":
            case "appLabel":
            case "name":
                return COMPAT_LABEL;
            case "packageName":
            case "package":
            case "appPackage":
                return COMPAT_PACKAGE;
            default:
                return null;
        }
    }

    private static String siteKeyOf(Object spider) {
        for (Class<?> current = spider.getClass();
             current != null; current = current.getSuperclass()) {
            try {
                java.lang.reflect.Field field =
                        current.getDeclaredField("siteKey");
                field.setAccessible(true);
                Object value = field.get(spider);
                return value == null ? null : value.toString();
            } catch (Throwable ignored) {
            }
        }
        return null;
    }

    /** /cache?do=get/set/del&rule=&key=&value=（参考宿主 Cache）。 */
    private void handleCache(OutputStream out, Map<String, String> params,
                             boolean headOnly) throws IOException {
        Context context = appContext;
        String action = params.get("do");
        String rule = params.get("rule");
        String key = "cache_"
                + (rule == null || rule.isEmpty() ? "" : rule + "_")
                + params.getOrDefault("key", "");
        if (context == null) {
            writeText(out, 200, "text/plain; charset=utf-8", "", headOnly);
            return;
        }
        android.content.SharedPreferences prefs =
                context.getSharedPreferences(
                        "guoapp_spider", Context.MODE_PRIVATE);
        if ("get".equals(action)) {
            writeText(out, 200, "text/plain; charset=utf-8",
                    prefs.getString(key, ""), headOnly);
            return;
        }
        if ("set".equals(action)) {
            prefs.edit().putString(key,
                    params.getOrDefault("value", "")).apply();
        } else if ("del".equals(action)) {
            prefs.edit().remove(key).apply();
        }
        writeText(out, 200, "text/plain; charset=utf-8", "ok", headOnly);
    }

    private static String readBody(InputStream in,
                                   Map<String, String> headers) {
        try {
            int length = Integer.parseInt(
                    headers.getOrDefault("content-length", "0"));
            if (length <= 0 || length > 1024 * 1024) return "";
            byte[] buffer = new byte[length];
            int offset = 0;
            while (offset < length) {
                int read = in.read(buffer, offset, length - offset);
                if (read < 0) break;
                offset += read;
            }
            return new String(buffer, 0, offset, StandardCharsets.UTF_8);
        } catch (Exception failure) {
            return "";
        }
    }

    private void handleFile(OutputStream out, String relative,
                            String range, boolean headOnly) throws IOException {
        File file = resolveFile(relative);
        if (file == null) {
            writeText(out, 404, "text/plain; charset=utf-8", "", headOnly);
            return;
        }
        long length = file.length();
        long start = 0;
        long end = length - 1;
        int code = 200;
        Map<String, String> extra = new HashMap<>();
        extra.put("Accept-Ranges", "bytes");
        long[] parsed = parseRange(range, length);
        if (parsed != null) {
            start = parsed[0];
            end = parsed[1];
            code = 206;
            extra.put("Content-Range",
                    "bytes " + start + "-" + end + "/" + length);
        }
        writeHead(out, code, mimeOf(file.getName()), end - start + 1, extra);
        if (headOnly || length == 0) return;
        try (RandomAccessFile raf = new RandomAccessFile(file, "r")) {
            raf.seek(start);
            byte[] buffer = new byte[64 * 1024];
            long remaining = end - start + 1;
            while (remaining > 0) {
                int read = raf.read(buffer, 0,
                        (int) Math.min(buffer.length, remaining));
                if (read < 0) break;
                out.write(buffer, 0, read);
                remaining -= read;
            }
        }
    }

    /** /file 相对路径依次在外部存储根与各引擎 files/cache 下解析。 */
    private static File resolveFile(String relative) {
        if (relative == null || relative.isEmpty()) return null;
        List<File> roots = new ArrayList<>();
        try {
            File external = Environment.getExternalStorageDirectory();
            if (external != null) roots.add(external);
        } catch (Throwable ignored) {
        }
        synchronized (INSTANCE.fileRoots) {
            roots.addAll(INSTANCE.fileRoots);
        }
        for (File root : roots) {
            try {
                File candidate = new File(root, relative);
                String rootPath = root.getCanonicalPath();
                String candidatePath = candidate.getCanonicalPath();
                if (!candidatePath.equals(rootPath)
                        && !candidatePath.startsWith(rootPath + File.separator)) {
                    continue;
                }
                if (candidate.isFile()) return candidate;
            } catch (IOException ignored) {
            }
        }
        return null;
    }

    private static long[] parseRange(String range, long length) {
        if (range == null || length <= 0) return null;
        try {
            String value = range.trim();
            if (!value.startsWith("bytes=")) return null;
            String spec = value.substring("bytes=".length()).split(",")[0].trim();
            int dash = spec.indexOf('-');
            if (dash < 0) return null;
            String from = spec.substring(0, dash).trim();
            String to = spec.substring(dash + 1).trim();
            long start;
            long end;
            if (from.isEmpty()) {
                long suffix = Long.parseLong(to);
                if (suffix <= 0) return null;
                start = Math.max(0, length - suffix);
                end = length - 1;
            } else {
                start = Long.parseLong(from);
                end = to.isEmpty() ? length - 1
                        : Math.min(Long.parseLong(to), length - 1);
            }
            if (start < 0 || start >= length || end < start) return null;
            return new long[]{start, end};
        } catch (NumberFormatException failure) {
            return null;
        }
    }

    private static String mimeOf(String name) {
        String lower = name == null ? "" : name.toLowerCase();
        if (lower.endsWith(".txt") || lower.endsWith(".log")) {
            return "text/plain; charset=utf-8";
        }
        if (lower.endsWith(".json")) return "application/json; charset=utf-8";
        if (lower.endsWith(".m3u8")) return "application/vnd.apple.mpegurl";
        if (lower.endsWith(".mp4")) return "video/mp4";
        if (lower.endsWith(".mkv")) return "video/x-matroska";
        if (lower.endsWith(".mp3")) return "audio/mpeg";
        if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) return "image/jpeg";
        if (lower.endsWith(".png")) return "image/png";
        if (lower.endsWith(".vtt")) return "text/vtt; charset=utf-8";
        if (lower.endsWith(".srt")) return "application/x-subrip; charset=utf-8";
        if (lower.endsWith(".ass") || lower.endsWith(".ssa")) {
            return "text/x-ssa; charset=utf-8";
        }
        return "application/octet-stream";
    }

    private static Map<String, String> parseQuery(String query) {
        Map<String, String> params = new HashMap<>();
        if (query == null || query.isEmpty()) return params;
        for (String pair : query.split("&")) {
            int eq = pair.indexOf('=');
            if (eq > 0) {
                params.put(decode(pair.substring(0, eq)),
                        decode(pair.substring(eq + 1)));
            } else if (!pair.isEmpty()) {
                params.put(decode(pair), "");
            }
        }
        return params;
    }

    private static String decode(String value) {
        try {
            return URLDecoder.decode(value, StandardCharsets.UTF_8.name());
        } catch (Exception failure) {
            return value;
        }
    }

    private static String readLine(InputStream in) throws IOException {
        StringBuilder builder = new StringBuilder();
        int c;
        boolean any = false;
        while ((c = in.read()) >= 0) {
            any = true;
            if (c == '\n') break;
            if (c != '\r') builder.append((char) c);
            if (builder.length() > 8192) break;
        }
        return any ? builder.toString() : null;
    }

    private static void copy(InputStream in, OutputStream out) throws IOException {
        byte[] buffer = new byte[64 * 1024];
        int read;
        while ((read = in.read(buffer)) >= 0) {
            out.write(buffer, 0, read);
        }
    }

    private static void closeQuietly(InputStream in) {
        try {
            in.close();
        } catch (IOException ignored) {
        }
    }

    private void writeText(OutputStream out, int code, String type,
                           String body, boolean headOnly) throws IOException {
        byte[] payload = body.getBytes(StandardCharsets.UTF_8);
        writeHead(out, code, type, payload.length, null);
        if (!headOnly) out.write(payload);
    }

    private void writeHead(OutputStream out, int code, String type,
                           long length, Map<String, String> extra)
            throws IOException {
        StringBuilder head = new StringBuilder();
        head.append("HTTP/1.1 ").append(code).append(' ')
                .append(reasonOf(code)).append("\r\n");
        head.append("Content-Type: ").append(type).append("\r\n");
        if (length >= 0) {
            head.append("Content-Length: ").append(length).append("\r\n");
        }
        if (extra != null) {
            for (Map.Entry<String, String> entry : extra.entrySet()) {
                head.append(entry.getKey()).append(": ")
                        .append(entry.getValue()).append("\r\n");
            }
        }
        head.append("Connection: close\r\n\r\n");
        out.write(head.toString().getBytes(StandardCharsets.UTF_8));
    }

    private static String reasonOf(int code) {
        switch (code) {
            case 200: return "OK";
            case 206: return "Partial Content";
            case 301: return "Moved Permanently";
            case 302: return "Found";
            case 400: return "Bad Request";
            case 403: return "Forbidden";
            case 404: return "Not Found";
            case 405: return "Method Not Allowed";
            case 416: return "Range Not Satisfiable";
            case 500: return "Internal Server Error";
            default: return "OK";
        }
    }
}
