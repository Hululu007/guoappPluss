package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * JS 爬虫（catvod .js）引擎的宿主接口，与 Jar/Python 同形态：
 * 接口在宿主、实现 在模块 APK。任意实现本接口的宿主装上模块
 * 即可跑 FongMi/TVBox 接口里的 JS 站点，换接口只换脚本与 ext。
 *
 * 引擎为纯 Java JS 解释器（universal 包）；catvod 宿主面
 * （Spider 基类、req、local、CryptoJS 高频面）由引擎注入。
 * 糖果全平台另有 Go 核心 JS 引擎兜底，本模块主要供安卓宿主
 * （含上游小果）单独补装/更新 JS 引擎。
 */
public interface JsSpiderRuntime {

    /** 绑定 Context（模块形态为模块包 Context，读 shim 等 assets）。 */
    void init(Context context);

    /** 只编译脚本 + 查入口，不执行入口。失败抛异常。 */
    void validate(String scriptPath) throws SpiderRuntimeException;

    /**
     * 调用爬虫方法，返回 JSON 字符串。argsJson 形态与
     * PythonSpiderRuntime.call 一致。
     */
    String call(String siteId, String scriptPath, String ext,
                String method, String argsJson) throws SpiderRuntimeException;

    /** 释放已加载的脚本实例缓存。 */
    void dispose();
}
