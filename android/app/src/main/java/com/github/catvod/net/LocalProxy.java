package com.github.catvod.net;

import android.content.Context;
import android.os.Environment;

import com.github.catvod.crawler.SpiderDebug;
import com.github.catvod.utils.Path;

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
 * 监听 0.0.0.0:9978（与参考宿主一致，getAddress(false) 的局域网
 * 地址要能被投屏/遥控端访问）；代价是局域网内可读 /file 下外部
 * 存储文件，与 FongMi 行为相同。端口被占（真 FongMi 在跑）时
 * 静默放弃启动，getAddress 仍返回 9978 地址，由占用方服务。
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

    private ServerSocket server;
    private ExecutorService executor;
    private volatile boolean running;

    private LocalProxy() {
    }

    /** 引擎 init 时启动（幂等）；context 只用于初始化 Path 兜底。 */
    public static void start(Context context) {
        if (context != null) Path.init(context);
        INSTANCE.startLocked();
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

    /** SpiderApi.getAddress：local=true 回环，false 局域网地址。 */
    public static String getAddress(boolean local) {
        if (local) return "http://127.0.0.1:" + PORT;
        String lan = lanAddress();
        return "http://" + (lan == null ? "127.0.0.1" : lan) + ":" + PORT;
    }

    public static String getPort() {
        return String.valueOf(PORT);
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
        try {
            server = new ServerSocket(PORT, 64);
        } catch (IOException failure) {
            // 端口被占：多半已有真宿主代理在跑，静默放弃。
            SpiderDebug.log("LocalProxy 9978 bind failed: " + failure);
            server = null;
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
            if (!"GET".equals(method) && !headOnly) {
                writeText(out, 405, "text/plain; charset=utf-8", "", headOnly);
                return;
            }
            String path = target;
            String query = "";
            int mark = target.indexOf('?');
            if (mark >= 0) {
                path = target.substring(0, mark);
                query = target.substring(mark + 1);
            }
            if (path.equals("/proxy")) {
                handleProxy(out, parseQuery(query), headOnly);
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

    /** 逐个实例试 proxy(Map)，队首（最近播放）优先，首个非空胜出。 */
    private Object[] dispatchProxy(Map<String, String> params) {
        List<Object> snapshot;
        synchronized (spiders) {
            snapshot = new ArrayList<>(spiders);
        }
        for (Object spider : snapshot) {
            Method method = findProxyMethod(spider.getClass());
            if (method == null) continue;
            try {
                // 不加实例锁：爬虫入口方法内部可能同步请求自己的
                // 9978 代理地址，加锁会自死锁。
                Object value = method.invoke(spider, new HashMap<>(params));
                if (value instanceof Object[]) return (Object[]) value;
            } catch (InvocationTargetException e) {
                SpiderDebug.log(e.getTargetException() != null
                        ? e.getTargetException() : e);
            } catch (Throwable failure) {
                SpiderDebug.log(failure);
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

    /** /file 相对路径依次在外部存储根、App files、cache 下解析。 */
    private static File resolveFile(String relative) {
        if (relative == null || relative.isEmpty()) return null;
        List<File> roots = new ArrayList<>();
        try {
            File external = Environment.getExternalStorageDirectory();
            if (external != null) roots.add(external);
        } catch (Throwable ignored) {
        }
        roots.add(Path.files());
        roots.add(Path.cache());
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
