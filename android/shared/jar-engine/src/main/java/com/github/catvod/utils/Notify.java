package com.github.catvod.utils;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.widget.Toast;

/** 提示工具（宿主提供）：引擎注入 Context 后可用。 */
public class Notify {

    private static volatile Context context;

    public static void init(Context value) {
        context = value == null ? null : value.getApplicationContext();
    }

    public static void show(String message) {
        Context ctx = context;
        if (ctx == null || message == null) return;
        new Handler(Looper.getMainLooper()).post(
                () -> Toast.makeText(ctx, message, Toast.LENGTH_SHORT).show());
    }
}
