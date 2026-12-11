package com.github.catvod.utils;

import android.content.Context;

import java.io.File;

/** 路径工具（宿主提供）：引擎注入 Context 后可用。 */
public class Path {

    private static volatile Context context;

    public static void init(Context value) {
        context = value == null ? null : value.getApplicationContext();
    }

    public static File root() {
        Context ctx = context;
        File dir = ctx == null ? new File("/data/local/tmp")
                : ctx.getExternalFilesDir(null);
        if (dir == null && ctx != null) dir = ctx.getFilesDir();
        if (dir != null) dir.mkdirs();
        return dir;
    }

    public static File cache() {
        Context ctx = context;
        File dir = ctx == null ? root() : ctx.getCacheDir();
        if (dir != null) dir.mkdirs();
        return dir;
    }

    public static File files() {
        Context ctx = context;
        File dir = ctx == null ? root() : ctx.getFilesDir();
        if (dir != null) dir.mkdirs();
        return dir;
    }

    public static File tv() {
        File dir = new File(root(), "TV");
        dir.mkdirs();
        return dir;
    }
}
