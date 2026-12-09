package com.github.catvod.crawler;

import android.util.Log;

/** 爬虫调试日志入口（宿主自写）：统一打到 logcat，不弹窗、不落盘。 */
public class SpiderDebug {

    private static final String TAG = "GuoappSpider";

    public static void log(String message) {
        if (message != null) Log.d(TAG, message);
    }

    public static void log(Throwable throwable) {
        if (throwable != null) Log.d(TAG, "spider error", throwable);
    }
}
