package com.github.catvod;

import com.github.catvod.net.LocalProxy;

/**
 * 本地代理地址入口（自写兼容面）：不少 csp_* jar 直接引用
 * {@code com.github.catvod.Proxy.getUrl()} 拼
 * http://127.0.0.1:9978/proxy?do=... 播放/弹幕地址，宿主没有
 * 这个类就是 NoClassDefFoundError、整站 playerContent 失败。
 * 实际服务是宿主 9978 本地代理（见 net.LocalProxy，引擎 init
 * 时启动，分发回爬虫 proxy(params) 回调）。
 */
public final class Proxy {

    private Proxy() {
    }

    /** 本地代理入口：http://127.0.0.1:9978/proxy。 */
    public static String getUrl() {
        return getUrl(true);
    }

    /** local=true 回环地址，false 局域网地址（投屏/遥控端用）。 */
    public static String getUrl(boolean local) {
        return LocalProxy.getAddress(local) + "/proxy";
    }

    /** 代理端口（9978）。 */
    public static String getPort() {
        return LocalProxy.getPort();
    }
}
