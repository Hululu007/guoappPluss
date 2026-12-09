package com.github.catvod.utils;

import android.content.Context;

import java.io.File;

/**
 * 路径工具（宿主自写）：给爬虫提供 App 私有目录下的缓存/文件路径。
 * 由 SpiderBridge 在注册时 init；未 init 时返回相对目录兜底，不抛异常。
 */
public class Path {

    private static volatile Context context;

    public static void init(Context value) {
        if (value != null) context = value.getApplicationContext();
    }

    public static File root() {
        Context ctx = context;
        return ctx == null ? new File(".") : ctx.getFilesDir();
    }

    public static File cache() {
        Context ctx = context;
        File dir = ctx == null ? new File("cache") : ctx.getCacheDir();
        return ensure(dir);
    }

    public static File files() {
        return ensure(root());
    }

    public static File spider() {
        return ensure(new File(files(), "spider"));
    }

    public static File cache(String name) {
        return new File(cache(), name);
    }

    public static File files(String name) {
        return new File(files(), name);
    }

    public static File mkdir(File dir) {
        return ensure(dir);
    }

    public static boolean exists(String path) {
        return path != null && new File(path).exists();
    }

    public static void delete(File file) {
        if (file == null || !file.exists()) return;
        if (file.isDirectory()) {
            File[] children = file.listFiles();
            if (children != null) {
                for (File child : children) delete(child);
            }
        }
        //noinspection ResultOfMethodCallIgnored
        file.delete();
    }

    private static File ensure(File dir) {
        if (!dir.exists()) {
            //noinspection ResultOfMethodCallIgnored
            dir.mkdirs();
        }
        return dir;
    }
}
