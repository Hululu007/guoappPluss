package com.github.catvod.crawler;

import com.github.catvod.net.OkHttp;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import java.util.HashMap;
import java.util.Map;

/**
 * 爬虫宿主 API（自写兼容面）：部分 csp_* jar 通过 Spider.initApi 拿到本对象，
 * 用它打日志、拼本地代理地址、批量请求与网页解析。糖果暂无本地代理服务，
 * getAddress 返回空串，webParse 直接返回原地址，multiReq 走宿主 OkHttp 串行执行。
 */
public class SpiderApi {

    public void log(String message) {
        SpiderDebug.log(message);
    }

    /** 本地代理地址；糖果未提供代理服务，返回空串让爬虫走直连。 */
    public String getAddress(boolean local) {
        return "";
    }

    public String getPort() {
        return "";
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

    /** 网页嗅探解析；糖果暂无 WebView 嗅探，返回空串表示未解析出直链。 */
    public String webParse(String url, String header) {
        return "";
    }
}
