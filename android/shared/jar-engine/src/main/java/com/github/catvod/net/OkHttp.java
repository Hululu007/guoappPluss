package com.github.catvod.net;

import java.io.IOException;
import java.util.Map;
import java.util.concurrent.TimeUnit;

import okhttp3.FormBody;
import okhttp3.Headers;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

/** 网络工具（宿主提供，常用面）：同步请求返回正文/Response。 */
public class OkHttp {

    private static final OkHttpClient CLIENT = new OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .build();

    public static OkHttpClient client() {
        return CLIENT;
    }

    public static String get(String url) {
        return get(url, null);
    }

    public static String get(String url, Map<String, String> headers) {
        try (Response response = newCall(url, headers, null).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    public static Response getResponse(String url, Map<String, String> headers) throws IOException {
        return newCall(url, headers, null).execute();
    }

    public static String post(String url, Map<String, String> params) {
        return post(url, params, null);
    }

    public static String post(String url, Map<String, String> params,
                              Map<String, String> headers) {
        FormBody.Builder body = new FormBody.Builder();
        if (params != null) {
            for (Map.Entry<String, String> entry : params.entrySet()) {
                body.add(entry.getKey(), entry.getValue() == null ? "" : entry.getValue());
            }
        }
        try (Response response = newCall(url, headers, body.build()).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    public static String post(String url, String json) {
        RequestBody body = RequestBody.create(json,
                okhttp3.MediaType.parse("application/json; charset=utf-8"));
        try (Response response = newCall(url, null, body).execute()) {
            return response.body() == null ? "" : response.body().string();
        } catch (IOException e) {
            return "";
        }
    }

    private static okhttp3.Call newCall(String url, Map<String, String> headers,
                                        RequestBody body) {
        Request.Builder builder = new Request.Builder().url(url);
        if (headers != null && !headers.isEmpty()) {
            builder.headers(Headers.of(headers));
        }
        if (body != null) builder.post(body);
        return CLIENT.newCall(builder.build());
    }
}
