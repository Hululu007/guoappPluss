package com.github.catvod.utils;

import android.content.Context;
import android.content.SharedPreferences;

/**
 * 偏好存储（宿主自写）：爬虫存 token/cookie 等小数据的静态面，
 * 落在 App 私有的 "guoapp_spider" SharedPreferences。
 */
public class Prefers {

    private static volatile SharedPreferences preferences;

    public static void init(Context context) {
        if (context == null) return;
        preferences = context.getApplicationContext()
                .getSharedPreferences("guoapp_spider", Context.MODE_PRIVATE);
    }

    private static SharedPreferences prefs() {
        return preferences;
    }

    public static String getString(String key) {
        return getString(key, "");
    }

    public static String getString(String key, String fallback) {
        SharedPreferences prefs = prefs();
        return prefs == null ? fallback : prefs.getString(key, fallback);
    }

    public static void put(String key, String value) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().putString(key, value).apply();
    }

    public static int getInt(String key, int fallback) {
        SharedPreferences prefs = prefs();
        return prefs == null ? fallback : prefs.getInt(key, fallback);
    }

    public static void put(String key, int value) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().putInt(key, value).apply();
    }

    public static long getLong(String key, long fallback) {
        SharedPreferences prefs = prefs();
        return prefs == null ? fallback : prefs.getLong(key, fallback);
    }

    public static void put(String key, long value) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().putLong(key, value).apply();
    }

    public static boolean getBoolean(String key, boolean fallback) {
        SharedPreferences prefs = prefs();
        return prefs == null ? fallback : prefs.getBoolean(key, fallback);
    }

    public static void put(String key, boolean value) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().putBoolean(key, value).apply();
    }

    public static void remove(String key) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().remove(key).apply();
    }

    public static boolean contains(String key) {
        SharedPreferences prefs = prefs();
        return prefs != null && prefs.contains(key);
    }

    /** 按前缀批量删（站点 Local.clear 用），不动其它 key。 */
    public static void removePrefix(String prefix) {
        SharedPreferences prefs = prefs();
        if (prefs == null || prefix == null) return;
        SharedPreferences.Editor editor = prefs.edit();
        for (String key : prefs.getAll().keySet()) {
            if (key.startsWith(prefix)) editor.remove(key);
        }
        editor.apply();
    }
}
