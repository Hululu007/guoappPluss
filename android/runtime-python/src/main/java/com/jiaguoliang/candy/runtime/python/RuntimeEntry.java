package com.jiaguoliang.candy.runtime.python;

/**
 * 模块入口类：类名是宿主写死的契约
 * （RuntimeModuleSpec.PYTHON_ENTRY_CLASS），宿主 DexClassLoader
 * 加载后 cast 到 PythonSpiderRuntime 接口。
 * 实现就是共享引擎 PythonSpiderEngine，与宿主内置兜底同一份源码。
 */
public final class RuntimeEntry extends PythonSpiderEngine {
}
