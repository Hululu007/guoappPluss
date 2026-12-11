package com.github.catvod.crawler;

import android.util.Log;

/** jar 爬虫日志入口（宿主提供，签名与 FongMi 约定一致）。 */
public class SpiderDebug {

    public static void log(String message) {
        Log.d("CatvodSpider", message == null ? "" : message);
    }

    public static void log(Throwable throwable) {
        Log.d("CatvodSpider", "", throwable);
    }
}
