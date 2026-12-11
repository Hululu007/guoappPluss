package com.jiaguoliang.candy.runtime.api;

/**
 * 爬虫引擎异常基类：code 与 Dart 侧 PlatformException code 对齐
 * （spider_not_found / spider_invalid / spider_dependency /
 * spider_method / spider_timeout / spider_error）。
 * Python/JS 两个内置引擎共用，宿主统一 catch 本类。
 */
public class SpiderRuntimeException extends Exception {

    public final String code;

    public SpiderRuntimeException(String code, String message) {
        super(message);
        this.code = code;
    }
}
