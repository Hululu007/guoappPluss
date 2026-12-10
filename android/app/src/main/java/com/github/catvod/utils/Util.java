package com.github.catvod.utils;

import android.util.Base64;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.util.Enumeration;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 通用工具（自写兼容面）：csp_* jar 常引用 Util.base64/decode/
 * hex2byte/getIp 等，宿主缺类即整站 NoClassDefFoundError。
 */
public final class Util {

    public static final String CHROME =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                    + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";

    private Util() {
    }

    public static String base64(String text) {
        return base64(text == null ? new byte[0]
                : text.getBytes(StandardCharsets.UTF_8));
    }

    public static String base64(byte[] bytes) {
        return base64(bytes, Base64.NO_WRAP);
    }

    public static String base64(String text, int flags) {
        return base64(text == null ? new byte[0]
                : text.getBytes(StandardCharsets.UTF_8), flags);
    }

    public static String base64(byte[] bytes, int flags) {
        return Base64.encodeToString(
                bytes == null ? new byte[0] : bytes, flags);
    }

    public static byte[] decode(String text) {
        return decode(text, Base64.DEFAULT);
    }

    public static byte[] decode(String text, int flags) {
        if (text == null || text.isEmpty()) return new byte[0];
        try {
            return Base64.decode(text, flags);
        } catch (IllegalArgumentException failure) {
            return new byte[0];
        }
    }

    public static byte[] hex2byte(String hex) {
        if (hex == null) return new byte[0];
        String value = hex.trim();
        if (value.length() % 2 != 0) value = "0" + value;
        byte[] out = new byte[value.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(
                    value.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    public static boolean containOrMatch(String text, String regex) {
        if (text == null || regex == null) return false;
        if (text.contains(regex)) return true;
        try {
            return Pattern.compile(regex).matcher(text).find();
        } catch (Exception failure) {
            return false;
        }
    }

    /** 取字符串前 num 个字符（num<=0 返回原文）。 */
    public static String substring(String text, int num) {
        if (text == null) return "";
        if (num <= 0 || text.length() <= num) return text;
        return text.substring(0, num);
    }

    public static String substring(String text) {
        return substring(text, 0);
    }

    /** 局域网 IPv4（投屏/代理局域网地址用），取不到回环。 */
    public static String getIp() {
        try {
            Enumeration<NetworkInterface> interfaces =
                    NetworkInterface.getNetworkInterfaces();
            while (interfaces.hasMoreElements()) {
                NetworkInterface iface = interfaces.nextElement();
                if (!iface.isUp() || iface.isLoopback()) continue;
                Enumeration<InetAddress> addresses = iface.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address
                            && address.isSiteLocalAddress()) {
                        return address.getHostAddress();
                    }
                }
            }
        } catch (Exception ignored) {
        }
        return "127.0.0.1";
    }

    /** 正则取第一个捕获组（无组取整段匹配），无匹配空串。 */
    public static String match(String regex, String text) {
        if (regex == null || text == null) return "";
        Matcher matcher = Pattern.compile(regex).matcher(text);
        if (!matcher.find()) return "";
        return matcher.groupCount() >= 1 && matcher.group(1) != null
                ? matcher.group(1) : matcher.group();
    }
}
