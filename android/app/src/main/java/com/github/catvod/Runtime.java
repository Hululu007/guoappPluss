package com.github.catvod;

import android.app.Activity;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.widget.Toast;

import java.util.concurrent.CompletableFuture;
import java.util.function.BiFunction;
import java.util.function.Function;
import java.util.function.Supplier;

/**
 * 爬虫宿主运行时入口（自写兼容面）：新版 csp_* jar 不少通过
 * {@code Runtime.context()} 拿宿主 Context（如
 * {@code Runtime.context().getCacheDir()}），或用 {@code Runtime.toast()}
 * 弹提示。宿主若没有这个类/没注入 Context，爬虫会在 homeContent 里
 * 直接 NPE。由 SpiderBridge 在注册与每次 Java 爬虫 init 前注入兼容
 * Context（包名/App 标签兼容呈现，文件目录委托真实 App）。
 */
public class Runtime {

    private static volatile Context context;
    private static volatile Supplier<Activity> activitySupplier;
    private static volatile BiFunction<String,
            Function<String, CompletableFuture<String>>,
            CompletableFuture<String>> dialogHandler;

    /** 宿主注入 Context；重复调用以最新为准，传 null 不清空已有值。 */
    public static void init(Context value) {
        if (value != null) context = value;
    }

    /** 部分 jar/宿主用 setContext 命名，与 init 等价。 */
    public static void setContext(Context value) {
        init(value);
    }

    public static Context context() {
        return context;
    }

    public static Context getContext() {
        return context;
    }

    /** 参考宿主命名：Runtime.set(context) 与 init 等价。 */
    public static void set(Context value) {
        init(value);
    }

    /** 宿主注册前台 Activity 提供者（MainActivity onCreate 时）。 */
    public static void setActivity(Supplier<Activity> supplier) {
        activitySupplier = supplier;
    }

    /** 当前前台 Activity；未注册/已销毁返回 null。 */
    public static Activity activity() {
        Supplier<Activity> supplier = activitySupplier;
        Activity activity = supplier == null ? null : supplier.get();
        return activity == null || activity.isFinishing()
                || activity.isDestroyed() ? null : activity;
    }

    /** 宿主注册爬虫弹窗实现（未注册时 dialog 降级空结果）。 */
    public static void setDialog(BiFunction<String,
            Function<String, CompletableFuture<String>>,
            CompletableFuture<String>> handler) {
        dialogHandler = handler;
    }

    public static CompletableFuture<String> dialog(
            String options,
            Function<String, CompletableFuture<String>> callback) {
        BiFunction<String, Function<String, CompletableFuture<String>>,
                CompletableFuture<String>> handler = dialogHandler;
        if (handler == null) return null;
        return handler.apply(options, callback);
    }

    public static void toast(String message) {
        Context ctx = context;
        if (ctx == null || message == null || message.isEmpty()) return;
        new Handler(Looper.getMainLooper()).post(() ->
                Toast.makeText(ctx, message, Toast.LENGTH_SHORT).show());
    }
}
