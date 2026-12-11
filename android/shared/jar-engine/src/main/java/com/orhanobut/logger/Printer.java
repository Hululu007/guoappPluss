package com.orhanobut.logger;

import android.util.Log;

/** 日志库桩（宿主提供）。 */
public class Printer {

    private final String tag;

    public Printer(String tag) {
        this.tag = tag == null ? "CatvodSpider" : tag;
    }

    public void d(Object message) {
        Log.d(tag, String.valueOf(message));
    }

    public void e(String message, Object... args) {
        Log.e(tag, Logger.format(message, args));
    }

    public void w(String message, Object... args) {
        Log.w(tag, Logger.format(message, args));
    }

    public void i(String message, Object... args) {
        Log.i(tag, Logger.format(message, args));
    }
}
