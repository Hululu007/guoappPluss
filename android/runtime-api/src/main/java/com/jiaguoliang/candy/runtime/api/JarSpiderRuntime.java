package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * Java jar 爬虫（csp_ 站点）引擎的宿主接口，与 Python/Js 同形态：
 * 接口在宿主、实现 在模块 APK（或宿主内置兜底，同一份共享源码）。
 * 引擎负责 DexClassLoader 加载配置 jar、发现 Spider 子类、
 * 实例缓存与本地代理分发；宿主 API 面（com.github.catvod.*）
 * 由引擎提供，jar 内自带副本时父优先委托统一到引擎一份。
 */
public interface JarSpiderRuntime {

    /** 绑定 Context（模块形态传模块包 Context，内置传宿主）。 */
    void init(Context context);

    /** 加载 jar 并定位 csp_ 类、实例化 init(ext)。失败抛异常。 */
    void validate(String siteId, String jarPath, String api, String ext)
            throws SpiderRuntimeException;

    /**
     * 调用爬虫方法，返回 JSON 字符串。argsJson 为参数数组的 JSON，
     * 与 Python/JS 通道同形态：homeContent[true]、homeVideoContent[]、
     * categoryContent[tid,pg,true,extendMap]、detailContent[[id]]、
     * searchContent[key,false,pg]、playerContent[flag,id,[]]，
     * 另支持 liveContent[url]、action[action]、danmaku[id]、
     * manualVideoCheck[]、isVideoFormat[url]、destroy[]。
     */
    String call(String siteId, String jarPath, String api, String ext,
                String method, String argsJson) throws SpiderRuntimeException;

    /** 释放实例缓存并关本地代理服务。 */
    void dispose();
}
