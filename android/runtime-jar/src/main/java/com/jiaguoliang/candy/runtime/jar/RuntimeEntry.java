package com.jiaguoliang.candy.runtime.jar;

/**
 * 模块入口类：类名是宿主写死的契约（RuntimeModuleSpec.JAR_ENTRY_CLASS），
 * 宿主 DexClassLoader 加载后 cast 到 JarSpiderRuntime 接口。
 * 实现就是共享引擎 JarSpiderEngine。
 */
public final class RuntimeEntry extends JarSpiderEngine {
}
