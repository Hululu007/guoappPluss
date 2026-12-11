package com.github.catvod.utils;

import com.google.gson.Gson;
import com.google.gson.JsonElement;
import com.google.gson.JsonParser;

/** JSON 工具（宿主提供，常用面）。 */
public class Json {

    private static final Gson GSON = new Gson();

    public static String toJson(Object value) {
        return GSON.toJson(value);
    }

    public static <T> T parse(String json, Class<T> type) {
        return GSON.fromJson(json, type);
    }

    public static JsonElement parse(String json) {
        return JsonParser.parseString(json);
    }

    public static boolean isJson(String text) {
        if (text == null) return false;
        String trimmed = text.trim();
        return trimmed.startsWith("{") || trimmed.startsWith("[");
    }
}
