package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * Python 爬虫（.py）引擎的壳内接口，与 JsSpiderRuntime 同形态：
 * 实现（shared/python-engine，Chaquopy）写死内置进 APK，
 * 不再单独下载运行时模块。
 *
 * 新旧兼容在引擎内：新版 FongMi .py（base.spider.Spider 五入口）与
 * 旧版 TVBox .py（init/fetch/regStr 等老面）同一引擎运行。
 */
public interface PythonSpiderRuntime {

    /**
     * 绑定宿主 Context，Chaquopy 从 APK 内置 assets 解压运行时。
     */
    void init(Context context);

    /** 只加载脚本类 + 查入口，不实例化、不 init。失败抛异常。 */
    void validate(String scriptPath) throws SpiderRuntimeException;

    /**
     * 调用爬虫方法，返回 JSON 字符串。argsJson 为参数数组的 JSON：
     * homeContent[true]、homeVideoContent[]、
     * categoryContent[tid,pg,true,extendMap]、detailContent[[id]]、
     * searchContent[key,false,pg]、playerContent[flag,id,[]]。
     */
    String call(String siteId, String scriptPath, String ext,
                String method, String argsJson) throws SpiderRuntimeException;

    /** 释放已 init 的爬虫实例缓存（解释器本身不关，进程级单例）。 */
    void dispose();
}
