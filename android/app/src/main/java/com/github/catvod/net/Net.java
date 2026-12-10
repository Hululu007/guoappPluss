package com.github.catvod.net;

import java.util.Map;

import okhttp3.OkHttpClient;

/**
 * 爬虫宿主网络句柄（自写兼容面）：Spider.net 字段类型，内部复用宿主 OkHttp。
 * get/sleep 既有静态面（Net.get(url)）也可经实例调用（net.get(url)），
 * 两种写法 jar 里都有，Java 允许静态方法经实例引用。
 */
public class Net {

    public OkHttpClient client() {
        return OkHttp.client();
    }

    /** 同步 GET，返回响应文本；失败返回空串（与 OkHttp.string 同口径）。 */
    public static String get(String url) {
        return OkHttp.string(url, null);
    }

    public static String get(String url, Map<String, String> headers) {
        return OkHttp.string(url, headers);
    }

    /** 同步 GET，返回响应字节；失败返回空数组。 */
    public static byte[] getBytes(String url, Map<String, String> headers) {
        return OkHttp.bytes(url, headers);
    }

    /** 阻塞等待（爬虫限速/重试间隔常用）；被中断时恢复中断标记。 */
    public static void sleep(long millis) {
        if (millis <= 0) return;
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
