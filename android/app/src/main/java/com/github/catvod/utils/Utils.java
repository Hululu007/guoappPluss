package com.github.catvod.utils;

import android.util.Base64;

import java.io.UnsupportedEncodingException;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** 通用工具（宿主自写）：编码、摘要、字符串截取等爬虫高频小函数。 */
public class Utils {

    public static String md5(String text) {
        if (text == null) return "";
        try {
            MessageDigest digest = MessageDigest.getInstance("MD5");
            byte[] bytes = digest.digest(text.getBytes(StandardCharsets.UTF_8));
            StringBuilder builder = new StringBuilder(bytes.length * 2);
            for (byte b : bytes) {
                builder.append(String.format(Locale.US, "%02x", b & 0xff));
            }
            return builder.toString();
        } catch (Exception e) {
            return "";
        }
    }

    /** 大写 MD5（部分站点签名要求）。 */
    public static String MD5(String text) {
        return md5(text).toUpperCase(Locale.US);
    }

    public static String sha1(String text) {
        return digest("SHA-1", text);
    }

    public static String sha256(String text) {
        return digest("SHA-256", text);
    }

    private static String digest(String algorithm, String text) {
        if (text == null) return "";
        try {
            MessageDigest digest = MessageDigest.getInstance(algorithm);
            byte[] bytes = digest.digest(text.getBytes(StandardCharsets.UTF_8));
            StringBuilder builder = new StringBuilder(bytes.length * 2);
            for (byte b : bytes) {
                builder.append(String.format(Locale.US, "%02x", b & 0xff));
            }
            return builder.toString();
        } catch (Exception e) {
            return "";
        }
    }

    public static String base64Encode(String text) {
        if (text == null) return "";
        return Base64.encodeToString(text.getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP);
    }

    public static String base64Decode(String text) {
        if (text == null) return "";
        try {
            return new String(Base64.decode(text, Base64.DEFAULT), StandardCharsets.UTF_8);
        } catch (IllegalArgumentException e) {
            return "";
        }
    }

    public static String urlEncode(String text) {
        if (text == null) return "";
        try {
            return URLEncoder.encode(text, "UTF-8");
        } catch (UnsupportedEncodingException e) {
            return text;
        }
    }

    public static String urlDecode(String text) {
        if (text == null) return "";
        try {
            return URLDecoder.decode(text, "UTF-8");
        } catch (Exception e) {
            return text;
        }
    }

    public static boolean isEmpty(String text) {
        return text == null || text.trim().isEmpty();
    }

    public static String substring(String text, String start, String end) {
        if (text == null) return "";
        int from = start == null || start.isEmpty() ? 0 : text.indexOf(start);
        if (from < 0) return "";
        from += start == null ? 0 : start.length();
        int to = end == null || end.isEmpty() ? text.length() : text.indexOf(end, from);
        if (to < 0) to = text.length();
        return text.substring(from, to);
    }

    /** 正则取第一个捕获组，取不到返回空串。 */
    public static String match(String regex, String text) {
        if (regex == null || text == null) return "";
        Matcher matcher = Pattern.compile(regex).matcher(text);
        if (!matcher.find()) return "";
        return matcher.groupCount() >= 1 && matcher.group(1) != null
                ? matcher.group(1) : matcher.group();
    }

    public static String fixUrl(String base, String url) {
        if (url == null || url.isEmpty()) return "";
        if (url.startsWith("http://") || url.startsWith("https://")) return url;
        if (base == null || base.isEmpty()) return url;
        try {
            return new java.net.URL(new java.net.URL(base), url).toString();
        } catch (Exception e) {
            return url;
        }
    }

    public static void sleep(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
