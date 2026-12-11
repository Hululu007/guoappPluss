package com.jiaguoliang.candy.runtime.jar;

import android.content.Context;

import com.github.catvod.crawler.Spider;
import com.github.catvod.spider.Proxy;
import com.github.catvod.utils.Notify;
import com.github.catvod.utils.Path;
import com.github.catvod.utils.Prefers;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jiaguoliang.candy.runtime.api.JarSpiderRuntime;
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import dalvik.system.DexClassLoader;

/**
 * Java jar 爬虫引擎（糖果自己的实现，机制参考 FongMi）：
 * DexClassLoader 加载配置 jar（父优先委托，宿主 API 面
 * com.github.catvod.* 统一到引擎一份），csp_X 定位
 * com.github.catvod.spider.X 子类，实例按站点缓存并 init(ext)，
 * 入口反射分发、返回 JSON 字符串。本地代理服务监听 9978
 * （被占时随机端口），/proxy 分发回爬虫 proxy(params)，
 * /file/ 服务本地导入包文件（成品包 ext 形态）。
 * 多 jar 共存：每个 jar 文件一个 ClassLoader，类互不污染。
 */
public class JarSpiderEngine implements JarSpiderRuntime {

    private static final String SPIDER_PACKAGE = "com.github.catvod.spider.";

    private final Gson gson = new Gson();
    private final Map<String, DexClassLoader> loaders = new ConcurrentHashMap<>();
    private final Map<String, Spider> instances = new ConcurrentHashMap<>();
    private final Map<String, String> instanceSiteKeys = new ConcurrentHashMap<>();
    private final ExecutorService proxyExecutor = Executors.newCachedThreadPool(runnable -> {
        Thread thread = new Thread(runnable, "guoapp-jar-proxy");
        thread.setDaemon(true);
        return thread;
    });

    private volatile Context context;
    private volatile ServerSocket proxyServer;
    private volatile boolean proxyRunning;

    @Override
    public void init(Context context) {
        this.context = context.getApplicationContext();
        Notify.init(this.context);
        Path.init(this.context);
        Prefers.init(this.context);
    }

    @Override
    public void validate(String siteId, String jarPath, String api, String ext)
            throws SpiderRuntimeException {
        instance(siteId, jarPath, api, ext);
    }

    @Override
    public String call(String siteId, String jarPath, String api, String ext,
                       String method, String argsJson) throws SpiderRuntimeException {
        Spider spider = instance(siteId, jarPath, api, ext);
        JsonArray args = parseArgs(argsJson);
        try {
            Object result = dispatch(spider, method, args);
            if (result == null) return "{}";
            if (result instanceof String) {
                String text = ((String) result).trim();
                return text.isEmpty() ? "{}" : text;
            }
            if (result instanceof Boolean || result instanceof Number) {
                JsonObject object = new JsonObject();
                if (result instanceof Boolean) {
                    object.addProperty("value", (Boolean) result);
                } else {
                    object.addProperty("value", ((Number) result).doubleValue());
                }
                return object.toString();
            }
            return gson.toJson(result);
        } catch (SpiderRuntimeException e) {
            throw e;
        } catch (Throwable e) {
            throw wrap(method, e);
        }
    }

    @Override
    public void dispose() {
        for (Spider spider : instances.values()) {
            try {
                spider.destroy();
            } catch (Throwable ignored) {
            }
        }
        instances.clear();
        instanceSiteKeys.clear();
        proxyRunning = false;
        ServerSocket server = proxyServer;
        proxyServer = null;
        if (server != null) {
            try {
                server.close();
            } catch (IOException ignored) {
            }
        }
    }

    // ------------------------------------------------------------ 实例

    private Spider instance(String siteId, String jarPath, String api, String ext)
            throws SpiderRuntimeException {
        String key = siteId + "|" + jarPath + "|" + api + "|" + ext.hashCode();
        Spider cached = instances.get(key);
        if (cached != null) return cached;
        synchronized (instances) {
            cached = instances.get(key);
            if (cached != null) return cached;
            Spider spider = create(jarPath, api, ext);
            spider.setSiteKey(siteId);
            instances.put(key, spider);
            instanceSiteKeys.put(key, siteId);
            ensureProxyServer();
            return spider;
        }
    }

    private Spider create(String jarPath, String api, String ext)
            throws SpiderRuntimeException {
        File jar = new File(jarPath);
        if (!jar.isFile() || jar.length() == 0) {
            throw new SpiderRuntimeException("spider_missing",
                    "jar 文件不存在，请重新导入该站点");
        }
        String className = api != null && api.startsWith("csp_")
                ? SPIDER_PACKAGE + api.substring(4) : api;
        DexClassLoader loader = loaderFor(jar);
        Class<?> clazz;
        try {
            clazz = loader.loadClass(className);
        } catch (Throwable e) {
            throw new SpiderRuntimeException("spider_class",
                    "jar 里找不到爬虫类 " + className + "，该站点与 jar 不匹配");
        }
        Object object;
        try {
            object = clazz.getDeclaredConstructor().newInstance();
        } catch (Throwable e) {
            throw wrap("init", e);
        }
        if (!(object instanceof Spider)) {
            throw new SpiderRuntimeException("spider_class",
                    className + " 不是 Spider 子类，无法运行");
        }
        Spider spider = (Spider) object;
        initJar(loader);
        try {
            initSpider(spider, ext == null ? "" : ext);
        } catch (Throwable e) {
            throw wrap("init", e);
        }
        return spider;
    }

    private DexClassLoader loaderFor(File jar) {
        return loaders.computeIfAbsent(jar.getAbsolutePath(), path -> {
            File optimized = new File(context.getCacheDir(), "jar-dex");
            //noinspection ResultOfMethodCallIgnored
            optimized.mkdirs();
            // 父优先：宿主 API 面（crawler/bean/utils/net/okhttp/gson）
            // 统一到引擎一份，jar 自带副本不另起一份类。
            return new DexClassLoader(path, optimized.getAbsolutePath(), null,
                    JarSpiderEngine.class.getClassLoader());
        });
    }

    /** jar 可选 Init 类：静态 init(Context) 做全局初始化，失败不阻断。 */
    private void initJar(DexClassLoader loader) {
        try {
            Class<?> init = loader.loadClass(SPIDER_PACKAGE + "Init");
            Method method = init.getMethod("init", Context.class);
            method.invoke(null, context);
        } catch (Throwable ignored) {
        }
    }

    private void initSpider(Spider spider, String ext) throws Exception {
        // 优先 init(Context, ext)，子类只覆写单参时走单参；
        // 基类双参默认只存 Context，子类覆写哪种都能接住。
        Class<?> clazz = spider.getClass();
        boolean overridesTwo = declares(clazz, "init", Context.class, String.class);
        boolean overridesOne = declares(clazz, "init", Context.class);
        if (overridesTwo || !overridesOne) {
            spider.init(context, ext);
        } else {
            spider.init(context);
        }
    }

    private boolean declares(Class<?> clazz, String name, Class<?>... params) {
        Class<?> current = clazz;
        while (current != null && current != Spider.class) {
            try {
                current.getDeclaredMethod(name, params);
                return true;
            } catch (NoSuchMethodException e) {
                current = current.getSuperclass();
            }
        }
        return false;
    }

    // ------------------------------------------------------------ 分发

    private Object dispatch(Spider spider, String method, JsonArray args) throws Exception {
        switch (method) {
            case "homeContent":
                return spider.homeContent(boolArg(args, 0, true));
            case "homeVideoContent":
                return spider.homeVideoContent();
            case "categoryContent":
                return spider.categoryContent(textArg(args, 0), textArg(args, 1),
                        boolArg(args, 2, true), extendArg(args, 3));
            case "detailContent":
                return spider.detailContent(listArg(args, 0));
            case "searchContent":
                return spider.searchContent(textArg(args, 0), boolArg(args, 1, false),
                        textArg(args, 2, "1"));
            case "playerContent":
                return spider.playerContent(textArg(args, 0), textArg(args, 1),
                        listArg(args, 2));
            case "liveContent":
                return spider.liveContent(textArg(args, 0));
            case "manualVideoCheck":
                return spider.manualVideoCheck();
            case "isVideoFormat":
                return spider.isVideoFormat(textArg(args, 0));
            case "action":
                return spider.action(textArg(args, 0));
            case "danmaku":
                return spider.danmaku(textArg(args, 0));
            case "destroy":
                spider.destroy();
                return "{}";
            default:
                throw new SpiderRuntimeException("spider_method",
                        "不支持的爬虫方法：" + method);
        }
    }

    private JsonArray parseArgs(String argsJson) {
        if (argsJson == null || argsJson.trim().isEmpty()) return new JsonArray();
        JsonElement element = JsonParser.parseString(argsJson);
        return element.isJsonArray() ? element.getAsJsonArray() : new JsonArray();
    }

    private String textArg(JsonArray args, int index) {
        return textArg(args, index, "");
    }

    private String textArg(JsonArray args, int index, String fallback) {
        if (index >= args.size() || args.get(index).isJsonNull()) return fallback;
        JsonElement element = args.get(index);
        return element.isJsonPrimitive() ? element.getAsString() : element.toString();
    }

    private boolean boolArg(JsonArray args, int index, boolean fallback) {
        if (index >= args.size() || !args.get(index).isJsonPrimitive()) return fallback;
        try {
            return args.get(index).getAsBoolean();
        } catch (Exception e) {
            return fallback;
        }
    }

    private List<String> listArg(JsonArray args, int index) {
        List<String> result = new ArrayList<>();
        if (index >= args.size()) return result;
        JsonElement element = args.get(index);
        if (element.isJsonArray()) {
            for (JsonElement item : element.getAsJsonArray()) {
                result.add(item.isJsonPrimitive() ? item.getAsString() : item.toString());
            }
        } else if (element.isJsonPrimitive()) {
            result.add(element.getAsString());
        }
        return result;
    }

    private HashMap<String, String> extendArg(JsonArray args, int index) {
        HashMap<String, String> result = new HashMap<>();
        if (index >= args.size() || !args.get(index).isJsonObject()) return result;
        for (Map.Entry<String, JsonElement> entry
                : args.get(index).getAsJsonObject().entrySet()) {
            JsonElement value = entry.getValue();
            result.put(entry.getKey(),
                    value.isJsonPrimitive() ? value.getAsString() : value.toString());
        }
        return result;
    }

    private SpiderRuntimeException wrap(String method, Throwable error) {
        Throwable cause = error;
        while (cause instanceof InvocationTargetException
                && ((InvocationTargetException) cause).getTargetException() != null) {
            cause = ((InvocationTargetException) cause).getTargetException();
        }
        String detail = cause.getMessage() == null ? ""
                : cause.getMessage().trim();
        if (detail.length() > 200) detail = detail.substring(0, 200);
        String suffix = detail.isEmpty() ? "" : "：" + detail;
        if (cause instanceof NoClassDefFoundError
                || cause instanceof ClassNotFoundException) {
            return new SpiderRuntimeException("spider_dependency",
                    "jar 爬虫缺少依赖类（" + cause.getClass().getSimpleName()
                            + "）" + suffix);
        }
        return new SpiderRuntimeException("spider_error",
                "jar 爬虫执行失败（" + method + "）" + suffix);
    }

    // ------------------------------------------------------------ 本地代理

    private synchronized void ensureProxyServer() {
        if (proxyRunning) return;
        ServerSocket server = null;
        try {
            server = new ServerSocket(9978, 50, InetAddress.getByName("127.0.0.1"));
        } catch (IOException ignored) {
            try {
                server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
            } catch (IOException e) {
                return;
            }
        }
        proxyServer = server;
        proxyRunning = true;
        Proxy.setPort(server.getLocalPort());
        ServerSocket listening = server;
        Thread thread = new Thread(() -> acceptLoop(listening), "guoapp-jar-proxy-accept");
        thread.setDaemon(true);
        thread.start();
    }

    private void acceptLoop(ServerSocket server) {
        while (proxyRunning) {
            try {
                Socket socket = server.accept();
                proxyExecutor.execute(() -> handleProxy(socket));
            } catch (IOException e) {
                if (!proxyRunning) return;
            }
        }
    }

    private void handleProxy(Socket socket) {
        try (socket) {
            socket.setSoTimeout(30000);
            InputStream input = socket.getInputStream();
            String head = readHead(input);
            if (head.isEmpty()) return;
            String[] lines = head.split("\r\n");
            String[] requestLine = lines[0].split(" ");
            if (requestLine.length < 2) return;
            String target = requestLine[1];
            Map<String, String> headers = new LinkedHashMap<>();
            int contentLength = 0;
            for (int i = 1; i < lines.length; i++) {
                int at = lines[i].indexOf(':');
                if (at <= 0) continue;
                String name = lines[i].substring(0, at).trim();
                String value = lines[i].substring(at + 1).trim();
                headers.put(name, value);
                if (name.equalsIgnoreCase("Content-Length")) {
                    try {
                        contentLength = Integer.parseInt(value);
                    } catch (NumberFormatException ignored) {
                    }
                }
            }
            byte[] body = contentLength > 0 ? readFully(input, contentLength) : new byte[0];
            OutputStream output = socket.getOutputStream();
            Map<String, String> params = new LinkedHashMap<>();
            int queryAt = target.indexOf('?');
            if (queryAt >= 0) parseParams(target.substring(queryAt + 1), params);
            // 令牌校验：Proxy.getUrl 生成的地址带随机令牌；无令牌
            // 或令牌错一律拒绝，防同机其他应用直连本地代理。
            if (!MessageDigest.isEqual(
                    params.getOrDefault("__jarToken", "")
                            .getBytes(StandardCharsets.UTF_8),
                    Proxy.getToken().getBytes(StandardCharsets.UTF_8))) {
                writeResponse(output, 403, "text/plain; charset=utf-8",
                        "forbidden".getBytes(StandardCharsets.UTF_8), null);
                return;
            }
            params.remove("__jarToken");
            if (target.startsWith("/file/")) {
                String filePath = target.substring(6);
                int fileQueryAt = filePath.indexOf('?');
                if (fileQueryAt >= 0) filePath = filePath.substring(0, fileQueryAt);
                serveFile(output, filePath);
                return;
            }
            for (Map.Entry<String, String> header : headers.entrySet()) {
                params.putIfAbsent(header.getKey(), header.getValue());
            }
            if (body.length > 0) {
                params.put("body", new String(body, StandardCharsets.UTF_8));
            }
            Object[] result = dispatchProxy(params);
            if (result == null) {
                writeResponse(output, 502, "text/plain; charset=utf-8",
                        "jar proxy no result".getBytes(StandardCharsets.UTF_8), null);
                return;
            }
            int status = result.length > 0 && result[0] instanceof Number
                    ? ((Number) result[0]).intValue() : 200;
            String mime = result.length > 1 && result[1] != null
                    ? String.valueOf(result[1]) : "application/octet-stream";
            Object payload = result.length > 2 ? result[2] : null;
            Map<String, String> extra = null;
            if (result.length > 3 && result[3] instanceof Map) {
                extra = new LinkedHashMap<>();
                for (Map.Entry<?, ?> entry : ((Map<?, ?>) result[3]).entrySet()) {
                    extra.put(String.valueOf(entry.getKey()),
                            String.valueOf(entry.getValue()));
                }
            }
            byte[] bytes = payloadBytes(payload);
            // Range 切分：爬虫未处理 Range 时本地切 206。
            String range = headers.getOrDefault("Range", headers.get("range"));
            if (status == 200 && range != null && range.startsWith("bytes=")
                    && bytes.length > 0) {
                long[] span = parseRange(range, bytes.length);
                if (span != null) {
                    byte[] slice = new byte[(int) (span[1] - span[0] + 1)];
                    System.arraycopy(bytes, (int) span[0], slice, 0, slice.length);
                    Map<String, String> rangeHeaders = new LinkedHashMap<>();
                    if (extra != null) rangeHeaders.putAll(extra);
                    rangeHeaders.put("Content-Range",
                            "bytes " + span[0] + "-" + span[1] + "/" + bytes.length);
                    writeResponse(output, 206, mime, slice, rangeHeaders);
                    return;
                }
            }
            writeResponse(output, status, mime, bytes, extra);
        } catch (Throwable ignored) {
        }
    }

    private Object[] dispatchProxy(Map<String, String> params) {
        String siteKey = params.getOrDefault("siteKey", "");
        List<Spider> candidates = new ArrayList<>();
        for (Map.Entry<String, Spider> entry : instances.entrySet()) {
            if (siteKey.isEmpty()
                    || siteKey.equals(instanceSiteKeys.get(entry.getKey()))) {
                candidates.add(entry.getValue());
            }
        }
        for (Spider spider : candidates) {
            try {
                Object[] result = spider.proxy(params);
                if (result != null) return result;
            } catch (Throwable ignored) {
            }
        }
        return null;
    }

    private void serveFile(OutputStream output, String rawPath) throws IOException {
        String path = URLDecoder.decode(rawPath, StandardCharsets.UTF_8);
        // 只服务已装 jar 同目录子树内文件：不再向上爬祖先目录
        // （旧实现爬 4 级可读到应用数据根目录），前缀校验带
        // 分隔符防兄弟目录绕过（/a/bc 不算 /a/b 内），绝对路径
        // 与 .. 穿越由 canonical 校验一并挡住。
        if (path.isEmpty() || path.startsWith("/") || path.contains("\\")) {
            writeResponse(output, 404, "text/plain; charset=utf-8",
                    "not found".getBytes(StandardCharsets.UTF_8), null);
            return;
        }
        for (String jarPath : loaders.keySet()) {
            File dir = new File(jarPath).getParentFile();
            if (dir == null) continue;
            String root = dir.getCanonicalPath();
            File candidate = new File(dir, path);
            String canonical = candidate.getCanonicalPath();
            if ((canonical.equals(root)
                    || canonical.startsWith(root + File.separator))
                    && candidate.isFile()) {
                byte[] bytes;
                try (InputStream in = new FileInputStream(candidate)) {
                    bytes = readFully(in, (int) Math.min(candidate.length(),
                            64 << 20));
                }
                writeResponse(output, 200, "application/octet-stream",
                        bytes, null);
                return;
            }
        }
        writeResponse(output, 404, "text/plain; charset=utf-8",
                "not found".getBytes(StandardCharsets.UTF_8), null);
    }

    private String readHead(InputStream input) throws IOException {
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        int matched = 0;
        int value;
        while ((value = input.read()) != -1) {
            buffer.write(value);
            if (value == "\r\n\r\n".charAt(matched)) {
                matched++;
                if (matched == 4) break;
            } else {
                matched = value == '\r' ? 1 : 0;
            }
            if (buffer.size() > 65536) break;
        }
        return buffer.toString(StandardCharsets.UTF_8);
    }

    private byte[] readFully(InputStream input, int length) throws IOException {
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        byte[] chunk = new byte[8192];
        int remaining = length;
        while (remaining > 0) {
            int read = input.read(chunk, 0, Math.min(chunk.length, remaining));
            if (read < 0) break;
            buffer.write(chunk, 0, read);
            remaining -= read;
        }
        return buffer.toByteArray();
    }

    private void parseParams(String query, Map<String, String> params) {
        for (String pair : query.split("&")) {
            if (pair.isEmpty()) continue;
            int at = pair.indexOf('=');
            String name = at < 0 ? pair : pair.substring(0, at);
            String value = at < 0 ? "" : pair.substring(at + 1);
            params.put(URLDecoder.decode(name, StandardCharsets.UTF_8),
                    URLDecoder.decode(value, StandardCharsets.UTF_8));
        }
    }

    private byte[] payloadBytes(Object payload) throws IOException {
        if (payload == null) return new byte[0];
        if (payload instanceof byte[]) return (byte[]) payload;
        if (payload instanceof InputStream) {
            try (InputStream input = (InputStream) payload) {
                ByteArrayOutputStream buffer = new ByteArrayOutputStream();
                byte[] chunk = new byte[8192];
                int read;
                while ((read = input.read(chunk)) >= 0) {
                    buffer.write(chunk, 0, read);
                    if (buffer.size() > (64 << 20)) break;
                }
                return buffer.toByteArray();
            }
        }
        return String.valueOf(payload).getBytes(StandardCharsets.UTF_8);
    }

    private long[] parseRange(String range, long total) {
        try {
            String spec = range.substring(6).split(",")[0].trim();
            int dash = spec.indexOf('-');
            if (dash < 0) return null;
            String startText = spec.substring(0, dash).trim();
            String endText = spec.substring(dash + 1).trim();
            long start = startText.isEmpty() ? -1 : Long.parseLong(startText);
            long end = endText.isEmpty() ? total - 1 : Long.parseLong(endText);
            if (start < 0) start = Math.max(0, total - end);
            if (start >= total) return null;
            end = Math.min(end, total - 1);
            if (end < start) return null;
            return new long[]{start, end};
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private void writeResponse(OutputStream output, int status, String mime,
                               byte[] body, Map<String, String> headers)
            throws IOException {
        StringBuilder head = new StringBuilder();
        head.append("HTTP/1.1 ").append(status).append(" OK\r\n");
        head.append("Content-Type: ").append(mime).append("\r\n");
        head.append("Content-Length: ").append(body.length).append("\r\n");
        head.append("Accept-Ranges: bytes\r\n");
        head.append("Connection: close\r\n");
        if (headers != null) {
            for (Map.Entry<String, String> entry : headers.entrySet()) {
                if (entry.getKey().equalsIgnoreCase("Content-Length")
                        || entry.getKey().equalsIgnoreCase("Content-Type")
                        || entry.getKey().equalsIgnoreCase("Transfer-Encoding")) {
                    continue;
                }
                head.append(entry.getKey()).append(": ")
                        .append(entry.getValue()).append("\r\n");
            }
        }
        head.append("\r\n");
        output.write(head.toString().getBytes(StandardCharsets.UTF_8));
        output.write(body);
        output.flush();
    }
}
