package com.github.catvod.spider;

import java.io.UnsupportedEncodingException;
import java.net.URLEncoder;
import java.security.SecureRandom;
import java.util.Map;

/**
 * 本地代理地址生成（宿主提供）：引擎本地服务端口由引擎注入，
 * 默认 FongMi 约定 9978。jar 内自带 Proxy 时父优先委托到本类，
 * 保证端口与引擎实际监听一致。
 */
public class Proxy {

    private static volatile int port = 9978;

    // 本地代理令牌：进程内随机生成，getUrl 生成的地址都带上；
    // 引擎校验后才分发/读文件，防同机其他应用直连 9978
    // 滥用爬虫代理或读本地导入包文件。
    private static final String TOKEN = generateToken();

    private static String generateToken() {
        byte[] raw = new byte[16];
        new SecureRandom().nextBytes(raw);
        StringBuilder builder = new StringBuilder();
        for (byte value : raw) builder.append(String.format("%02x", value));
        return builder.toString();
    }

    public static String getToken() {
        return TOKEN;
    }

    public static void setPort(int value) {
        if (value > 0) port = value;
    }

    public static int getPort() {
        return port;
    }

    public static String getUrl() {
        return "http://127.0.0.1:" + port + "/proxy?do=ck&__jarToken=" + TOKEN;
    }

    public static String getUrl(String siteKey, Map<String, String> params) {
        StringBuilder url = new StringBuilder(getUrl());
        if (siteKey != null && !siteKey.isEmpty()) {
            url.append("&siteKey=").append(encode(siteKey));
        }
        if (params != null) {
            for (Map.Entry<String, String> entry : params.entrySet()) {
                url.append('&').append(encode(entry.getKey()))
                        .append('=').append(encode(entry.getValue()));
            }
        }
        return url.toString();
    }

    private static String encode(String value) {
        try {
            return URLEncoder.encode(value == null ? "" : value, "UTF-8");
        } catch (UnsupportedEncodingException e) {
            return value == null ? "" : value;
        }
    }
}
