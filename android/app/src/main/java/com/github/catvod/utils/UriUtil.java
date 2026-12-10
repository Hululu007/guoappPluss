package com.github.catvod.utils;

import java.net.URI;
import java.util.Locale;

/**
 * URL 工具（宿主自写兼容面）：爬虫解析相对链接时用。
 * resolve(base, relative) 按 RFC 3986 把相对地址补成绝对地址；
 * relative 已是绝对地址（带 scheme）时原样返回，解析失败也原样返回，
 * 不抛异常打断爬虫。
 */
public class UriUtil {

    public static String resolve(String base, String relative) {
        if (relative == null || relative.isEmpty()) return relative == null ? "" : relative;
        if (hasScheme(relative)) return relative;
        if (base == null || base.isEmpty()) return relative;
        try {
            URI baseUri = new URI(base);
            if (relative.startsWith("//")) {
                String scheme = baseUri.getScheme();
                return (scheme == null ? "http" : scheme) + ":" + relative;
            }
            return baseUri.resolve(relative).toString();
        } catch (Exception failure) {
            return relative;
        }
    }

    /** 是否带 scheme（如 http:、https:、magnet:、file:）。 */
    public static boolean hasScheme(String url) {
        if (url == null) return false;
        int colon = url.indexOf(':');
        if (colon <= 0) return false;
        for (int i = 0; i < colon; i++) {
            char c = url.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                    || (i > 0 && ((c >= '0' && c <= '9')
                    || c == '+' || c == '-' || c == '.'));
            if (!ok) return false;
        }
        return true;
    }

    /** 取 URL 的 host（小写）；解析不出返回空串。 */
    public static String host(String url) {
        try {
            String host = new URI(url).getHost();
            return host == null ? "" : host.toLowerCase(Locale.ROOT);
        } catch (Exception failure) {
            return "";
        }
    }
}
