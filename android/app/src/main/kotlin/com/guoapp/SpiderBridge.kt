package com.guoapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.google.gson.Gson
import com.jiaguoliang.candy.runtime.api.JarSpiderRuntime
import com.jiaguoliang.candy.runtime.api.JsSpiderRuntime
import com.jiaguoliang.candy.runtime.api.PythonSpiderRuntime
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException
import com.jiaguoliang.candy.runtime.jar.JarSpiderEngine
import com.jiaguoliang.candy.runtime.python.PythonSpiderEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 安卓爬虫桥：Java jar（csp_*）、Python（.py）、JS（.js）三套运行时，
 * 统一走 MethodChannel `com.guoapp/spider`。
 *
 * 三个引擎都已拆成运行时模块（独立 APK，见 RuntimeModuleManager），
 * 装上即可兼容任意 FongMi/TVBox 接口，换接口只换脚本与 ext：
 * jar/Python 模块优先，未装/不兼容时宿主内置同一份引擎源码兜底；
 * JS 全平台由 Go 核心引擎运行，本桥的 js 路径供模块引擎单独使用
 * （未装模块时明确报错，不假装可用）。
 *
 * 契约（Dart 侧）：
 *  - method `call` / `validate`，arguments 为 Map：
 *    {kind:'java'|'python'|'js', siteId, className, jarPath, scriptPath,
 *     ext（字符串）, method, args（List）}
 *  - `call` 返回 JSON 字符串；`validate` 返回 true，失败抛 PlatformException
 *    （中文原因）。
 *
 * 安全提示：jar/.py 都是任意代码，与 App 同进程同权限运行。
 * 这里不做沙箱隔离，只做超时与异常收敛；来源可信与否由上层把关。
 */
class SpiderBridge(
    context: Context,
    messenger: BinaryMessenger,
    private val runtimeManager: RuntimeModuleManager,
) {

    private val appContext: Context = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val gson = Gson()

    private val threadIds = AtomicInteger()
    private val executor = Executors.newFixedThreadPool(4, ThreadFactory { runnable ->
        Thread(runnable, "guoapp-spider-${threadIds.incrementAndGet()}").apply {
            isDaemon = true
        }
    })
    private val scheduler = Executors.newSingleThreadScheduledExecutor(ThreadFactory { runnable ->
        Thread(runnable, "guoapp-spider-timeout").apply { isDaemon = true }
    })

    /** 内置 jar 引擎兜底：与模块 APK 同一份源码（android/shared/jar-engine）。 */
    private val bundledJarEngineDelegate = lazy<JarSpiderRuntime> {
        JarSpiderEngine().apply { init(appContext) }
    }
    private val bundledJarEngine: JarSpiderRuntime by bundledJarEngineDelegate

    /** 内置 Python 引擎兜底：与模块 APK 同一份源码（shared/python-engine）。 */
    private val bundledPythonEngineDelegate = lazy<PythonSpiderRuntime> {
        // 内置解释器一旦启动，模块版 Chaquopy 不能同进程再载，
        // 通知管理器标 restartRequired，重启后模块优先接管。
        runtimeManager.markBundledPythonStarted()
        PythonSpiderEngine().apply { init(appContext) }
    }
    private val bundledPythonEngine: PythonSpiderRuntime
        by bundledPythonEngineDelegate

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "call", "validate" -> dispatch(call, result)
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        executor.shutdownNow()
        scheduler.shutdownNow()
        if (bundledJarEngineDelegate.isInitialized()) {
            runCatching { bundledJarEngine.dispose() }
        }
        if (bundledPythonEngineDelegate.isInitialized()) {
            runCatching { bundledPythonEngine.dispose() }
        }
    }

    // ------------------------------------------------------------------ 调度

    private fun dispatch(call: MethodCall, result: MethodChannel.Result) {
        val request = try {
            Request.parse(call)
        } catch (e: SpiderException) {
            result.error(e.code, e.message, null)
            return
        }
        val completed = AtomicBoolean(false)
        fun complete(block: () -> Unit) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.post(block)
            }
        }
        val future = executor.submit(Runnable {
            try {
                val value: Any = if (call.method == "validate") {
                    validate(request)
                    true
                } else {
                    callSpider(request)
                }
                complete { result.success(value) }
            } catch (e: Throwable) {
                val error = SpiderException.wrap(e)
                complete { result.error(error.code, error.message, null) }
            }
        })
        // 单次调用 60s 超时：先把错误回给 UI，再尝试中断后台线程。
        // 注意：爬虫若卡在不可中断的网络/原生调用里，线程可能滞留，
        // 但结果只回一次，后续调用不受影响（线程池 4 条）。
        scheduler.schedule({
            if (!completed.get()) {
                future.cancel(true)
                complete {
                    result.error(
                        "spider_timeout",
                        "爬虫调用超时（${TIMEOUT_SECONDS}秒）：${request.method}",
                        null,
                    )
                }
            }
        }, TIMEOUT_SECONDS, TimeUnit.SECONDS)
    }

    private fun validate(request: Request) {
        when (request.kind) {
            "java" -> validateJava(request)
            "python" -> validatePython(request)
            "js" -> validateJs(request)
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
    }

    private fun callSpider(request: Request): String {
        val raw = when (request.kind) {
            "java" -> callJava(request)
            "python" -> callPython(request)
            "js" -> callJs(request)
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
        return raw.ifBlank { "{}" }
    }

    // ------------------------------------------------------------------ Java

    /** 模块引擎优先，未装/不兼容/加载失败时内置兜底。 */
    private fun jarEngine(): JarSpiderRuntime =
        runCatching { runtimeManager.jarEngineOrNull() }.getOrNull()
            ?: bundledJarEngine

    private fun validateJava(request: Request) {
        try {
            jarEngine().validate(request.className, request.jarPath)
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "jar 爬虫校验失败")
        }
    }

    private fun callJava(request: Request): String {
        return try {
            jarEngine().call(
                request.siteId,
                request.className,
                request.jarPath,
                request.ext,
                request.method,
                gson.toJson(request.args),
            )
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "jar 爬虫调用失败")
        }
    }

    // ---------------------------------------------------------------- Python

    /** 模块引擎优先，未装/不兼容/内置已启动时内置兜底。 */
    private fun pythonEngine(): PythonSpiderRuntime =
        runCatching { runtimeManager.pythonEngineOrNull() }.getOrNull()
            ?: bundledPythonEngine

    private fun validatePython(request: Request) {
        try {
            pythonEngine().validate(request.scriptPath)
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "Python 爬虫校验失败")
        }
    }

    private fun callPython(request: Request): String {
        return try {
            pythonEngine().call(
                request.siteId,
                request.scriptPath,
                request.ext,
                request.method,
                gson.toJson(request.args),
            )
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "Python 爬虫调用失败")
        }
    }

    // -------------------------------------------------------------------- JS

    /**
     * JS 模块引擎（独立 APK）；糖果全平台 JS 站默认走 Go 核心，
     * 本路径供模块引擎使用，未装模块明确报错。
     */
    private fun jsEngine(): JsSpiderRuntime =
        runCatching { runtimeManager.jsEngineOrNull() }.getOrNull()
            ?: throw SpiderException(
                "spider_dependency",
                "JS 爬虫引擎模块未安装，请在模块管理-运行时里安装",
            )

    private fun validateJs(request: Request) {
        try {
            jsEngine().validate(request.scriptPath)
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "JS 爬虫校验失败")
        }
    }

    private fun callJs(request: Request): String {
        return try {
            jsEngine().call(
                request.siteId,
                request.scriptPath,
                request.ext,
                request.method,
                gson.toJson(request.args),
            )
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "JS 爬虫调用失败")
        }
    }

    // ------------------------------------------------------------------ 请求

    private data class Request(
        val kind: String,
        val siteId: String,
        val className: String,
        val jarPath: String,
        val scriptPath: String,
        val ext: String,
        val method: String,
        val args: List<Any?>,
    ) {
        companion object {
            fun parse(call: MethodCall): Request {
                val map = call.arguments as? Map<*, *>
                    ?: throw SpiderException("spider_invalid", "爬虫调用参数必须是 Map")
                fun text(key: String): String = map[key]?.toString() ?: ""
                val extValue = map["ext"]
                return Request(
                    kind = text("kind").lowercase(),
                    siteId = text("siteId"),
                    className = text("className"),
                    jarPath = text("jarPath"),
                    scriptPath = text("scriptPath"),
                    // ext 约定为字符串；若上层传了 Map/List，转 JSON 字符串兼容。
                    ext = when (extValue) {
                        null -> ""
                        is String -> extValue
                        else -> Gson().toJson(extValue)
                    },
                    method = text("method"),
                    args = (map["args"] as? List<*>)?.toList() ?: emptyList(),
                )
            }
        }
    }

    private class SpiderException(val code: String, message: String) : Exception(message) {
        companion object {
            /** 异常收敛：简洁中文 + 异常类名，不把堆栈泄漏给 UI。 */
            fun wrap(error: Throwable): SpiderException {
                if (error is SpiderException) return error
                val cause = generateSequence(error) { it.cause }.last()
                val detail = cause.message?.take(200)?.trim().orEmpty()
                val suffix = if (detail.isEmpty()) "" else "：$detail"
                return when (cause) {
                    is NoClassDefFoundError, is ClassNotFoundException ->
                        SpiderException(
                            "spider_dependency",
                            "爬虫缺少依赖类（${cause.javaClass.simpleName}）$suffix",
                        )
                    is InterruptedException ->
                        SpiderException("spider_timeout", "爬虫调用已中断（超时）")
                    else -> SpiderException(
                        "spider_error",
                        "爬虫执行失败（${cause.javaClass.simpleName}）$suffix",
                    )
                }
            }
        }
    }

    private companion object {
        const val CHANNEL_NAME = "com.guoapp/spider"
        const val TIMEOUT_SECONDS = 60L
    }
}
