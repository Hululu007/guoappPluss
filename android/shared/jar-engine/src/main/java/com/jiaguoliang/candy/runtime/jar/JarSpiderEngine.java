package com.jiaguoliang.candy.runtime.jar;

import android.content.Context;

import com.github.catvod.Runtime;
import com.github.catvod.crawler.SpiderApi;
import com.github.catvod.crawler.SpiderDebug;
import com.github.catvod.net.LocalProxy;
import com.github.catvod.utils.Path;
import com.github.catvod.utils.Prefers;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.google.gson.JsonPrimitive;
import com.jiaguoliang.candy.runtime.api.JarSpiderException;
import com.jiaguoliang.candy.runtime.api.JarSpiderRuntime;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Function;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

import dalvik.system.DexClassLoader;

/**
 * Java 爬虫（csp_* jar）引擎实现：宿主内置兜底与模块 APK 共用同一份源码
 * （android/shared/jar-engine，两个工程都把它加进 sourceSets）。
 *
 * 安全提示：jar 是任意代码，与 App 同进程同权限运行（能读 App 私有
 * 目录、发任意网络请求）。这里不做沙箱隔离，只做异常收敛；
 * 来源可信与否由上层（用户导入/站点配置）把关。超时由宿主桥控制。
 */
public class JarSpiderEngine implements JarSpiderRuntime {

    private static final String[] ENTRY_METHODS = {
            "homeContent", "homeVideoContent", "categoryContent",
            "detailContent", "searchContent", "playerContent",
    };

    private final Gson gson = new Gson();

    /** jarPath|mtime|length -> DexClassLoader，避免同一 jar 反复解 dex。 */
    private final ConcurrentHashMap<String, DexClassLoader> loaders =
            new ConcurrentHashMap<>();

    /** siteId|jarPath|className|ext -> 已 init 的爬虫实例。 */
    private final ConcurrentHashMap<String, Object> instances =
            new ConcurrentHashMap<>();

    /** jar 内 Init.init 结果（Go 代理/Guard 只启一次，失败也记住）。 */
    private final ConcurrentHashMap<ClassLoader, Boolean> jarInitOk =
            new ConcurrentHashMap<>();

    /** 含 killProcess 保护的 jar loader（Guard/so 加密类接口）。 */
    private final ConcurrentHashMap<ClassLoader, Boolean> guardedJars =
            new ConcurrentHashMap<>();

    /** jar 静态 Proxy.proxy 处理器（按 loader 注册一次）。 */
    private final ConcurrentHashMap<ClassLoader,
            Function<Map<String, String>, Object[]>> staticProxies =
            new ConcurrentHashMap<>();

    private Context appContext;
    private Context spiderContext;

    @Override
    public synchronized void init(Context hostContext) {
        if (appContext != null) return;
        appContext = hostContext.getApplicationContext();
        spiderContext = new SpiderCompatContext(appContext);
        // 宿主 API 的静态入口绑兼容 Context：Path 的 cache/files 落在
        // 含白名单包名的目录（jar 内 Go 代理按路径验包名），Prefers
        // 经兼容 Context 委托真实 SharedPreferences。
        Path.init(spiderContext);
        Prefers.init(spiderContext);
        // Go 代理向宿主本地代理问签名/App 名，起身份呈现服务。
        GoProxyCompatServer.start();
        // 宿主 9978 本地代理：playerContent 返回的 proxy 播放地址、
        // 配置 wallpaper/danmaku、ext 里的 /file cookie 都靠它。
        LocalProxy.start(spiderContext);
        // 新版 jar 通过 Runtime.context() 取宿主 Context，未注入会 NPE。
        Runtime.init(spiderContext);
    }

    @Override
    public void dispose() {
        // 先 destroy/close 爬虫实例（参考宿主 clear/destroy 生命周期），
        // 网盘/Go 代理类爬虫靠 destroy 释放连接与子进程。
        for (Object instance : instances.values()) {
            destroyInstance(instance);
        }
        instances.clear();
        loaders.clear();
        jarInitOk.clear();
        guardedJars.clear();
        staticProxies.clear();
        GoProxyCompatServer.stop();
        LocalProxy.stop();
    }

    @Override
    public void validate(String className, String jarPath)
            throws JarSpiderException {
        // Guard/so 加密 jar 的真实爬虫类要靠 Init.init 解密/启动
        // Go 代理后才存在，只 loadClass 查入口会误判整站不可用。
        // 顺序：先建 loader、先真跑 Init.init（身份呈现已就绪），
        // 再加载爬虫类、查入口并实例化（构造器里的 Guard 校验
        // 在校验期暴露，失败由上层保留站名标注，不拖到播放时）。
        DexClassLoader loader = loaderFor(jarPath);
        boolean guarded = isGuarded(loader, jarPath);
        if (!ensureJarInit(loader) && guarded) {
            throw new JarSpiderException(
                    "spider_guard",
                    "Guard 保护 jar 初始化失败（宿主身份校验未通过），"
                            + "已阻止加载以免进程被杀：" + className);
        }
        Class<?> clazz = loadJavaClass(loader, className);
        boolean found = false;
        for (String name : ENTRY_METHODS) {
            for (Method method : clazz.getMethods()) {
                if (method.getName().equals(name)) found = true;
            }
            for (Class<?> type = clazz; type != null; type = type.getSuperclass()) {
                for (Method method : type.getDeclaredMethods()) {
                    if (method.getName().equals(name)) found = true;
                }
            }
        }
        if (!found) {
            throw new JarSpiderException(
                    "spider_invalid",
                    "jar 中未找到爬虫入口方法（homeContent 等）：" + clazz.getName());
        }
        instantiate(clazz);
    }

    /** 实例化爬虫（无参构造），失败收敛为可读原因。 */
    private Object instantiate(Class<?> clazz) throws JarSpiderException {
        try {
            java.lang.reflect.Constructor<?> constructor =
                    clazz.getDeclaredConstructor();
            constructor.setAccessible(true);
            Object instance = constructor.newInstance();
            injectContextField(instance);
            return instance;
        } catch (InvocationTargetException e) {
            throw wrap(e.getTargetException() != null
                    ? e.getTargetException() : e);
        } catch (NoSuchMethodException e) {
            throw new JarSpiderException(
                    "spider_invalid", "爬虫类缺少无参构造：" + clazz.getName());
        } catch (ReflectiveOperationException e) {
            throw wrap(e);
        }
    }

    @Override
    public String call(String siteId, String className, String jarPath,
                       String ext, String method, String argsJson)
            throws JarSpiderException {
        List<Object> args = parseArgs(argsJson);
        Object instance = javaInstance(siteId, className, jarPath, ext);
        // 9978 /proxy 路由优先分发给最近一次 playerContent 的实例：
        // 播放地址是它生成的，后续分片请求也该回它。
        if ("playerContent".equals(method)) {
            LocalProxy.touchSpider(instance);
            Function<Map<String, String>, Object[]> handler =
                    staticProxies.get(
                            instance.getClass().getClassLoader());
            if (handler != null) {
                LocalProxy.touchStaticProxyHandler(handler);
            }
        }
        // 每次调用前补注入 Context：实例缓存复用期间爬虫可能把
        // context 字段清掉/换掉，或 init 时 helper 还没建好，
        // detail/playerContent 再用就是 getPackageName() on null。
        Runtime.init(spiderContext);
        injectJarStaticContext(instance.getClass().getClassLoader());
        injectContextField(instance);
        Object value;
        // 同一实例串行执行：多数 csp 爬虫有内部状态，不是线程安全的。
        synchronized (instance) {
            value = invokeJava(instance, method, args);
        }
        String raw;
        if (value == null) {
            raw = "{}";
        } else if (value instanceof String) {
            raw = (String) value;
        } else {
            try {
                raw = gson.toJson(value);
            } catch (Throwable failure) {
                raw = value.toString();
            }
        }
        return raw == null || raw.trim().isEmpty() ? "{}" : raw;
    }

    /** argsJson -> List<Object>：布尔/字符串/整数/小数/数组/对象/null。 */
    private List<Object> parseArgs(String argsJson) {
        List<Object> args = new ArrayList<>();
        if (argsJson == null || argsJson.trim().isEmpty()) return args;
        try {
            JsonElement root = JsonParser.parseString(argsJson);
            if (root.isJsonArray()) {
                for (JsonElement element : root.getAsJsonArray()) {
                    args.add(jsonValue(element));
                }
            }
        } catch (Throwable ignored) {
            // 参数解析失败按空参数走，爬虫方法内部会报缺参。
        }
        return args;
    }

    private Object jsonValue(JsonElement element) {
        if (element == null || element.isJsonNull()) return null;
        if (element.isJsonPrimitive()) {
            JsonPrimitive primitive = element.getAsJsonPrimitive();
            if (primitive.isBoolean()) return primitive.getAsBoolean();
            if (primitive.isNumber()) {
                double number = primitive.getAsDouble();
                return number == Math.rint(number)
                        ? (Object) primitive.getAsLong() : number;
            }
            return primitive.getAsString();
        }
        if (element.isJsonArray()) {
            List<Object> list = new ArrayList<>();
            for (JsonElement item : element.getAsJsonArray()) {
                list.add(jsonValue(item));
            }
            return list;
        }
        JsonObject object = element.getAsJsonObject();
        Map<String, Object> map = new HashMap<>();
        for (Map.Entry<String, JsonElement> entry : object.entrySet()) {
            map.put(entry.getKey(), jsonValue(entry.getValue()));
        }
        return map;
    }

    private Object javaInstance(String siteId, String className,
                                String jarPath, String ext)
            throws JarSpiderException {
        String key = siteId + "|" + jarPath + "|" + className + "|" + ext;
        Object existing = instances.get(key);
        if (existing != null) return existing;
        synchronized (instances) {
            existing = instances.get(key);
            if (existing != null) return existing;
            // 先建 loader 并真跑 jar 自带 Init.init（Go 代理 5266、
            // Guard 解密等），再加载/实例化爬虫：Guard 类 jar 在
            // 静态初始化/构造器里验宿主身份，Init 没先跑可能直接
            // killProcess；Init 失败且 jar 带 killProcess 保护时
            // 明确报错阻止实例化，不拿进程去试。
            DexClassLoader loader = loaderFor(jarPath);
            boolean guarded = isGuarded(loader, jarPath);
            if (!ensureJarInit(loader) && guarded) {
                throw new JarSpiderException(
                        "spider_guard",
                        "Guard 保护 jar 初始化失败（宿主身份校验未通过），"
                                + "已阻止加载以免进程被杀：" + className);
            }
            Class<?> clazz = loadJavaClass(loader, className);
            Object instance = instantiate(clazz);
            injectSiteKey(instance, siteId);
            injectLocal(instance, siteId);
            initJava(instance, ext);
            instances.put(key, instance);
            LocalProxy.registerSpider(instance);
            return instance;
        }
    }

    /** jar 文件 -> DexClassLoader（staging + 缓存），不加载任何类。 */
    private DexClassLoader loaderFor(String jarPath)
            throws JarSpiderException {
        File jar = new File(jarPath);
        if (!jar.isFile()) {
            throw new JarSpiderException(
                    "spider_not_found", "jar 文件不存在：" + jarPath);
        }
        // jar 内 Go 代理按 jar 文件路径验包名（路径须含白名单包名）、
        // 按 cache/jar 目录找最新 jar、且验 jar 修改时间新鲜度：
        // 把 jar staging 到兼容 cache 的 jar 子目录并刷新 mtime，
        // 路径即 .../com.fongmi.android.tv/cache/jar/<md5>.jar。
        jar = stageJar(jar);
        // Android 14+（targetSdk 34+）要求动态加载的 dex 文件只读，
        // 否则 DexClassLoader 抛 WritableDexFileException。
        // 上层更新 jar 时请先删除旧文件再写新文件，不要原地覆写。
        try {
            if (jar.canWrite()) jar.setReadOnly();
        } catch (Throwable ignored) {
        }
        // loaderKey 不带 mtime：staging 每次刷新 mtime 供 Go 校验，
        // 带上会让同一 jar 反复重解 dex。文件名本身是内容 md5。
        String loaderKey = jar.getAbsolutePath() + "|" + jar.length();
        DexClassLoader loader = loaders.get(loaderKey);
        if (loader == null) {
            File optimized = new File(
                    spiderContext.getCacheDir(),
                    "spider/" + loaderKey.hashCode());
            optimized.mkdirs();
            // 父加载器是引擎自己的 classloader：模块形态下爬虫 jar 链接的
            // com.github.catvod.* 取模块那一份；内置形态下取宿主那一份。
            // librarySearchPath 给 optimized 与 jar 目录：Guard/so
            // 类 jar 把 .so 释放到 cache 后靠 System.loadLibrary
            // 找，传 null 时 so 加密接口必挂（参考宿主传 cachePath）。
            String libraryPath = optimized.getAbsolutePath()
                    + File.pathSeparator
                    + jar.getParentFile().getAbsolutePath();
            loader = new DexClassLoader(
                    jar.getAbsolutePath(),
                    optimized.getAbsolutePath(),
                    libraryPath,
                    getClass().getClassLoader());
            DexClassLoader raced = loaders.putIfAbsent(loaderKey, loader);
            if (raced != null) loader = raced;
        }
        return loader;
    }

    private Class<?> loadJavaClass(DexClassLoader loader, String className)
            throws JarSpiderException {
        List<String> candidates = classCandidates(className);
        Throwable lastError = null;
        for (String name : candidates) {
            try {
                return loader.loadClass(name);
            } catch (ClassNotFoundException e) {
                lastError = e;
            } catch (NoClassDefFoundError e) {
                // 类在 jar 里但依赖的宿主/第三方类缺失，直接报清楚缺什么。
                throw new JarSpiderException(
                        "spider_dependency",
                        "爬虫缺少依赖类：" + (e.getMessage() != null
                                ? e.getMessage() : name)
                                + "（宿主 API 未覆盖，可反馈补齐）");
            }
        }
        throw new JarSpiderException(
                "spider_not_found",
                "jar 中未找到爬虫类：" + joinCandidates(candidates)
                        + (lastError != null && lastError.getMessage() != null
                        ? "（" + lastError.getMessage() + "）" : ""));
    }

    /**
     * killProcess 保护识别：扫 jar 内 classes*.dex 是否引用
     * Process.killProcess（Guard/so 加密接口验宿主身份失败时
     * 杀进程的典型手段）。识别后 Init.init 必须先成功才允许
     * 加载/实例化爬虫类。结果按 loader 缓存，扫描失败按无保护。
     */
    private boolean isGuarded(ClassLoader loader, String jarPath) {
        Boolean cached = guardedJars.get(loader);
        if (cached != null) return cached;
        boolean guarded = false;
        try (ZipFile zip = new ZipFile(stageJar(new File(jarPath)))) {
            java.util.Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements() && !guarded) {
                ZipEntry entry = entries.nextElement();
                String name = entry.getName();
                if (!name.startsWith("classes") || !name.endsWith(".dex")) {
                    continue;
                }
                try (InputStream in = zip.getInputStream(entry)) {
                    guarded = containsAscii(in, "killProcess");
                }
            }
        } catch (Throwable failure) {
            guarded = false;
        }
        guardedJars.put(loader, guarded);
        if (guarded) {
            SpiderDebug.log("guard jar detected (killProcess): " + jarPath);
        }
        return guarded;
    }

    private static boolean containsAscii(InputStream in, String needle)
            throws IOException {
        byte[] target = needle.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        byte[] buffer = new byte[64 * 1024];
        int matched = 0;
        int read;
        while ((read = in.read(buffer)) >= 0) {
            for (int i = 0; i < read; i++) {
                matched = buffer[i] == target[matched] ? matched + 1
                        : (buffer[i] == target[0] ? 1 : 0);
                if (matched == target.length) return true;
            }
        }
        return false;
    }

    /** 注入 siteKey：基类字段为空时填站点 id，setSiteKey 优先。 */
    private void injectSiteKey(Object instance, String siteId) {
        if (siteId == null || siteId.isEmpty()) return;
        Method setter = findMethod(instance.getClass(), "setSiteKey",
                String.class);
        if (setter != null) {
            try {
                setter.invoke(instance, siteId);
                return;
            } catch (Throwable ignored) {
            }
        }
        for (Class<?> current = instance.getClass();
             current != null && current != Object.class;
             current = current.getSuperclass()) {
            try {
                Field field = current.getDeclaredField("siteKey");
                if (field.getType() != String.class) continue;
                // static 字段或子类同名遮蔽字段都不能挡住基类
                // 实例字段的注入：基类代码读的是基类那份。
                if (Modifier.isStatic(field.getModifiers())) continue;
                field.setAccessible(true);
                Object existing = field.get(instance);
                if (existing == null || existing.toString().isEmpty()) {
                    field.set(instance, siteId);
                }
            } catch (Throwable ignored) {
            }
        }
    }

    /**
     * 把 jar 复制到兼容 cache/jar 目录（路径含白名单包名，供 jar 内
     * Go 代理按路径验包名并在 cache/jar 下找到最新 jar），并刷新
     * 修改时间（Go 侧验 jar mtime 新鲜度）。staging 失败回原文件，
     * 不阻断普通 jar 加载。
     */
    private File stageJar(File jar) {
        try {
            File dir = new File(spiderContext.getCacheDir(), "jar");
            if (!dir.exists()) dir.mkdirs();
            File staged = new File(dir, jar.getName());
            if (staged.getAbsolutePath().equals(jar.getAbsolutePath())) {
                staged.setLastModified(System.currentTimeMillis());
                return staged;
            }
            if (!staged.isFile() || staged.length() != jar.length()) {
                if (staged.exists()) staged.setWritable(true);
                File temp = new File(dir, jar.getName() + ".tmp");
                try (InputStream in = new FileInputStream(jar);
                     OutputStream out = new FileOutputStream(temp)) {
                    byte[] buffer = new byte[64 * 1024];
                    int read;
                    while ((read = in.read(buffer)) >= 0) {
                        out.write(buffer, 0, read);
                    }
                }
                if (staged.exists() && !staged.delete()) {
                    temp.delete();
                    return jar;
                }
                if (!temp.renameTo(staged)) {
                    temp.delete();
                    return jar;
                }
            }
            staged.setLastModified(System.currentTimeMillis());
            return staged;
        } catch (IOException | RuntimeException failure) {
            return jar;
        }
    }

    private static String joinCandidates(List<String> candidates) {
        StringBuilder builder = new StringBuilder();
        for (String candidate : candidates) {
            if (builder.length() > 0) builder.append(" / ");
            builder.append(candidate);
        }
        return builder.toString();
    }

    /** className 可能是 `X`、`csp_X` 或全限定名，全部兼容。 */
    private List<String> classCandidates(String raw) throws JarSpiderException {
        String name = raw == null ? "" : raw.trim();
        if (name.isEmpty()) {
            throw new JarSpiderException(
                    "spider_invalid", "缺少爬虫类名 className");
        }
        String stripped = name.startsWith("csp_") ? name.substring(4) : name;
        LinkedHashSet<String> candidates = new LinkedHashSet<>();
        if (name.contains(".")) candidates.add(name);
        candidates.add("com.github.catvod.spider." + stripped);
        if (!stripped.equals(name)) {
            candidates.add("com.github.catvod.spider." + name);
        }
        candidates.add(stripped);
        candidates.add("spider." + stripped);
        return new ArrayList<>(candidates);
    }

    private void initJava(Object instance, String ext)
            throws JarSpiderException {
        Class<?> clazz = instance.getClass();
        // 静态/字段 Context 先注入：不少 jar 在 init/homeContent 里直接用
        // Runtime.context()、Init 静态字段或基类 context 字段取缓存目录，
        // 宿主没给就是 getCacheDir() on null 的 NPE。
        Runtime.init(spiderContext);
        injectJarStaticContext(clazz.getClassLoader());
        injectContextField(instance);
        // 先注入 SpiderApi：部分 jar 的 init/homeContent 会直接用 api.log 等，
        // 宿主没给会 NPE 或 NoClassDefFoundError。
        Method initApi = findMethod(clazz, "initApi", SpiderApi.class);
        if (initApi != null) {
            try {
                invoke(instance, initApi, new Object[]{new SpiderApi()});
            } catch (Throwable ignored) {
            }
        }
        Object[][] attempts = {
                {new Class<?>[]{Context.class, String.class},
                        new Object[]{spiderContext, ext}},
                {new Class<?>[]{String.class}, new Object[]{ext}},
                {new Class<?>[]{Context.class}, new Object[]{spiderContext}},
                {new Class<?>[0], new Object[0]},
        };
        for (Object[] attempt : attempts) {
            Method method = findMethod(
                    clazz, "init", (Class<?>[]) attempt[0]);
            if (method == null) continue;
            invoke(instance, method, (Object[]) attempt[1]);
            // 子类覆写 init 未调 super 时 context 字段仍可能为 null，再补一次。
            injectContextField(instance);
            return;
        }
        // 没有 init 也允许：部分爬虫把 ext 写死在类里。
    }

    /**
     * 给爬虫实例（含 jar 内中间基类）所有 Context 类型字段补注入
     * （字段名不限 context，mContext/ctx/appContext 都算），静态
     * 字段同理。只填空值，不覆写爬虫自己设的 Context。
     */
    private void injectContextField(Object instance) {
        for (Class<?> current = instance.getClass();
             current != null && current != Object.class;
             current = current.getSuperclass()) {
            for (Field field : current.getDeclaredFields()) {
                if (!Context.class.isAssignableFrom(field.getType())) {
                    continue;
                }
                try {
                    field.setAccessible(true);
                    if (Modifier.isStatic(field.getModifiers())) {
                        if (field.get(null) == null) {
                            field.set(null, spiderContext);
                        }
                    } else if (field.get(instance) == null) {
                        field.set(instance, spiderContext);
                    }
                } catch (Throwable ignored) {
                }
            }
        }
    }

    private static final String[] INIT_CLASSES = {
            "com.github.catvod.spider.Init",
            "com.github.catvod.crawler.Init",
            "com.github.catvod.spider.Guard",
            "spider.Guard",
    };

    /**
     * 真跑 jar 自带 Init.init / Guard.init（启动 Go 代理、解密
     * Guard payload 等），每个 jar classloader 只跑一次、结果
     * 缓存。传兼容 Context，让 Go/Guard 侧的包名/签名/App 名
     * 校验与 Java 层同一呈现。无 Init 类视为成功（普通 jar）；
     * 有 Init 但启动抛错返回 false，Guard jar 由调用方阻止
     * 继续加载，普通 jar 只记日志不阻断。
     */
    private boolean ensureJarInit(ClassLoader loader) {
        if (loader == null) return true;
        Boolean cached = jarInitOk.get(loader);
        if (cached != null) return cached;
        synchronized (jarInitOk) {
            cached = jarInitOk.get(loader);
            if (cached != null) return cached;
            boolean ok = true;
            Runtime.init(spiderContext);
            for (String name : INIT_CLASSES) {
                Class<?> clazz;
                try {
                    clazz = Class.forName(name, false, loader);
                } catch (Throwable failure) {
                    continue;
                }
                injectStaticContext(clazz);
                Method init = findStaticMethod(clazz, "init", Context.class);
                Object[] values = new Object[]{spiderContext};
                if (init == null) {
                    init = findStaticMethod(clazz, "init");
                    values = new Object[0];
                }
                if (init == null) continue;
                try {
                    init.invoke(null, values);
                    SpiderDebug.log("jar Init.init ok: " + name);
                } catch (Throwable failure) {
                    ok = false;
                    SpiderDebug.log(failure instanceof InvocationTargetException
                            && ((InvocationTargetException) failure)
                            .getTargetException() != null
                            ? ((InvocationTargetException) failure)
                            .getTargetException() : failure);
                }
            }
            if (ok) registerStaticProxy(loader);
            jarInitOk.put(loader, ok);
            return ok;
        }
    }

    /** 注入 Spider.local（新版 jar 基类字段，按 siteId 隔离）。 */
    private void injectLocal(Object instance, String siteId) {
        for (Class<?> current = instance.getClass();
             current != null && current != Object.class;
             current = current.getSuperclass()) {
            try {
                Field field = current.getDeclaredField("local");
                if (field.getType().getName().equals(
                        "com.github.catvod.utils.Local")) {
                    field.setAccessible(true);
                    if (field.get(instance) == null) {
                        field.set(instance,
                                new com.github.catvod.utils.Local(siteId));
                    }
                    return;
                }
            } catch (Throwable ignored) {
            }
        }
    }

    /**
     * 注册 jar 静态入口 com.github.catvod.spider.Proxy.proxy(Map)
     * 到 9978 分发（参考宿主 JarLoader.invokeProxy）：许多 jar 的
     * 播放/弹幕代理只走静态入口，不注册就是 proxy 地址 404。
     */
    private void registerStaticProxy(ClassLoader loader) {
        if (staticProxies.containsKey(loader)) return;
        try {
            Class<?> clazz = Class.forName(
                    "com.github.catvod.spider.Proxy", false, loader);
            Method method = clazz.getMethod("proxy", Map.class);
            if (!Modifier.isStatic(method.getModifiers())) return;
            method.setAccessible(true);
            Function<Map<String, String>, Object[]> handler = params -> {
                try {
                    Object value = method.invoke(null, params);
                    return value instanceof Object[]
                            ? (Object[]) value : null;
                } catch (Throwable failure) {
                    SpiderDebug.log(failure instanceof
                            InvocationTargetException
                            && ((InvocationTargetException) failure)
                            .getTargetException() != null
                            ? ((InvocationTargetException) failure)
                            .getTargetException() : failure);
                    return null;
                }
            };
            if (staticProxies.putIfAbsent(loader, handler) == null) {
                LocalProxy.registerStaticProxyHandler(handler);
            }
        } catch (Throwable ignored) {
            // 无静态 Proxy 入口的普通 jar，实例 proxy 分发即可。
        }
    }

    private static void destroyInstance(Object instance) {
        for (String name : new String[]{"destroy", "close"}) {
            try {
                Method method = instance.getClass().getMethod(name);
                method.setAccessible(true);
                method.invoke(instance);
            } catch (Throwable ignored) {
            }
        }
    }

    private static Method findStaticMethod(Class<?> clazz, String name,
                                           Class<?>... types) {
        try {
            Method method = clazz.getDeclaredMethod(name, types);
            if (!Modifier.isStatic(method.getModifiers())) return null;
            method.setAccessible(true);
            return method;
        } catch (NoSuchMethodException failure) {
            return null;
        }
    }

    /**
     * jar 自带 Init 静态 Context 持有者（如 com.github.catvod.spider.Init）
     * 的静态 Context 字段为空时补注入；只填空值，不覆写 jar 自己设的。
     */
    private void injectJarStaticContext(ClassLoader loader) {
        if (loader == null) return;
        for (String name : INIT_CLASSES) {
            try {
                injectStaticContext(Class.forName(name, false, loader));
            } catch (Throwable ignored) {
            }
        }
    }

    private void injectStaticContext(Class<?> clazz) {
        for (Field field : clazz.getDeclaredFields()) {
            if (!Modifier.isStatic(field.getModifiers())
                    || !Context.class.isAssignableFrom(field.getType())) {
                continue;
            }
            try {
                field.setAccessible(true);
                if (field.get(null) == null) {
                    field.set(null, spiderContext);
                }
            } catch (Throwable ignored) {
            }
        }
    }

    private Object invokeJava(Object instance, String methodName,
                              List<Object> args) throws JarSpiderException {
        Class<?> clazz = instance.getClass();
        final Method method;
        final Object[] values;
        switch (methodName) {
            case "homeContent": {
                Method found = findMethod(
                        clazz, "homeContent", boolean.class);
                if (found == null) {
                    found = findMethod(clazz, "homeContent", Boolean.class);
                }
                method = found != null ? found : missing(methodName, clazz);
                values = new Object[]{boolArg(args, 0, true)};
                break;
            }
            case "homeVideoContent": {
                Method found = findMethod(clazz, "homeVideoContent");
                method = found != null ? found : missing(methodName, clazz);
                values = new Object[0];
                break;
            }
            case "categoryContent": {
                HashMap<String, String> extend = new HashMap<>();
                Object rawExtend = argAt(args, 3);
                if (rawExtend instanceof Map) {
                    for (Map.Entry<?, ?> entry
                            : ((Map<?, ?>) rawExtend).entrySet()) {
                        String key = entry.getKey() == null
                                ? "" : entry.getKey().toString();
                        Object value = entry.getValue();
                        extend.put(key, value == null ? ""
                                : value instanceof String
                                ? (String) value : gson.toJson(value));
                    }
                }
                Method found = findMethod(clazz, "categoryContent",
                        String.class, String.class, boolean.class,
                        HashMap.class);
                if (found == null) {
                    found = findMethod(clazz, "categoryContent",
                            String.class, String.class, boolean.class,
                            Map.class);
                }
                method = found != null ? found : missing(methodName, clazz);
                String page = textArg(args, 1);
                values = new Object[]{
                        textArg(args, 0),
                        page.isEmpty() ? "1" : page,
                        boolArg(args, 2, true),
                        extend,
                };
                break;
            }
            case "detailContent": {
                Method found = findMethod(
                        clazz, "detailContent", List.class);
                method = found != null ? found : missing(methodName, clazz);
                values = new Object[]{textListArg(args, 0)};
                break;
            }
            case "searchContent": {
                // 新版三参（带页码）优先，老版两参兜底。
                Method three = findMethod(clazz, "searchContent",
                        String.class, boolean.class, String.class);
                if (three != null) {
                    String page = textArg(args, 2);
                    method = three;
                    values = new Object[]{
                            textArg(args, 0),
                            boolArg(args, 1, false),
                            page.isEmpty() ? "1" : page,
                    };
                } else {
                    Method two = findMethod(clazz, "searchContent",
                            String.class, boolean.class);
                    method = two != null ? two : missing(methodName, clazz);
                    values = new Object[]{
                            textArg(args, 0), boolArg(args, 1, false)};
                }
                break;
            }
            case "playerContent": {
                Method found = findMethod(clazz, "playerContent",
                        String.class, String.class, List.class);
                method = found != null ? found : missing(methodName, clazz);
                values = new Object[]{
                        textArg(args, 0), textArg(args, 1),
                        textListArg(args, 2)};
                break;
            }
            default:
                throw new JarSpiderException(
                        "spider_method", "不支持的爬虫方法：" + methodName);
        }
        return invoke(instance, method, values);
    }

    private static Object argAt(List<Object> args, int index) {
        return args != null && index < args.size() ? args.get(index) : null;
    }

    private static String textArg(List<Object> args, int index) {
        Object value = argAt(args, index);
        return value == null ? "" : value.toString();
    }

    private static boolean boolArg(List<Object> args, int index,
                                   boolean fallback) {
        Object value = argAt(args, index);
        return value instanceof Boolean ? (Boolean) value : fallback;
    }

    private static List<String> textListArg(List<Object> args, int index) {
        List<String> result = new ArrayList<>();
        Object value = argAt(args, index);
        if (value instanceof List) {
            for (Object item : (List<?>) value) {
                result.add(item == null ? "" : item.toString());
            }
        }
        return result;
    }

    private Method missing(String name, Class<?> clazz)
            throws JarSpiderException {
        throw new JarSpiderException(
                "spider_invalid",
                "爬虫类 " + clazz.getName() + " 未实现方法：" + name);
    }

    /** 沿继承链找方法（入口常定义在父类 Spider 或子类覆写）。 */
    private Method findMethod(Class<?> clazz, String name,
                              Class<?>... types) {
        for (Class<?> current = clazz;
             current != null; current = current.getSuperclass()) {
            try {
                Method method = current.getDeclaredMethod(name, types);
                method.setAccessible(true);
                return method;
            } catch (NoSuchMethodException ignored) {
            }
        }
        return null;
    }

    private Object invoke(Object instance, Method method, Object[] values)
            throws JarSpiderException {
        try {
            return method.invoke(instance, values);
        } catch (InvocationTargetException e) {
            throw wrap(e.getTargetException() != null
                    ? e.getTargetException() : e);
        } catch (IllegalAccessException e) {
            throw wrap(e);
        }
    }

    /** 异常收敛：简洁中文 + 异常类名，不把堆栈泄漏给 UI。 */
    static JarSpiderException wrap(Throwable error) {
        if (error instanceof JarSpiderException) {
            return (JarSpiderException) error;
        }
        Throwable cause = error;
        while (cause.getCause() != null) cause = cause.getCause();
        String detail = cause.getMessage() == null
                ? "" : cause.getMessage().trim();
        if (detail.length() > 200) detail = detail.substring(0, 200);
        String suffix = detail.isEmpty() ? "" : "：" + detail;
        if (cause instanceof NoClassDefFoundError
                || cause instanceof ClassNotFoundException) {
            return new JarSpiderException(
                    "spider_dependency",
                    "爬虫缺少依赖类（"
                            + cause.getClass().getSimpleName() + "）" + suffix);
        }
        if (cause instanceof InterruptedException) {
            return new JarSpiderException(
                    "spider_timeout", "爬虫调用已中断（超时）");
        }
        return new JarSpiderException(
                "spider_error",
                "爬虫执行失败（"
                        + cause.getClass().getSimpleName() + "）" + suffix);
    }
}
