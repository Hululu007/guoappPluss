package com.guoapp

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * 运行时模块 MethodChannel `com.guoapp/runtime`：
 * status / checkUpdate / install / uninstall，参数 {id:'python'|'js'}。
 * install 只提交系统安装，最终结果经 installResult 回调通知 Dart。
 */
class RuntimeChannel(
    private val manager: RuntimeModuleManager,
    messenger: BinaryMessenger,
) {

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "guoapp-runtime").apply { isDaemon = true }
    }

    init {
        RuntimeModuleManager.installResultListener = { success, message ->
            mainHandler.post {
                channel.invokeMethod(
                    "installResult",
                    mapOf("success" to success, "message" to message),
                )
            }
        }
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id") ?: "python"
            when (call.method) {
                "status", "checkUpdate", "install", "uninstall" ->
                    executor.execute {
                        try {
                            val value: Any? = when (call.method) {
                                "status" -> manager.status(id)
                                "checkUpdate" -> manager.checkUpdate(id)
                                "install" -> manager.install(id)
                                else -> {
                                    manager.uninstall(id)
                                    true
                                }
                            }
                            mainHandler.post { result.success(value) }
                        } catch (failure: Throwable) {
                            mainHandler.post {
                                result.error(
                                    "runtime_module",
                                    failure.message ?: "运行时模块操作失败",
                                    null,
                                )
                            }
                        }
                    }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        RuntimeModuleManager.installResultListener = null
        executor.shutdownNow()
    }

    private companion object {
        const val CHANNEL_NAME = "com.guoapp/runtime"
    }
}
