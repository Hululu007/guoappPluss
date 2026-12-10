package com.github.catvod.utils;

import com.github.catvod.Runtime;

import org.json.JSONObject;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;

/**
 * 爬虫弹窗入口（自写兼容面）：新版 csp_* jar 按基类
 * {@code Spider.dialog(options)} 引用（网盘登录/验证码等）。
 * 宿主未注册弹窗实现时返回空 JSONObject 降级，不中断爬虫
 * 流程；注册了 Runtime dialog 时同步等结果（60 秒超时）。
 */
public class Dialog implements AutoCloseable {

    public interface Callback {
        void onEvent(String event);
    }

    public JSONObject show(JSONObject options) throws Exception {
        return show(options, null);
    }

    public JSONObject show(JSONObject options, Callback callback)
            throws Exception {
        Function<String, CompletableFuture<String>> bridge = callback == null
                ? null
                : event -> {
                    callback.onEvent(event);
                    return CompletableFuture.completedFuture("");
                };
        CompletableFuture<String> future = Runtime.dialog(
                options == null ? "{}" : options.toString(), bridge);
        if (future == null) return new JSONObject();
        String result = future.get(60, TimeUnit.SECONDS);
        return result == null || result.trim().isEmpty()
                ? new JSONObject() : new JSONObject(result);
    }

    @Override
    public void close() {
    }
}
