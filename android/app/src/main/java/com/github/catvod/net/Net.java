package com.github.catvod.net;

import java.io.IOException;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

import okhttp3.OkHttpClient;

/**
 * 爬虫宿主网络句柄（自写兼容面）：Spider.net 字段类型，内部复用宿主 OkHttp。
 * get/sleep 既有静态面（Net.get(url)）也可经实例调用（net.get(url)），
 * 两种写法 jar 里都有，Java 允许静态方法经实例引用。
 * 实例面补齐参考宿主常用方法：带超时 get、post、cookie 存取、
 * session、WebSocket connect，缺一个方法 jar 链接期就 NoSuchMethodError。
 */
public class Net {

    /** 按 host 存 cookie（实例级，session 共享同一份）。 */
    private final Map<String, String> cookies;

    public Net() {
        this(new ConcurrentHashMap<>());
    }

    private Net(Map<String, String> cookies) {
        this.cookies = cookies;
    }

    /** 新会话句柄（共享 cookie 表，语义同参考宿主 session）。 */
    public Net session() {
        return new Net(cookies);
    }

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

    /** 带超时（秒）的 GET。 */
    public static String get(String url, int timeout) {
        return OkHttp.string(url, timeout);
    }

    /** 同步 GET，返回响应字节；失败返回空数组。 */
    public static byte[] getBytes(String url, Map<String, String> headers) {
        return OkHttp.bytes(url, headers);
    }

    /** 原始 body POST（JSON 等），失败返回空串。 */
    public String post(String url, String body) {
        return OkHttp.post(url, body, null);
    }

    public String post(String url, String body,
                       Map<String, String> headers) {
        return OkHttp.post(url, body, headers);
    }

    /** 表单 POST。 */
    public String postForm(String url, Map<String, String> params) {
        return OkHttp.post(url, params);
    }

    public String getCookie(String url) {
        String host = hostOf(url);
        String value = host == null ? null : cookies.get(host);
        return value == null ? "" : value;
    }

    public boolean setCookie(String url, String value) {
        String host = hostOf(url);
        if (host == null) return false;
        if (value == null || value.isEmpty()) {
            cookies.remove(host);
        } else {
            cookies.put(host, value);
        }
        return true;
    }

    private static String hostOf(String url) {
        if (url == null) return null;
        try {
            return new java.net.URI(url).getHost();
        } catch (Exception failure) {
            return null;
        }
    }

    /** 打开 WebSocket 长连接（弹幕/直播类站点用）。 */
    public NetSocket connect(String url, String json,
                             NetSocket.Listener listener) throws IOException {
        Map<String, String> headers = new HashMap<>();
        String cookie = getCookie(url);
        if (!cookie.isEmpty()) headers.put("Cookie", cookie);
        return new NetSocket(url, headers, listener);
    }

    public void close() {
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
