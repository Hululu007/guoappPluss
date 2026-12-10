package com.github.catvod.crawler;

import android.app.Activity;
import android.content.Context;

import com.github.catvod.net.Net;

import okhttp3.Dns;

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

    /**
     * 宿主 Context（init 时注入）。不少 jar 编译时按基类带 context 字段
     * 引用（如 {@code context.getCacheDir()}），基类不存就会 NPE；
     * 子类覆写 init 又不调 super 时，SpiderBridge 还会反射补注入本字段。
     */
    protected Context context;

    /** 宿主网络句柄（部分 jar 直接读 Spider.net）。 */
    public Net net = new Net();

    protected SpiderApi api;

    /** 宿主注入 SpiderApi（日志/代理地址/批量请求）。 */
    public void initApi(SpiderApi api) {
        this.api = api;
    }

    /** 当前 Activity；糖果桥只持有 ApplicationContext，返回 null。 */
    public Activity getActivity() {
        return null;
    }

    /** 安全 DNS（部分 jar 静态调用）；糖果用系统 DNS。 */
    public static Dns safeDns() {
        return Dns.SYSTEM;
    }

    public void init(Context context, String extend) throws Exception {
        if (context != null) this.context = context;
        this.extend = extend == null ? "" : extend;
    }

    public void init(String extend) throws Exception {
        this.extend = extend == null ? "" : extend;
    }

    public void init(Context context) throws Exception {
        if (context != null) this.context = context;
    }

    /** 宿主注入的 Context；未 init 时为 null，调用方需判空。 */
    public Context getContext() {
        return context;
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

    /**
     * 本地代理回调：宿主 9978 服务把 /proxy?do=... 参数分发到这里，
     * 返回 Object[]{状态码, Content-Type, InputStream/byte[]/String[, 头 Map]}，
     * 返回 null 表示不处理（宿主再试其它已注册爬虫）。
     */
    public Object[] proxy(Map<String, String> params) throws Exception {
        return null;
    }

    public void destroy() {
    }

    public String getExtend() {
        return extend;
    }
}
