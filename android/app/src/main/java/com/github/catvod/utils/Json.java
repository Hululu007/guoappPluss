package com.github.catvod.utils;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonElement;
import com.google.gson.JsonParser;
import com.google.gson.reflect.TypeToken;

import java.lang.reflect.Type;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/** JSON 工具（宿主自写，基于 Gson）：爬虫常用的解析/序列化静态面。 */
public class Json {

    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();

    public static Gson gson() {
        return GSON;
    }

    public static String toJson(Object value) {
        return value == null ? "" : GSON.toJson(value);
    }

    public static JsonElement parse(String json) {
        if (json == null || json.trim().isEmpty()) return null;
        return JsonParser.parseString(json);
    }

    public static <T> T fromJson(String json, Class<T> type) {
        if (json == null || json.trim().isEmpty()) return null;
        return GSON.fromJson(json, type);
    }

    public static <T> T fromJson(String json, Type type) {
        if (json == null || json.trim().isEmpty()) return null;
        return GSON.fromJson(json, type);
    }

    public static Map<String, Object> toMap(String json) {
        if (json == null || json.trim().isEmpty()) return Collections.emptyMap();
        Map<String, Object> map = GSON.fromJson(
                json, new TypeToken<Map<String, Object>>() { }.getType());
        return map == null ? Collections.emptyMap() : map;
    }

    public static List<Object> toList(String json) {
        if (json == null || json.trim().isEmpty()) return Collections.emptyList();
        List<Object> list = GSON.fromJson(
                json, new TypeToken<List<Object>>() { }.getType());
        return list == null ? Collections.emptyList() : list;
    }

    /** 安全取字符串：null/缺失返回空串，数字等转文本。 */
    public static String safeString(JsonElement element) {
        if (element == null || element.isJsonNull()) return "";
        if (element.isJsonPrimitive()) return element.getAsString();
        return element.toString();
    }

    public static boolean isEmpty(String json) {
        return json == null || json.trim().isEmpty() || "{}".equals(json.trim());
    }
}
