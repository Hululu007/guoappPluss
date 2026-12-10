package com.github.catvod.crawler;

import com.github.catvod.net.LocalProxy;
import com.github.catvod.net.WebSniff;
import com.github.catvod.net.OkHttp;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import java.util.HashMap;
import java.util.Map;

/**
 * 爬虫宿主 API（自写兼容面）：部分 csp_* jar 通过 Spider.initApi 拿到本对象，
 * 用它打日志、拼本地代理地址、批量请求与网页解析。本地代理是宿主
 * 9978 服务（见 net.LocalProxy，引擎 init 时启动），webParse 走
 * 静态网页嗅探（见 net.WebSniff），multiReq 走宿主 OkHttp 串行执行。
 */
public class SpiderApi {

    public void log(String message) {
        SpiderDebug.log(message);
    }

    /** 本地代理地址：local=true 回环 127.0.0.1:9978，false 局域网地址。 */
    public String getAddress(boolean local) {
        return LocalProxy.getAddress(local);
    }

    public String getAddress() {
        return LocalProxy.getAddress(true);
    }

    public String getPort() {
        return LocalProxy.getPort();
    }

    /** 批量请求：入参为 [{url, header:{}}] 数组，返回 JSON 数组字符串。 */
    public String multiReq(JsonArray array) {
        JsonArray result = new JsonArray();
        if (array != null) {
            for (JsonElement element : array) {
                String body = "";
                try {
                    JsonObject item = element.getAsJsonObject();
                    String url = item.has("url") ? item.get("url").getAsString() : "";
                    Map<String, String> headers = new HashMap<>();
                    if (item.has("header") && item.get("header").isJsonObject()) {
                        for (Map.Entry<String, JsonElement> entry
                                : item.getAsJsonObject("header").entrySet()) {
                            headers.put(entry.getKey(), entry.getValue().getAsString());
                        }
                    }
                    if (!url.isEmpty()) body = OkHttp.string(url, headers);
                } catch (Exception e) {
                    SpiderDebug.log(e);
                }
                result.add(body);
            }
        }
        return result.toString();
    }

    /**
     * 网页嗅探解析：拉播放网页提取媒体直链（iframe 递归），
     * header 为 JSON 对象字符串（Referer/Cookie/User-Agent 等），
     * 也兼容空串。未解析出返回空串。
     */
    public String webParse(String url, String header) {
        Map<String, String> headers = new HashMap<>();
        if (header != null && !header.trim().isEmpty()) {
            try {
                JsonObject object = com.google.gson.JsonParser
                        .parseString(header).getAsJsonObject();
                for (Map.Entry<String, JsonElement> entry : object.entrySet()) {
                    if (entry.getValue().isJsonPrimitive()) {
                        headers.put(entry.getKey(),
                                entry.getValue().getAsString());
                    }
                }
            } catch (Exception ignored) {
                // header 不是 JSON 时按无头嗅探。
            }
        }
        try {
            return WebSniff.sniff(url, headers);
        } catch (Throwable e) {
            SpiderDebug.log(e);
            return "";
        }
    }
}
