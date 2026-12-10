package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * Java 爬虫（csp_* jar）引擎的宿主接口。
 *
 * 实现有两份、同一套源码（android/shared/jar-engine）：
 *  - 模块 APK 里的 RuntimeEntry（DexClassLoader 加载，优先使用）；
 *  - 宿主内置兜底（模块未装/不兼容时用，真机验证模块后再移除）。
 * 爬虫 jar 由引擎内部 DexClassLoader 加载，父加载器是引擎自己的
 * classloader，jar 链接的 com.github.catvod.* 宿主 API 取引擎那一份，
 * 宿主只通过本接口传字符串/List，不 cast 爬虫实例，类身份不分裂。
 */
public interface JarSpiderRuntime {

    /** 绑定宿主 Context（引擎内部做包名/标签兼容呈现）。 */
    void init(Context hostContext);

    /** 真跑 jar Init.init 后加载类、查入口并实例化。失败抛 JarSpiderException。 */
    void validate(String className, String jarPath) throws JarSpiderException;

    /**
     * 调用爬虫方法，返回 JSON 字符串。
     * argsJson 为参数数组的 JSON：homeContent[true]、homeVideoContent[]、
     * categoryContent[tid,pg,true,extendMap]、detailContent[[id]]、
     * searchContent[key,false,pg]、playerContent[flag,id,[]]。
     * 用 JSON 字符串跨宿主/模块边界，避免 Kotlin/Java 泛型映射与
     * 类加载器两侧容器类型不一致。
     */
    String call(String siteId, String className, String jarPath, String ext,
                String method, String argsJson) throws JarSpiderException;

    /** 释放已 init 的爬虫实例与 jar 加载器缓存。 */
    void dispose();
}
