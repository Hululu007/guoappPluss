package com.jiaguoliang.candy.runtime.js;

/**
 * 模块入口类：类名是宿主写死的契约（RuntimeModuleSpec.JS_ENTRY_CLASS），
 * 宿主 DexClassLoader 加载后 cast 到 JsSpiderRuntime 接口。
 * 实现就是共享引擎 JsSpiderEngine。
 */
public final class RuntimeEntry extends JsSpiderEngine {
}
