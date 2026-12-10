package com.jiaguoliang.candy.runtime.js;

import android.content.Context;

import com.jiaguoliang.candy.runtime.api.JsSpiderRuntime;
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
 * 形态与 jar/Python 引擎一致：接口在宿主、实现 在模块 APK
 * （android/runtime-js 的 RuntimeEntry 继承本类）；同一份源码
 * 也可被宿主内置兜底引用（需同时把 shared/js-engine 的 assets
 * 加进宿主 sourceSets，shim 从 Context assets 读）。
 *
 * 每个爬虫实例一个独立全局作用域：先求值 catvod_shim.js
 * （Spider 基类、__catvod、req、local、CryptoJS 等宿主面），
 * 再求值 JsTransform 变换后的爬虫脚本，__catvodAdapt 把默认
 * 导出类/对象/__jsEvalReturn 工厂归一化为五入口并 init(ext)。
 *
 * 同步模型：req 同步阻塞、async/await 已在变换层降级；入口若
 * 返回真 Promise，pump 微任务与 setTimeout 队列等它落定
 * （上限 30s）。无限循环脚本无法被宿主超时打断（同 jar/Python
 * 引擎，靠上层线程超时兜底呈现）。
 *
 * 安全提示：.js 是任意代码，与 App 同进程同权限运行，无沙箱
 * 隔离；ClassShutter 只放行 JsHost 原语、防脚本摸 Java 类库，
 * 不构成安全边界，来源可信由上层把关。
 */
public class JsSpiderEngine implements JsSpiderRuntime {

    private static final Set<String> ENTRY_METHODS = new HashSet<>(
            Arrays.asList("homeContent", "homeVideoContent",
                    "categoryContent", "detailContent", "searchContent",
                    "playerContent"));

    private static final String SHIM_ASSET = "js/catvod_shim.js";
    private static final long PUMP_TIMEOUT_MS = 30_000L;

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
        final Scriptable spider;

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
        Instance instance = instance(scriptPath, ext == null ? "" : ext);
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
            } catch (RhinoException failure) {
                throw mapFailure(failure);
            } finally {
                org.mozilla.javascript.Context.exit();
            }
        }
    }

    @Override
    public void dispose() {
        instances.clear();
        creationLocks.clear();
    }

    // ---- 实例管理 ----

    private Instance instance(String scriptPath, String ext)
            throws SpiderRuntimeException {
        File file = new File(scriptPath);
        String key = scriptPath + "|" + file.lastModified() + "|"
                + file.length() + "|" + ext;
        Instance existing = instances.get(key);
        if (existing != null) return existing;
        Object lock = creationLocks.computeIfAbsent(key, k -> new Object());
        synchronized (lock) {
            existing = instances.get(key);
            if (existing != null) return existing;
            Instance created = createInstance(scriptPath, ext);
            instances.put(key, created);
            return created;
        }
    }

    private Instance createInstance(String scriptPath, String ext)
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
            ScriptableObject.putProperty(scope, "__host",
                    org.mozilla.javascript.Context.javaToJS(
                            new JsHost(scriptPath), scope));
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
            return new Instance(scope, (Scriptable) spider);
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

    // ---- Rhino 上下文与 Promise pump ----

    private org.mozilla.javascript.Context enterContext() {
        org.mozilla.javascript.Context cx =
                org.mozilla.javascript.Context.enter();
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
        while (isPending(marker)) {
            cx.processMicrotasks();
            if (!isPending(marker)) break;
            long remaining = deadline - System.currentTimeMillis();
            if (remaining <= 0) {
                throw new SpiderRuntimeException("spider_timeout",
                        "JS 爬虫 Promise 未在 "
                                + (PUMP_TIMEOUT_MS / 1000) + " 秒内落定");
            }
            Function pumpFn = function(scope, "__catvodPumpTimers");
            Object timersLeft = pumpFn.call(cx, scope, scope,
                    new Object[]{(double) remaining});
            cx.processMicrotasks();
            if (isPending(marker)
                    && timersLeft instanceof Number
                    && ((Number) timersLeft).intValue() == 0) {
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
