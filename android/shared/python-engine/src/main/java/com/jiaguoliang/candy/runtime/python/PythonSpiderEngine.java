package com.jiaguoliang.candy.runtime.python;

import android.content.Context;
import android.content.ContextWrapper;
import android.util.Base64;

import com.chaquo.python.PyException;
import com.chaquo.python.PyObject;
import com.chaquo.python.Python;
import com.chaquo.python.android.AndroidPlatform;
import com.jiaguoliang.candy.runtime.api.LocalProxy;
import com.jiaguoliang.candy.runtime.api.PythonSpiderRuntime;
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException;

import org.json.JSONObject;

import java.io.File;
import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;
import java.util.function.Function;

/**
 * Python 爬虫（.py）引擎实现：宿主内置兜底与模块 APK 共用同一份
 * 源码（android/shared/python-engine，两个工程都把它加进
 * sourceSets），Python 源码同理在 android/shared/python-spider。
 *
 * 新旧兼容在 Python 侧：新版 FongMi .py 五入口与旧版 TVBox .py
 * 老面（init/fetch/regStr 等）由 spider_runner + base.spider 同一
 * 引擎运行，本类只负责起解释器、转发调用、异常收敛。
 * 另把 Python proxy 接进宿主 9978 本地代理：init/call 时启动
 * 服务并注册处理器，getProxyUrl 拼出的 do=py 请求经
 * runner.proxy_dispatch 分发回对应站点的 proxy/localProxy，
 * 与 jar 爬虫共用同一服务（runtime-api 父优先单例）。
 *
 * 安全提示：.py 是任意代码，与 App 同进程同权限运行，无沙箱隔离；
 * 这里只做异常收敛，来源可信与否由上层把关。超时由宿主桥控制。
 */
public class PythonSpiderEngine implements PythonSpiderRuntime {

    /** 首次真正用时才起解释器的锁（Python.start 进程级单例）。 */
    private static final Object START_LOCK = new Object();

    /**
     * init 传入的 Context，原样保存、不取 getApplicationContext：
     * 模块形态下它是 createPackageContext 得到的模块包 Context，
     * Chaquopy 要从模块 assets 解压运行时，换成宿主 Application
     * 就读不到模块的 spider_runner。调用方应传 application /
     * package context，不要传 Activity（会随引擎长驻）。
     */
    private Context context;

    /** 9978 处理器（同一实例只注册一份，dispose 时注销）。 */
    private final Function<Map<String, String>, Object[]> proxyHandler =
            this::handleProxy;
    private volatile boolean proxyRegistered;

    @Override
    public synchronized void init(Context hostContext) {
        if (context == null && hostContext != null) {
            context = hostContext;
        }
        ensureProxy();
    }

    /** 启动 9978 并注册 Python proxy 处理器（幂等）。 */
    private void ensureProxy() {
        Context ctx;
        synchronized (this) {
            ctx = context;
        }
        if (ctx != null) LocalProxy.start(ctx);
        if (!proxyRegistered) {
            LocalProxy.registerProxyHandler(proxyHandler);
            proxyRegistered = true;
        }
    }

    @Override
    public void validate(String scriptPath) throws SpiderRuntimeException {
        requireScript(scriptPath);
        ensurePython();
        try {
            // runner.validate 只加载类 + 查入口，不实例化、不 init。
            runner().callAttr("validate", scriptPath);
        } catch (Throwable failure) {
            throw wrap(failure);
        }
    }

    @Override
    public String call(String siteId, String scriptPath, String ext,
                       String method, String argsJson)
            throws SpiderRuntimeException {
        requireScript(scriptPath);
        if (method == null || method.trim().isEmpty()) {
            throw new SpiderRuntimeException(
                    "spider_method", "Python 爬虫方法为空");
        }
        ensurePython();
        ensureProxy();
        PyObject result;
        try {
            // argsJson 原样传给 runner 解析，避免 Chaquopy 容器类型
            // 转换的边角问题；siteId 即站点 key（宿主桥传配置 key），
            // runner 注入实例 siteKey 做缓存隔离与 9978 路由。
            result = runner().callAttr(
                    "call",
                    scriptPath,
                    ext == null ? "" : ext,
                    method,
                    argsJson == null || argsJson.trim().isEmpty()
                            ? "[]" : argsJson,
                    siteId == null ? "" : siteId);
        } catch (Throwable failure) {
            throw wrap(failure);
        }
        String raw = result == null ? null : result.toString();
        return raw == null || raw.trim().isEmpty() ? "{}" : raw;
    }

    @Override
    public void dispose() {
        if (proxyRegistered) {
            LocalProxy.unregisterProxyHandler(proxyHandler);
            proxyRegistered = false;
        }
        // 只释放已 init 的爬虫实例缓存；解释器进程级单例，不关。
        if (!Python.isStarted()) return;
        try {
            runner().callAttr("dispose");
        } catch (Throwable ignored) {
            // dispose 失败不影响宿主退出/重建引擎。
        }
    }

    // ---------------------------------------------------------------- 9978

    /**
     * 9978 /proxy 分发到 Python：参数转 JSON 交 runner 按 siteKey/
     * 最近播放顺序试各实例 proxy/localProxy，结果 JSON
     * {code,type,body_b64,headers} 还原成爬虫约定 Object[]。
     * 解释器未起（没用过 Python 站）或无人处理返回 null，
     * 由 LocalProxy 继续试 jar 爬虫/最终 404。
     */
    private Object[] handleProxy(Map<String, String> params) {
        if (!Python.isStarted()) return null;
        try {
            JSONObject request = new JSONObject();
            for (Map.Entry<String, String> entry : params.entrySet()) {
                request.put(entry.getKey(), entry.getValue());
            }
            PyObject result = runner().callAttr(
                    "proxy_dispatch", request.toString());
            String raw = result == null ? null : result.toString();
            if (raw == null || raw.trim().isEmpty()) return null;
            JSONObject response = new JSONObject(raw);
            byte[] body = Base64.decode(
                    response.optString("body_b64", ""), Base64.DEFAULT);
            Map<String, String> headers = new HashMap<>();
            JSONObject rawHeaders = response.optJSONObject("headers");
            if (rawHeaders != null) {
                Iterator<String> names = rawHeaders.keys();
                while (names.hasNext()) {
                    String name = names.next();
                    headers.put(name, rawHeaders.optString(name, ""));
                }
            }
            return new Object[]{
                    response.optInt("code", 200),
                    response.optString("type", "application/octet-stream"),
                    body,
                    headers,
            };
        } catch (Throwable failure) {
            return null;
        }
    }

    // ---------------------------------------------------------------- 内部

    private void requireScript(String scriptPath)
            throws SpiderRuntimeException {
        if (scriptPath == null || !new File(scriptPath).isFile()) {
            throw new SpiderRuntimeException(
                    "spider_not_found", "Python 脚本不存在：" + scriptPath);
        }
    }

    private PyObject runner() {
        return Python.getInstance().getModule("spider_runner");
    }

    /**
     * 首次用时起解释器；已启动（宿主内置兜底先起、或模块先起）
     * 直接复用——两边同一份 spider_runner，谁先起都一样。
     */
    private void ensurePython() throws SpiderRuntimeException {
        if (Python.isStarted()) return;
        synchronized (START_LOCK) {
            if (Python.isStarted()) return;
            Context ctx;
            synchronized (this) {
                ctx = context;
            }
            if (ctx == null) {
                throw new SpiderRuntimeException(
                        "spider_error", "Python 引擎未 init，无法启动解释器");
            }
            try {
                Python.start(new AndroidPlatform(platformContext(ctx)));
            } catch (Throwable failure) {
                throw wrap(failure);
            }
        }
    }

    /**
     * Chaquopy 从 Context 的 assets 读运行时、往 filesDir 解压。
     * 模块包 Context 的 assets 是模块的（必须保留），但它的
     * filesDir 在模块包数据目录下，宿主进程 uid 写不进去；
     * 探活不可写时套一层 Wrapper：assets/package 仍走模块，
     * files/cache 改到宿主进程可写的 tmpdir 下。宿主内置兜底
     * 传的宿主 Context 可写，原样用，不改变现有行为。
     */
    private Context platformContext(Context ctx) {
        try {
            File files = ctx.getFilesDir();
            if (files != null && (files.isDirectory() || files.mkdirs())
                    && files.canWrite()) {
                File probe = File.createTempFile(".candy-probe", null, files);
                //noinspection ResultOfMethodCallIgnored
                probe.delete();
                return ctx;
            }
        } catch (Throwable ignored) {
            // 探活失败按不可写处理，走 Wrapper。
        }
        String tmp = System.getProperty("java.io.tmpdir");
        File base = new File(tmp == null ? "/data/local/tmp" : tmp,
                "candy-python-runtime");
        return new WritableDirsContext(ctx, base);
    }

    /** assets 等走被包装的模块 Context，目录改到可写位置。 */
    private static final class WritableDirsContext extends ContextWrapper {

        private final File filesDir;
        private final File cacheDir;

        WritableDirsContext(Context base, File root) {
            super(base);
            filesDir = new File(root, "files");
            cacheDir = new File(root, "cache");
            //noinspection ResultOfMethodCallIgnored
            filesDir.mkdirs();
            //noinspection ResultOfMethodCallIgnored
            cacheDir.mkdirs();
        }

        @Override
        public Context getApplicationContext() {
            // AndroidPlatform 可能取 applicationContext 再读
            // assets/filesDir，必须仍落到本 Wrapper，不能回到
            // 模块包 Application（filesDir 不可写）或宿主（assets 不对）。
            return this;
        }

        @Override
        public File getFilesDir() {
            return filesDir;
        }

        @Override
        public File getCacheDir() {
            return cacheDir;
        }

        @Override
        public File getCodeCacheDir() {
            return cacheDir;
        }

        @Override
        public File getNoBackupFilesDir() {
            return filesDir;
        }

        @Override
        public File getDir(String name, int mode) {
            File dir = new File(filesDir, "app_" + name);
            //noinspection ResultOfMethodCallIgnored
            dir.mkdirs();
            return dir;
        }
    }

    // ---------------------------------------------------------------- 异常

    /**
     * 异常收敛：code 与 Dart 侧 PlatformException 对齐，消息简洁
     * 中文，不把 Python 堆栈泄漏给 UI。runner 的 SpiderError
     * 消息已是中文，从 PyException 堆栈尾行里摘出来。
     */
    static SpiderRuntimeException wrap(Throwable error) {
        if (error instanceof SpiderRuntimeException) {
            return (SpiderRuntimeException) error;
        }
        Throwable cause = error;
        while (cause.getCause() != null) cause = cause.getCause();
        if (cause instanceof NoClassDefFoundError
                || cause instanceof ClassNotFoundException
                || cause instanceof UnsatisfiedLinkError) {
            return new SpiderRuntimeException(
                    "spider_dependency",
                    "Python 运行时缺少依赖（"
                            + cause.getClass().getSimpleName() + "）"
                            + suffix(cause.getMessage()));
        }
        if (cause instanceof InterruptedException) {
            return new SpiderRuntimeException(
                    "spider_timeout", "Python 爬虫调用已中断（超时）");
        }
        if (cause instanceof PyException) {
            String detail = pythonDetail(cause.getMessage());
            return new SpiderRuntimeException(codeFor(detail), detail);
        }
        return new SpiderRuntimeException(
                "spider_error",
                "Python 爬虫执行失败（"
                        + cause.getClass().getSimpleName() + "）"
                        + suffix(cause.getMessage()));
    }

    /** PyException 消息是完整堆栈：摘 SpiderError 行或最后一行。 */
    private static String pythonDetail(String message) {
        if (message == null || message.trim().isEmpty()) {
            return "Python 爬虫执行失败";
        }
        String marker = "SpiderError:";
        int at = message.lastIndexOf(marker);
        String detail;
        if (at >= 0) {
            detail = message.substring(at + marker.length()).trim();
            int newline = detail.indexOf('\n');
            if (newline >= 0) detail = detail.substring(0, newline).trim();
        } else {
            String[] lines = message.trim().split("\n");
            detail = lines[lines.length - 1].trim();
        }
        if (detail.length() > 300) detail = detail.substring(0, 300);
        return detail.isEmpty() ? "Python 爬虫执行失败" : detail;
    }

    private static String codeFor(String detail) {
        if (detail.contains("脚本不存在")) return "spider_not_found";
        if (detail.contains("语法错误") || detail.contains("未找到 Spider")
                || detail.contains("未实现入口")) {
            return "spider_invalid";
        }
        if (detail.contains("未实现方法") || detail.contains("不支持的爬虫方法")) {
            return "spider_method";
        }
        if (detail.contains("ModuleNotFoundError")
                || detail.contains("ImportError")
                || detail.contains("No module named")) {
            return "spider_dependency";
        }
        return "spider_error";
    }

    private static String suffix(String message) {
        if (message == null) return "";
        String detail = message.trim();
        if (detail.length() > 200) detail = detail.substring(0, 200);
        return detail.isEmpty() ? "" : "：" + detail;
    }
}
