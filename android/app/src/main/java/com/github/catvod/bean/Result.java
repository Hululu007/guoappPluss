package com.github.catvod.bean;

import com.github.catvod.utils.Json;
import com.google.gson.annotations.SerializedName;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 爬虫统一返回结构（宿主自写 bean）。
 *
 * <p>homeContent 用 class+filters+list，categoryContent 用 list+分页，
 * playerContent 用 url/parse/jx/header/subs。{@link #string()} 序列化为
 * JSON 字符串，字段名与 TVBox/FongMi 约定一致。
 */
public class Result {

    @SerializedName("class")
    private List<Class> clazz;
    private List<Vod> list;
    private Map<String, List<Filter>> filters;
    private Integer page;
    private Integer pagecount;
    private Integer limit;
    private Integer total;
    private String url;
    private Integer parse;
    private Integer jx;
    private Map<String, String> header;
    private List<Sub> subs;
    private List<Danmaku> danmaku;
    private String msg;
    private String playUrl;
    private String flag;
    private String format;
    private String danmakuUrl;

    public Result() {
    }

    // ------------------------------------------------------------ 静态构造

    public static Result empty() {
        Result result = new Result();
        result.list = Collections.emptyList();
        return result;
    }

    public static Result list(List<Vod> list) {
        Result result = new Result();
        result.list = list;
        return result;
    }

    public static Result vod(Vod vod) {
        return list(Collections.singletonList(vod));
    }

    public static Result error(String msg) {
        Result result = new Result();
        result.msg = msg;
        result.list = Collections.emptyList();
        return result;
    }

    // ------------------------------------------------------------ 链式设置

    public Result clazz(List<Class> clazz) {
        this.clazz = clazz;
        return this;
    }

    public Result filters(Map<String, List<Filter>> filters) {
        this.filters = filters;
        return this;
    }

    public Result list(List<Vod> list, int page, int pagecount, int limit, int total) {
        this.list = list;
        this.page = page;
        this.pagecount = pagecount;
        this.limit = limit;
        this.total = total;
        return this;
    }

    public Result page(int page, int pagecount, int limit, int total) {
        this.page = page;
        this.pagecount = pagecount;
        this.limit = limit;
        this.total = total;
        return this;
    }

    public Result url(String url) {
        this.url = url;
        return this;
    }

    public Result parse(int parse) {
        this.parse = parse;
        return this;
    }

    public Result jx(int jx) {
        this.jx = jx;
        return this;
    }

    public Result header(Map<String, String> header) {
        this.header = header;
        return this;
    }

    public Result header(String key, String value) {
        if (this.header == null) this.header = new LinkedHashMap<>();
        this.header.put(key, value);
        return this;
    }

    public Result subs(List<Sub> subs) {
        this.subs = subs;
        return this;
    }

    public Result danmaku(List<Danmaku> danmaku) {
        this.danmaku = danmaku;
        return this;
    }

    public Result msg(String msg) {
        this.msg = msg;
        return this;
    }

    // ------------------------------------------------------------ 访问器

    public List<Class> getClazz() { return clazz; }
    public void setClazz(List<Class> clazz) { this.clazz = clazz; }
    public List<Vod> getList() { return list; }
    public void setList(List<Vod> list) { this.list = list; }
    public Map<String, List<Filter>> getFilters() { return filters; }
    public void setFilters(Map<String, List<Filter>> filters) { this.filters = filters; }
    public Integer getPage() { return page; }
    public void setPage(Integer page) { this.page = page; }
    public Integer getPagecount() { return pagecount; }
    public void setPagecount(Integer pagecount) { this.pagecount = pagecount; }
    public Integer getLimit() { return limit; }
    public void setLimit(Integer limit) { this.limit = limit; }
    public Integer getTotal() { return total; }
    public void setTotal(Integer total) { this.total = total; }
    public String getUrl() { return url; }
    public void setUrl(String url) { this.url = url; }
    public Integer getParse() { return parse; }
    public void setParse(Integer parse) { this.parse = parse; }
    public Integer getJx() { return jx; }
    public void setJx(Integer jx) { this.jx = jx; }
    public Map<String, String> getHeader() { return header; }
    public void setHeader(Map<String, String> header) { this.header = header; }
    public List<Sub> getSubs() { return subs; }
    public void setSubs(List<Sub> subs) { this.subs = subs; }
    public List<Danmaku> getDanmaku() { return danmaku; }
    public void setDanmaku(List<Danmaku> danmaku) { this.danmaku = danmaku; }
    public String getMsg() { return msg; }
    public void setMsg(String msg) { this.msg = msg; }
    public String getPlayUrl() { return playUrl; }
    public void setPlayUrl(String playUrl) { this.playUrl = playUrl; }
    public String getFlag() { return flag; }
    public void setFlag(String flag) { this.flag = flag; }
    public String getFormat() { return format; }
    public void setFormat(String format) { this.format = format; }
    public String getDanmakuUrl() { return danmakuUrl; }
    public void setDanmakuUrl(String danmakuUrl) { this.danmakuUrl = danmakuUrl; }

    /** 序列化为 JSON 字符串（爬虫入口的典型返回值）。 */
    public String string() {
        return Json.toJson(this);
    }

    @Override
    public String toString() {
        return string();
    }
}
