package com.github.catvod.crawler;

import android.app.Activity;
import android.content.Context;

import com.github.catvod.Proxy;
import com.github.catvod.Runtime;
import com.github.catvod.bean.Result;
import com.github.catvod.net.Net;
import com.github.catvod.utils.Dialog;
import com.github.catvod.utils.Js;
import com.github.catvod.utils.Local;

import org.json.JSONObject;

import java.util.Collections;
import java.util.function.Consumer;

import okhttp3.Dns;

import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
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
public class Spider implements AutoCloseable {

    /** 站点配置里的 ext 原文（init 时传入）。 */
    protected String extend = "";

    /**
     * 宿主 Context（init 时注入）。不少 jar 编译时按基类带 context 字段
     * 引用（如 {@code context.getCacheDir()}），基类不存就会 NPE；
     * 子类覆写 init 又不调 super 时，SpiderBridge 还会反射补注入本字段。
     */
    protected Context context;

    /** 同 context 的别名（不少 jar 按基类 mContext 字段引用）。 */
    protected Context mContext;

    /** 站点 key（宿主 init 前注入；proxy 路由/缓存区分站点用）。
     *  必须 public：新版 jar 按 public 字段编译引用，protected
     *  会让 jar 内其它类读 siteKey 时 IllegalAccessError。 */
    public String siteKey = "";

    /** 宿主网络句柄（部分 jar 直接读 Spider.net）。 */
    public Net net = new Net();

    /** 站点级本地存储（新版 jar 按基类字段引用，引擎 init 前注入）。 */
    public Local local;

    /** 内嵌 JS 求值（宿主无 QuickJS，eval 降级空串，见 utils.Js）。 */
    public final Js js = new Js();

    private final Dialog dialog = new Dialog();

    protected SpiderApi api;

    /** 宿主注入 SpiderApi（日志/代理地址/批量请求）。 */
    public void initApi(SpiderApi api) {
        this.api = api;
    }

    /** 当前 Activity（网盘登录/二维码/剪贴板靠它）；宿主 MainActivity
     *  注册进 Runtime，未注册或已销毁时返回 null。 */
    public Activity getActivity() {
        return Runtime.activity();
    }

    /** 爬虫弹窗（登录/验证码）；宿主未注册弹窗实现时空结果降级。 */
    public JSONObject dialog(JSONObject options) throws Exception {
        return dialog(options, null);
    }

    public JSONObject dialog(JSONObject options, Dialog.Callback callback)
            throws Exception {
        return dialog.show(options, callback);
    }

    public final void closeDialog() {
        dialog.close();
    }

    /** 弹幕地址（spider://<siteKey>/<id>，宿主按 siteKey 路由）。 */
    public String danmakuUrl(String id) {
        return danmakuUrl(siteKey, id);
    }

    public static String danmakuUrl(String siteKey, String id) {
        if (siteKey == null || siteKey.isEmpty()
                || id == null || id.isEmpty()) {
            throw new IllegalArgumentException(
                    "Danmaku requires a site key and ID");
        }
        return "spider://" + siteKey + "/" + id;
    }

    /** 安全 DNS（部分 jar 静态调用）；糖果用系统 DNS。 */
    public static Dns safeDns() {
        return Dns.SYSTEM;
    }

    public void init(Context context, String extend) throws Exception {
        if (context != null) {
            this.context = context;
            this.mContext = context;
        }
        // 老版 jar 只覆写 init(String)（解析 ext、建 helper），
        // 新版 jar 只覆写 init(Context)；两个都转调，任一覆写
        // 都能跑到。不转调会出现 home 正常、detail 因 helper
        // 未建/Context 为 null 抛 getPackageName() on null 的
        // NPE（热播 AppRJ 实测）。
        init(context);
        init(extend);
    }

    public void init(String extend) throws Exception {
        this.extend = extend == null ? "" : extend;
    }

    public void init(Context context) throws Exception {
        if (context != null) {
            this.context = context;
            this.mContext = context;
        }
    }

    /** 宿主注入站点 key（init 前调用，子类覆写 init 也能拿到）。 */
    public void setSiteKey(String siteKey) {
        this.siteKey = siteKey == null ? "" : siteKey;
    }

    public String getSiteKey() {
        return siteKey == null ? "" : siteKey;
    }

    /** 空结果 JSON（无内容时返回，宿主解析为空列表不报错）。 */
    public String empty() {
        return Result.empty().string();
    }

    /** 本地代理入口地址（9978 /proxy），拼 do 参数走 proxy 回调。 */
    public String proxyLocal() {
        return Proxy.getUrl();
    }

    /** 本地代理地址（无参版，新版 jar 常用）。 */
    public String proxyUrl() {
        return proxyUrl(Collections.emptyMap());
    }

    /** 本地代理地址 + 编码后的参数（自动带 do=ck 与 siteKey）。 */
    public String proxyUrl(Map<String, String> params) {
        return proxyUrl(params, true);
    }

    public String proxyUrl(Map<String, String> params, boolean local) {
        StringBuilder url = new StringBuilder(Proxy.getUrl(local));
        url.append("?do=ck");
        if (siteKey != null && !siteKey.isEmpty()) {
            url.append("&siteKey=").append(encode(siteKey));
        }
        if (params != null) {
            for (Map.Entry<String, String> entry : params.entrySet()) {
                if (entry.getKey() == null || entry.getValue() == null) {
                    continue;
                }
                if ("do".equals(entry.getKey())
                        || "siteKey".equals(entry.getKey())) {
                    continue;
                }
                url.append('&').append(encode(entry.getKey()))
                        .append('=').append(encode(entry.getValue()));
            }
        }
        return url.toString();
    }

    private static String encode(String value) {
        try {
            return URLEncoder.encode(value, StandardCharsets.UTF_8.name());
        } catch (Exception e) {
            return value;
        }
    }

    /**
     * 站点动作入口（详情页 action 卡片点击等）：返回 JSON 字符串
     * （如 {msg:...} 宿主弹提示），默认无动作返回空串。
     */
    public String action(String action) throws Exception {
        return "";
    }

    /** 宿主注入的 Context；字段未注入时回退 Runtime 的宿主 Context。 */
    public Context getContext() {
        if (context != null) return context;
        if (mContext != null) return mContext;
        return Runtime.context();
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

    /** 是否需要手动嗅探（WebView 抓包）。宿主已支持网页嗅探，默认 false。 */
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

    /** 直播内容（live 站点入口），默认空。 */
    public String liveContent(String url) throws Exception {
        return "";
    }

    /** 实时弹幕订阅，默认不支持。 */
    public AutoCloseable danmaku(String id, Consumer<JSONObject> emit)
            throws Exception {
        throw new UnsupportedOperationException(
                "Spider does not support live danmaku");
    }

    public void destroy() {
    }

    @Override
    public void close() {
        closeDialog();
        try {
            js.close();
        } catch (Throwable ignored) {
        }
        try {
            if (net != null) net.close();
        } catch (Throwable ignored) {
        }
    }

    public String getExtend() {
        return extend;
    }
}
