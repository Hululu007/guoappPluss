package com.github.catvod;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.widget.Toast;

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

    public static void toast(String message) {
        Context ctx = context;
        if (ctx == null || message == null || message.isEmpty()) return;
        new Handler(Looper.getMainLooper()).post(() ->
                Toast.makeText(ctx, message, Toast.LENGTH_SHORT).show());
    }
}
