package com.github.catvod.crawler;

import android.content.Context;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * 糖果自写的爬虫宿主基类（兼容 FongMi/catvod 的 csp_* jar 入口签名）。
 *
 * <p>jar 里的爬虫通常 {@code extends Spider} 并覆写下面的入口方法，
 * 返回值是 JSON 字符串（结构见 bean.Result / bean.Vod 的字段命名）。
 * 本类只提供默认空实现与 ext 保存，不包含任何第三方源码。
 */
public class Spider {

    /** 站点配置里的 ext 原文（init 时传入）。 */
    protected String extend = "";

    public void init(Context context, String extend) throws Exception {
        this.extend = extend == null ? "" : extend;
    }

    public void init(String extend) throws Exception {
        this.extend = extend == null ? "" : extend;
    }

    public void init(Context context) throws Exception {
    }

    public String homeContent(boolean filter) throws Exception {
        return "";
    }

    public String homeVideoContent() throws Exception {
        return "";
    }

    public String categoryContent(String tid, String pg, boolean filter,
                                  HashMap<String, String> extend) throws Exception {
        return "";
    }

    public String detailContent(List<String> ids) throws Exception {
        return "";
    }

    public String searchContent(String key, boolean quick) throws Exception {
        return "";
    }

    public String searchContent(String key, boolean quick, String pg) throws Exception {
        return searchContent(key, quick);
    }

    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        return "";
    }

    /** 播放地址嗅探：返回 true 表示该 URL 是可直接播放的媒体地址。 */
    public boolean isVideoFormat(String url) throws Exception {
        return false;
    }

    /** 是否需要手动嗅探（WebView 抓包）。糖果暂不支持，默认 false。 */
    public boolean manualVideoCheck() throws Exception {
        return false;
    }

    /** 本地代理回调（部分爬虫用它转发分片/图片）。糖果暂未接代理服务。 */
    public Object[] proxy(Map<String, String> params) throws Exception {
        return null;
    }

    public void destroy() {
    }

    public String getExtend() {
        return extend;
    }
}
