package com.jiaguoliang.candy.runtime.api;

/** jar 引擎异常（兼容旧名，宿主统一 catch SpiderRuntimeException）。 */
public class JarSpiderException extends SpiderRuntimeException {

    public JarSpiderException(String code, String message) {
        super(code, message);
    }
}
