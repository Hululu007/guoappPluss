package com.jiaguoliang.candy.runtime.api;

import android.content.Context;

/**
 * Python 爬虫（.py）引擎的宿主接口，与 JarSpiderRuntime 同形态：
 * 接口在宿主、实现 在模块 APK（或宿主内置兜底，同一份共享源码）。
 * 任意实现本接口的宿主（糖果、上游小果等）装上模块即可跑
 * FongMi/TVBox 接口里的 .py 站点，换接口只换站点脚本与 ext。
 *
 * 新旧兼容在引擎内：新版 FongMi .py（base.spider.Spider 五入口）与
 * 旧版 TVBox .py（init/fetch/regStr 等老面）同一引擎运行。
 */
public interface PythonSpiderRuntime {

    /**
     * 绑定 Context。模块形态下宿主传模块包的 Context
     * （createPackageContext），Chaquopy 从模块 assets 解压运行时；
     * 内置兜底传宿主 Context。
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
