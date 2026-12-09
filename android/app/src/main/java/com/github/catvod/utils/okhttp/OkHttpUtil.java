package com.github.catvod.utils.okhttp;

import com.github.catvod.net.OkHttp;

import java.util.Map;

import okhttp3.OkHttpClient;

/**
 * 老版 TVBox 爬虫的网络入口兼容层（宿主自写）：转发到 net.OkHttp，
 * 让 import 本包的老 jar 不至于因缺类加载失败。
 */
public class OkHttpUtil {

    public static OkHttpClient defaultClient() {
        return OkHttp.client();
    }

    public static String string(String url) {
        return OkHttp.string(url);
    }

    public static String string(String url, Map<String, String> headers) {
        return OkHttp.string(url, headers);
    }

    public static String post(String url, Map<String, String> params) {
        return OkHttp.post(url, params);
    }

    public static String post(String url, Map<String, String> params,
                              Map<String, String> headers) {
        return OkHttp.post(url, params, headers);
    }
}
