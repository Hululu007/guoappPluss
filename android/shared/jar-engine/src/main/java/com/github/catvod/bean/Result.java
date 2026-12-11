package com.github.catvod.bean;

import com.google.gson.Gson;
import com.google.gson.JsonElement;
import com.google.gson.JsonParser;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 爬虫结果 bean（宿主提供，字段与链式方法与 FongMi 约定一致，
 * 实现为糖果自己的）：string() 序列化为入口返回的 JSON。
 */
public class Result {

    public List<Class> classes;
    public LinkedHashMap<String, List<Filter>> filters;
    public List<Vod> list;
    public Object url;
    public String header;
    public String format;
    public String click;
    public String msg;
    public int parse;
    public int jx;
    public Integer page;
    public Integer pagecount;
    public Integer limit;
    public Integer total;
    public List<Danmaku> danmaku;
    public List<Sub> subs;
    public Drm drm;
    public List<SkipSegment> skipSegments;
    public Web web;
    public Style style;
    public Cate cate;

    public Result() {
    }

    public static Result get() {
        return new Result();
    }

    public static Result objectFrom(String json) {
        return new Gson().fromJson(json, Result.class);
    }

    public static String error(String msg) {
        return get().msg(msg).string();
    }

    public static String notify(String msg) {
        return get().msg(msg).string();
    }

    public Result classes(List<Class> classes) { this.classes = classes; return this; }
    public Result list(List<Vod> list) { this.list = list; return this; }
    public Result vod(Vod vod) {
        this.list = new ArrayList<>(java.util.Collections.singletonList(vod));
        return this;
    }
    public Result vod(List<Vod> list) { this.list = list; return this; }
    public Result url(String url) { this.url = url; return this; }
    public Result url(List<String> url) { this.url = url; return this; }
    public Result header(Map<String, String> header) {
        this.header = header == null ? null : new Gson().toJson(header);
        return this;
    }
    public Result format(String format) { this.format = format; return this; }
    public Result click(String click) { this.click = click; return this; }
    public Result msg(String msg) { this.msg = msg; return this; }
    public Result parse() { this.parse = 1; return this; }
    public Result parse(int parse) { this.parse = parse; return this; }
    public Result jx() { this.jx = 1; return this; }
    public Result m3u8() { this.format = "application/x-mpegURL"; return this; }
    public Result dash() { this.format = "application/dash+xml"; return this; }
    public Result rtsp() { this.format = "application/x-rtsp"; return this; }
    public Result octet() { this.format = "application/octet-stream"; return this; }
    public Result chrome() { this.click = "chrome"; return this; }
    public Result danmaku(List<Danmaku> danmaku) { this.danmaku = danmaku; return this; }
    public Result subs(List<Sub> subs) { this.subs = subs; return this; }
    public Result drm(Drm drm) { this.drm = drm; return this; }
    public Result page() { return page(1, 1, 0, 0); }
    public Result page(int page, int pagecount, int limit, int total) {
        this.page = page;
        this.pagecount = pagecount;
        this.limit = limit;
        this.total = total;
        return this;
    }
    public Result filters(LinkedHashMap<String, List<Filter>> filters) {
        this.filters = filters;
        return this;
    }
    public Result filters(JsonElement filters) {
        this.filters = parseFilters(filters);
        return this;
    }
    public Result filters(JSONObject filters) {
        this.filters = filters == null ? null
                : parseFilters(JsonParser.parseString(filters.toString()));
        return this;
    }

    public List<Vod> getList() {
        return list == null ? java.util.Collections.emptyList() : list;
    }

    public String string() {
        return new Gson().toJson(this);
    }

    public static String string(Vod vod) {
        return get().vod(vod).string();
    }

    public static String string(List<Vod> list) {
        return get().vod(list).string();
    }

    public static String string(List<Class> classes, List<Vod> list) {
        return get().classes(classes).vod(list).string();
    }

    public static String string(List<Class> classes, JsonElement filters) {
        return get().classes(classes).filters(filters).string();
    }

    public static String string(List<Class> classes, LinkedHashMap<String, List<Filter>> filters) {
        return get().classes(classes).filters(filters).string();
    }

    public static String string(List<Class> classes, JSONObject filters) {
        return get().classes(classes).filters(filters).string();
    }

    public static String string(List<Class> classes, List<Vod> list, JsonElement filters) {
        return get().classes(classes).vod(list).filters(filters).string();
    }

    public static String string(List<Class> classes, List<Vod> list,
                                LinkedHashMap<String, List<Filter>> filters) {
        return get().classes(classes).vod(list).filters(filters).string();
    }

    public static String string(List<Class> classes, List<Vod> list, JSONObject filters) {
        return get().classes(classes).vod(list).filters(filters).string();
    }

    @Override
    public String toString() {
        return string();
    }

    private static LinkedHashMap<String, List<Filter>> parseFilters(JsonElement element) {
        if (element == null || !element.isJsonObject()) return null;
        LinkedHashMap<String, List<Filter>> result = new LinkedHashMap<>();
        Gson gson = new Gson();
        for (Map.Entry<String, JsonElement> entry : element.getAsJsonObject().entrySet()) {
            List<Filter> filters = new ArrayList<>();
            if (entry.getValue().isJsonArray()) {
                for (JsonElement item : entry.getValue().getAsJsonArray()) {
                    filters.add(gson.fromJson(item, Filter.class));
                }
            }
            result.put(entry.getKey(), filters);
        }
        return result;
    }
}
