package com.orhanobut.logger;

import android.util.Log;

/** 日志库桩（宿主提供）：jar 爬虫引用时不缺类，输出到 logcat。 */
public class Logger {

    public static void d(Object message) {
        Log.d("CatvodSpider", String.valueOf(message));
    }

    public static void e(String message, Object... args) {
        Log.e("CatvodSpider", format(message, args));
    }

    public static void e(Throwable throwable, String message, Object... args) {
        Log.e("CatvodSpider", format(message, args), throwable);
    }

    public static void w(String message, Object... args) {
        Log.w("CatvodSpider", format(message, args));
    }

    public static void i(String message, Object... args) {
        Log.i("CatvodSpider", format(message, args));
    }

    public static void v(String message, Object... args) {
        Log.v("CatvodSpider", format(message, args));
    }

    public static void json(String json) {
        Log.d("CatvodSpider", json == null ? "" : json);
    }

    public static Printer t(String tag) {
        return new Printer(tag);
    }

    static String format(String message, Object... args) {
        if (message == null) return "";
        if (args == null || args.length == 0) return message;
        try {
            return String.format(message, args);
        } catch (Exception e) {
            return message;
        }
    }
}
