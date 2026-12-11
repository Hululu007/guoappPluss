package com.github.catvod.utils;

import android.content.Context;
import android.content.SharedPreferences;

/** 偏好工具（宿主提供）：引擎注入 Context 后可用。 */
public class Prefers {

    private static volatile Context context;

    public static void init(Context value) {
        context = value == null ? null : value.getApplicationContext();
    }

    private static SharedPreferences prefs() {
        Context ctx = context;
        return ctx == null ? null
                : ctx.getSharedPreferences("catvod_spider", Context.MODE_PRIVATE);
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

    public static boolean getBoolean(String key, boolean fallback) {
        SharedPreferences prefs = prefs();
        return prefs == null ? fallback : prefs.getBoolean(key, fallback);
    }

    public static void put(String key, boolean value) {
        SharedPreferences prefs = prefs();
        if (prefs != null) prefs.edit().putBoolean(key, value).apply();
    }
}
