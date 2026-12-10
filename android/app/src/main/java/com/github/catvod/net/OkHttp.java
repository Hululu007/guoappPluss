package com.github.catvod.net;

import java.io.IOException;
import java.util.Map;
import java.util.concurrent.TimeUnit;

import okhttp3.FormBody;
import okhttp3.Headers;
import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

/**
 * 爬虫宿主网络层（自写）：给 csp_* jar 提供的常用静态面。
 * 全部同步阻塞调用，调用方（SpiderBridge）已在后台线程执行。
 */
public class OkHttp {

    private static final String DEFAULT_UA =
            "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
                    + "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36";

    private static volatile OkHttpClient client;

    public static OkHttpClient client() {
        if (client == null) {
            synchronized (OkHttp.class) {
                if (client == null) {
                    client = new OkHttpClient.Builder()
                            .connectTimeout(15, TimeUnit.SECONDS)
                            .readTimeout(20, TimeUnit.SECONDS)
                            .writeTimeout(20, TimeUnit.SECONDS)
                            .followRedirects(true)
                            .followSslRedirects(true)
                            .build();
                }
            }
        }
        return client;
    }

    /** 允许爬虫替换全局 client（例如自带 DNS/代理配置时）。 */
    public static void setClient(OkHttpClient value) {
        client = value;
    }

    public static String string(String url) {
        return string(url, null);
    }

    public static String string(String url, Map<String, String> headers) {
        try (Response response = client().newCall(request(url, headers).build()).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    public static byte[] bytes(String url, Map<String, String> headers) {
        try (Response response = client().newCall(request(url, headers).build()).execute()) {
            return response.body() == null ? new byte[0] : response.body().bytes();
        } catch (IOException e) {
            return new byte[0];
        }
    }

    /** 表单 POST，返回响应文本。 */
    public static String post(String url, Map<String, String> params) {
        return post(url, params, null);
    }

    public static String post(String url, Map<String, String> params,
                              Map<String, String> headers) {
        FormBody.Builder form = new FormBody.Builder();
        if (params != null) {
            for (Map.Entry<String, String> entry : params.entrySet()) {
                form.add(entry.getKey(), entry.getValue() == null ? "" : entry.getValue());
            }
        }
        return execute(request(url, headers).post(form.build()).build());
    }

    /** 原始 body POST（JSON 等），contentType 为空时按 text/plain。 */
    public static String post(String url, String body, Map<String, String> headers) {
        String type = headers == null ? null : headers.get("Content-Type");
        MediaType mediaType = MediaType.parse(type == null ? "text/plain; charset=utf-8" : type);
        RequestBody requestBody = RequestBody.create(body == null ? "" : body, mediaType);
        return execute(request(url, headers).post(requestBody).build());
    }

    /** 透传原始请求，调用方负责关闭 Response。 */
    public static Response newCall(Request request) throws IOException {
        return client().newCall(request).execute();
    }

    /** 带超时（秒）的 GET；timeout<=0 用默认 client。 */
    public static String string(String url, int timeoutSeconds) {
        if (timeoutSeconds <= 0) return string(url, null);
        OkHttpClient timed = client().newBuilder()
                .connectTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .readTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .writeTimeout(timeoutSeconds, TimeUnit.SECONDS)
                .build();
        try (Response response = timed.newCall(
                request(url, null).build()).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    private static String execute(Request request) {
        try (Response response = client().newCall(request).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    private static Request.Builder request(String url, Map<String, String> headers) {
        Request.Builder builder = new Request.Builder().url(url);
        boolean hasUa = false;
        if (headers != null) {
            Headers.Builder headerBuilder = new Headers.Builder();
            for (Map.Entry<String, String> entry : headers.entrySet()) {
                if (entry.getKey() == null || entry.getValue() == null) continue;
                if ("User-Agent".equalsIgnoreCase(entry.getKey())) hasUa = true;
                headerBuilder.add(entry.getKey(), entry.getValue());
            }
            builder.headers(headerBuilder.build());
        }
        if (!hasUa) builder.header("User-Agent", DEFAULT_UA);
        return builder;
    }
}
