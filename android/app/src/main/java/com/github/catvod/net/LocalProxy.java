package com.github.catvod.net;

import android.content.Context;

import com.github.catvod.utils.Path;

import java.util.Map;
import java.util.function.Function;

/**
 * catvod 面本地代理委托壳：实现在 runtime-api 的
 * {@link com.jiaguoliang.candy.runtime.api.LocalProxy}（父优先单例，
 * 宿主与 jar/Python 模块共用同一份 9978 服务与注册表）。
 * 本类只保留 jar 爬虫/引擎熟悉的包名与静态方法面，全部委托；
 * start 时顺带把 catvod Path 的 files/cache 加进 /file 候选根，
 * 与迁移前行为一致。
 */
public final class LocalProxy {

    public static final int PORT =
            com.jiaguoliang.candy.runtime.api.LocalProxy.PORT;

    private LocalProxy() {
    }

    public static void start(Context context) {
        if (context != null) Path.init(context);
        com.jiaguoliang.candy.runtime.api.LocalProxy.addFileRoot(Path.files());
        com.jiaguoliang.candy.runtime.api.LocalProxy.addFileRoot(Path.cache());
        com.jiaguoliang.candy.runtime.api.LocalProxy.start(context);
    }

    public static void stop() {
        com.jiaguoliang.candy.runtime.api.LocalProxy.stop();
    }

    public static boolean isRunning() {
        return com.jiaguoliang.candy.runtime.api.LocalProxy.isRunning();
    }

    public static void registerSpider(Object spider) {
        com.jiaguoliang.candy.runtime.api.LocalProxy.registerSpider(spider);
    }

    public static void touchSpider(Object spider) {
        com.jiaguoliang.candy.runtime.api.LocalProxy.touchSpider(spider);
    }

    public static void registerProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        com.jiaguoliang.candy.runtime.api.LocalProxy
                .registerProxyHandler(handler);
    }

    public static void unregisterProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        com.jiaguoliang.candy.runtime.api.LocalProxy
                .unregisterProxyHandler(handler);
    }

    public static void registerStaticProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        com.jiaguoliang.candy.runtime.api.LocalProxy
                .registerStaticProxyHandler(handler);
    }

    public static void touchStaticProxyHandler(
            Function<Map<String, String>, Object[]> handler) {
        com.jiaguoliang.candy.runtime.api.LocalProxy
                .touchStaticProxyHandler(handler);
    }

    public static String getAddress(boolean local) {
        return com.jiaguoliang.candy.runtime.api.LocalProxy.getAddress(local);
    }

    public static String getPort() {
        return com.jiaguoliang.candy.runtime.api.LocalProxy.getPort();
    }
}
