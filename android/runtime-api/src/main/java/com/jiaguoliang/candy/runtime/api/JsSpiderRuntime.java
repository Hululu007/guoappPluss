package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * JS 爬虫（catvod .js）引擎的壳内接口，与 Python 同形态：
 * 实现（shared/js-engine，Rhino）写死内置进 APK，不再单独下载。
 * catvod 宿主面（Spider 基类、req、local、CryptoJS 高频面）
 * 由引擎注入；全平台 JS 站点默认另有 Go 核心引擎运行。
 */
public interface JsSpiderRuntime {

    /** 绑定宿主 Context（读内置 shim 等 assets）。 */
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
