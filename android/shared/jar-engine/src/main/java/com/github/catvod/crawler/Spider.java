package com.github.catvod.crawler;

import android.content.Context;

import com.github.catvod.spider.Proxy;

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

import okhttp3.Dns;
import okhttp3.OkHttpClient;

/**
 * Java jar 爬虫基类（宿主提供，入口签名与 FongMi 约定一致，
 * 实现为糖果自己的）。jar 内子类继承本类；DexClassLoader 父优先
 * 委托保证基类只有引擎一份，子类实例可 cast。
 * 入口默认返回空结果，子类按需覆写；未覆写不报错。
 */
public abstract class Spider {

    protected Context context;
    protected String siteKey = "";

    private static volatile OkHttpClient sharedClient;

    public void init(Context context) throws Exception {
        this.context = context;
    }

    public void init(Context context, String extend) throws Exception {
        this.context = context;
    }

    /** 引擎注入站点 key（代理分发与缓存隔离），子类勿覆写。 */
    public final void setSiteKey(String siteKey) {
        this.siteKey = siteKey == null ? "" : siteKey;
    }

    public String getSiteKey() {
        return siteKey;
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
        return searchContent(key, quick, "1");
    }

    public String searchContent(String key, boolean quick, String pg) throws Exception {
        return "";
    }

    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        return "";
    }

    public String liveContent(String url) throws Exception {
        return "";
    }

    public boolean manualVideoCheck() throws Exception {
        return false;
    }

    public boolean isVideoFormat(String url) throws Exception {
        return false;
    }

    /** 本地代理入口：返回 [status, mime, body, headers?]。 */
    public Object[] proxy(Map<String, String> params) throws Exception {
        return null;
    }

    public String action(String action) throws Exception {
        return "";
    }

    public String danmaku(String id) throws Exception {
        return "";
    }

    public void destroy() {
    }

    /** 共享 OkHttpClient（jar 爬虫高频入口，签名与约定一致）。 */
    public OkHttpClient client() {
        OkHttpClient client = sharedClient;
        if (client == null) {
            synchronized (Spider.class) {
                if (sharedClient == null) {
                    sharedClient = new OkHttpClient.Builder()
                            .connectTimeout(15, TimeUnit.SECONDS)
                            .readTimeout(30, TimeUnit.SECONDS)
                            .writeTimeout(30, TimeUnit.SECONDS)
                            .followRedirects(true)
                            .followSslRedirects(true)
                            .build();
                }
                client = sharedClient;
            }
        }
        return client;
    }

    public Dns safeDns() {
        return Dns.SYSTEM;
    }

    /** 本地代理 URL（带 siteKey 分发），params 为业务参数。 */
    public String proxyUrl(Map<String, String> params) {
        return Proxy.getUrl(siteKey, params);
    }

    public String getProxyUrl(Map<String, String> params) {
        return proxyUrl(params);
    }

    public String danmakuUrl(String id) {
        return Proxy.getUrl(siteKey, new java.util.HashMap<String, String>() {{
            put("type", "danmu");
            put("id", id);
        }});
    }

    public String getDanmakuUrl(String id) {
        return danmakuUrl(id);
    }
}
