package com.guoapp

import android.app.ActivityManager
import android.content.Context
import android.os.Process
import android.content.Intent
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Handler
import android.os.Looper
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.jiaguoliang.candy.runtime.api.JsSpiderRuntime
import com.jiaguoliang.candy.runtime.api.PythonSpiderRuntime
import com.jiaguoliang.candy.runtime.api.SpiderDeadline
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException
import com.jiaguoliang.candy.runtime.js.JsSpiderEngine
import com.jiaguoliang.candy.runtime.python.PythonSpiderEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 安卓爬虫桥：Python（.py）与 JS（.js）两套引擎写死内置进壳子，
 * 统一走 MethodChannel `com.guoapp/spider`，不再下载运行时模块。
 * Python 为 Chaquopy 内置解释器；JS 站点全平台默认走 Go 核心引擎，
 * 本桥 js 路径为安卓内置 Rhino 引擎（同一 catvod 宿主面）。
 * Java jar（csp_）爬虫已不支持，kind=java 明确报错。
 *
 * 契约（Dart 侧）：
 *  - method `call` / `validate`，arguments 为 Map：
 *    {kind:'python'|'js', siteId, scriptPath,
 *     ext（字符串）, method, args（List）}
 *  - `call` 返回 JSON 字符串；`validate` 返回 true，失败抛 PlatformException
 *    （中文原因）。
 *
 * 安全提示：.py/.js 是任意代码，与 App 同进程同权限运行。
 * 这里不做沙箱隔离，只做超时与异常收敛；来源可信与否由上层把关。
 */
class SpiderBridge(
    context: Context,
    messenger: BinaryMessenger,
) {

    private val appContext: Context = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val gson = Gson()

    // 可废弃线程池：坏脚本超时后线程废弃补新、队列有界快速
    // 失败，不再 4 条线程被占满后全站排队等满 60 秒。
    private val executor = AbandonableWorkerPool(
        workerCount = 4,
        queueCapacity = 64,
        maxThreads = 12,
    )
    private val circuitBreaker = SpiderCircuitBreaker(
        threshold = 3,
        cooldownMs = 60_000L,
    )
    private val scheduler = Executors.newSingleThreadScheduledExecutor(ThreadFactory { runnable ->
        Thread(runnable, "guoapp-spider-timeout").apply { isDaemon = true }
    })

    // 嗅探 WebView 并发封顶：每个 WebView 都是重型渲染
    // 进程，多站同时嗅探叠加内存；超限直接回 null 让
    // Dart 提示重试，不排队占着。
    private val activeSniffs = java.util.concurrent.atomic.AtomicInteger(0)

    /** 内置 Python 引擎（shared/python-engine，随 APK 打包）。 */
    private val bundledPythonEngineDelegate = lazy<PythonSpiderRuntime> {
        PythonSpiderEngine().apply { init(appContext) }
    }
    private val bundledPythonEngine: PythonSpiderRuntime
        by bundledPythonEngineDelegate

    /** 内置 JS 引擎（shared/js-engine + Rhino，随 APK 打包）。 */
    private val bundledJsEngineDelegate = lazy<JsSpiderRuntime> {
        JsSpiderEngine().apply { init(appContext) }
    }
    private val bundledJsEngine: JsSpiderRuntime
        by bundledJsEngineDelegate

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "call", "validate" -> dispatch(call, result)
                "sniff" -> sniff(call, result)
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        executor.shutdownNow()
        scheduler.shutdownNow()
        if (bundledPythonEngineDelegate.isInitialized()) {
            runCatching { bundledPythonEngine.dispose() }
        }
        if (bundledJsEngineDelegate.isInitialized()) {
            runCatching { bundledJsEngine.dispose() }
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
        val isValidate = call.method == "validate"
        // 熔断按站计：validate 与正式调用分开计数，安装期校验
        // 挂死不连坐正式调用，反之亦然。
        val breakerKey = "${request.kind}|" +
            request.siteKey.ifBlank { request.siteId } +
            "|${request.scriptPath}|" + if (isValidate) "validate" else "call"
        if (!circuitBreaker.tryAcquire(breakerKey)) {
            val waitSeconds =
                (circuitBreaker.cooldownRemainingMs(breakerKey) + 999) / 1000
            result.error(
                "spider_circuit_open",
                "该站点连续超时已暂时熔断，约 ${waitSeconds} 秒后自动重试",
                null,
            )
            return
        }
        val completed = AtomicBoolean(false)
        fun complete(block: () -> Unit) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.post(block)
            }
        }
        val deadlineMs = System.currentTimeMillis() + TIMEOUT_SECONDS * 1000
        val handle = executor.submit {
            // 排队已过期：不执行、不计数（池子忙不是站点的错），
            // 直接按超时回，释放熔断探针名额。
            if (System.currentTimeMillis() >= deadlineMs) {
                circuitBreaker.release(breakerKey)
                complete {
                    result.error(
                        "spider_timeout",
                        "爬虫调用排队超时（${TIMEOUT_SECONDS}秒）：${request.method}",
                        null,
                    )
                }
                return@submit
            }
            SpiderDeadline.set(deadlineMs)
            try {
                val value: Any = if (isValidate) {
                    validate(request)
                    true
                } else {
                    callSpider(request)
                }
                // 只有赢得完成权的一方记熔断账：已超时被废弃的
                // 任务迟到成功不能清掉超时计数。
                if (completed.compareAndSet(false, true)) {
                    circuitBreaker.recordSuccess(breakerKey)
                    mainHandler.post { result.success(value) }
                }
            } catch (e: Throwable) {
                // OOM/栈溢出被 catch 后进程可能仍被系统杀掉：
                // 先落盘留证再回错误，不留无证据闪退。
                if (e is OutOfMemoryError || e is StackOverflowError) {
                    CrashEvidence.record(appContext, "spider-bridge", e)
                }
                if (completed.compareAndSet(false, true)) {
                    val error = SpiderException.wrap(e)
                    if (error.code == "spider_timeout") {
                        circuitBreaker.recordTimeout(breakerKey)
                    } else {
                        circuitBreaker.recordFailure(breakerKey)
                    }
                    mainHandler.post {
                        result.error(error.code, error.message, null)
                    }
                }
            } finally {
                SpiderDeadline.clear()
            }
        }
        if (handle == null) {
            circuitBreaker.release(breakerKey)
            result.error(
                "spider_busy",
                "爬虫执行队列已满，请稍后重试",
                null,
            )
            return
        }
        // 单次调用 60s 超时（含排队）：先把错误回给 UI，再废弃
        // 运行线程并补新线程，坏脚本不再占满池子拖死后续站。
        scheduler.schedule({
            if (!completed.get()) {
                // 还在排队就过期是池子忙，不记站点的超时账；
                // 真正在跑超时才计数熔断。
                val wasRunning = executor.abandon(handle)
                // 独立进程超时直接杀爬虫进程，下次调用自动重启，
                // 不再废弃线程占 GIL；同进程路径不变。
                if (wasRunning && request.isolated && request.kind == "python") {
                    // stopService 杀不掉 native 死循环：按进程名找
                    // pid 直接 killProcess，下次调用自动重启。
                    runCatching {
                        val manager = appContext.getSystemService(
                            Context.ACTIVITY_SERVICE,
                        ) as ActivityManager
                        val spiderName = appContext.packageName + ":spider"
                        manager.runningAppProcesses
                            ?.firstOrNull { it.processName == spiderName }
                            ?.let { Process.killProcess(it.pid) }
                        appContext.stopService(
                            Intent(appContext, PythonSpiderService::class.java),
                        )
                    }
                }
                if (completed.compareAndSet(false, true)) {
                    if (wasRunning) {
                        circuitBreaker.recordTimeout(breakerKey)
                    } else {
                        circuitBreaker.release(breakerKey)
                    }
                    mainHandler.post {
                        result.error(
                            "spider_timeout",
                            "爬虫调用超时（${TIMEOUT_SECONDS}秒）：${request.method}",
                            null,
                        )
                    }
                }
            }
        }, TIMEOUT_SECONDS, TimeUnit.SECONDS)
    }

    // ------------------------------------------------------------ 网页嗅探

    /**
     * 网页嗅探（parse=1）：离屏 WebView 真加载播放网页，拦截请求找
     * 媒体直链（m3u8/mp4 等），页面加载完再查 video 元素与资源列表，
     * 并尝试静音播放触发出流。20 秒超时返回 null，Dart 层统一提示。
     * arguments: {url, headers: Map}，返回直链字符串或 null。
     */
    private fun sniff(call: MethodCall, result: MethodChannel.Result) {
        val map = call.arguments as? Map<*, *>
        val url = map?.get("url")?.toString().orEmpty()
        if (url.isEmpty()) {
            result.success(null)
            return
        }
        if (isSniffMediaUrl(url)) {
            result.success(url)
            return
        }
        val headers = (map?.get("headers") as? Map<*, *>)
            ?.entries
            ?.associate { it.key.toString() to it.value.toString() }
            ?: emptyMap()
        if (activeSniffs.incrementAndGet() > 2) {
            activeSniffs.decrementAndGet()
            result.success(null)
            return
        }
        mainHandler.post {
            val completed = AtomicBoolean(false)
            var webView: WebView? = null
            fun complete(found: String?) {
                if (!completed.compareAndSet(false, true)) return
                activeSniffs.decrementAndGet()
                mainHandler.post {
                    runCatching {
                        webView?.stopLoading()
                        webView?.loadUrl("about:blank")
                        webView?.destroy()
                    }
                    result.success(found)
                }
            }
            try {
                val view = WebView(appContext)
                webView = view
                view.settings.javaScriptEnabled = true
                view.settings.domStorageEnabled = true
                view.settings.mediaPlaybackRequiresUserGesture = false
                headers.entries.firstOrNull {
                    it.key.equals("User-Agent", ignoreCase = true)
                }?.value?.let { view.settings.userAgentString = it }
                view.webViewClient = object : WebViewClient() {
                    // 渲染进程崩溃/被杀时默认行为是带崩整个 App；
                    // 返回 true 表示已处理，只结束本次嗅探。
                    override fun onRenderProcessGone(
                        view: WebView?,
                        detail: RenderProcessGoneDetail?,
                    ): Boolean {
                        complete(null)
                        return true
                    }

                    override fun shouldInterceptRequest(
                        view: WebView?,
                        request: WebResourceRequest?,
                    ): WebResourceResponse? {
                        val address = request?.url?.toString().orEmpty()
                        if (isSniffMediaUrl(address)) complete(address)
                        return null
                    }

                    override fun onPageFinished(view: WebView?, pageUrl: String?) {
                        if (completed.get()) return
                        // 触发播放并收集 video/resource 里的媒体地址。
                        view?.evaluateJavascript(
                            "(function(){try{" +
                                "document.querySelectorAll('video').forEach(" +
                                "function(v){v.muted=true;v.play&&v.play();});" +
                                "var out=[];" +
                                "document.querySelectorAll('video,source')" +
                                ".forEach(function(v){out.push(v.currentSrc||v.src||'');});" +
                                "performance.getEntriesByType('resource')" +
                                ".forEach(function(e){out.push(e.name);});" +
                                "return JSON.stringify(out);}catch(e){return '[]';}})()",
                        ) { raw ->
                            if (completed.get() || raw.isNullOrEmpty()) {
                                return@evaluateJavascript
                            }
                            // evaluateJavascript 回的是 JSON 字符串，
                            // 内层才是地址数组的 JSON 文本。
                            val candidates = runCatching {
                                val inner = gson.fromJson(raw, String::class.java)
                                gson.fromJson(inner, Array<String>::class.java)
                            }.getOrNull() ?: return@evaluateJavascript
                            candidates.firstOrNull { isSniffMediaUrl(it) }
                                ?.let { complete(it) }
                        }
                    }
                }
                val loadHeaders = headers.filterKeys {
                    !it.equals("User-Agent", ignoreCase = true) &&
                        !it.equals("Host", ignoreCase = true)
                }
                view.loadUrl(url, loadHeaders)
                mainHandler.postDelayed({ complete(null) }, SNIFF_TIMEOUT_MS)
            } catch (e: Throwable) {
                complete(null)
            }
        }
    }

    private fun isSniffMediaUrl(url: String): Boolean {
        val lower = url.lowercase()
        if (!lower.startsWith("http://") && !lower.startsWith("https://")) {
            return false
        }
        val path = lower.substringBefore('?').substringBefore('#')
        if (NON_MEDIA_EXT.containsMatchIn(path)) return false
        if (MEDIA_EXT.containsMatchIn(path)) return true
        return lower.contains("video/tos/") ||
            lower.contains("videoplayback") ||
            lower.contains("mime=video")
    }

    private fun validate(request: Request) {
        when (request.kind) {
            "python" -> validatePython(request)
            "js" -> validateJs(request)
            // csp_ Java jar 引擎已删除：明确报错，不静默跳过。
            "java" -> throw SpiderException(
                "spider_unsupported",
                "Java 爬虫（csp_）已不支持，请改用 JS/Python/type4 站点",
            )
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
    }

    private fun callSpider(request: Request): String {
        val raw = when (request.kind) {
            "python" -> callPython(request)
            "js" -> callJs(request)
            "java" -> throw SpiderException(
                "spider_unsupported",
                "Java 爬虫（csp_）已不支持，请改用 JS/Python/type4 站点",
            )
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
        return raw.ifBlank { "{}" }
    }

    // ---------------------------------------------------------------- Python

    private fun pythonEngine(): PythonSpiderRuntime = bundledPythonEngine

    private fun validatePython(request: Request) {
        if (request.isolated) {
            isolatedPython(request, validate = true)
            return
        }
        try {
            pythonEngine().validate(request.scriptPath)
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "Python 爬虫校验失败")
        }
    }

    private fun callPython(request: Request): String {
        if (request.isolated) {
            return isolatedPython(request, validate = false) as String
        }
        return try {
            pythonEngine().call(
                // Python 引擎的 siteId 即站点 key（注入 siteKey）。
                request.siteKey.ifBlank { request.siteId },
                request.scriptPath,
                request.ext,
                request.method,
                gson.toJson(request.args),
            )
        } catch (e: SpiderRuntimeException) {
            throw SpiderException(e.code, e.message ?: "Python 爬虫调用失败")
        }
    }


    /**
     * 独立进程调用（spike，默认关）：连不上/启动失败自动回退
     * 同进程；已连上后进程崩溃明确报错不重跑（防副作用重复），
     * 下次调用自动重启爬虫进程。
     */
    private fun isolatedPython(request: Request, validate: Boolean): Any {
        val deadlineMs = SpiderDeadline.deadlineMs()
        val payload = gson.toJson(
            mapOf(
                "op" to if (validate) "validate" else "call",
                "siteKey" to request.siteKey.ifBlank { request.siteId },
                "scriptPath" to request.scriptPath,
                "ext" to request.ext,
                "method" to request.method,
                "argsJson" to gson.toJson(request.args),
                "deadlineMs" to deadlineMs,
                "token" to PythonSpiderService.token(appContext),
            ),
        )
        val started = runCatching {
            appContext.startService(Intent(appContext, PythonSpiderService::class.java))
        }.isSuccess
        // 后台启动被系统拒绝时不干等 5 秒，短重试后回退同进程；
        // 进程已在跑时 startService 失败也能连上。
        val socket = connectIsolated(attempts = if (started) 50 else 5)
        if (socket == null) {
            // 启动/连接失败回退同进程，不让开关把 py 站全打死。
            return if (validate) {
                validatePython(request.copy(isolated = false))
                true
            } else {
                callPython(request.copy(isolated = false))
            }
        }
        try {
            val remaining = if (deadlineMs > 0) {
                (deadlineMs - System.currentTimeMillis()).coerceIn(1_000L, 65_000L)
            } else {
                65_000L
            }
            socket.soTimeout = remaining.toInt()
            val writer = BufferedWriter(OutputStreamWriter(socket.outputStream, Charsets.UTF_8))
            writer.write(payload)
            writer.write("\n")
            writer.flush()
            val reader = BufferedReader(InputStreamReader(socket.inputStream, Charsets.UTF_8))
            val line = reader.readLine()
                ?: throw SpiderException(
                    "spider_process_crashed",
                    "Python 爬虫进程已崩溃，已自动重启，请重试",
                )
            val response = gson.fromJson(line, JsonObject::class.java)
            if (response.get("ok")?.asBoolean != true) {
                throw SpiderException(
                    response.get("code")?.asString ?: "spider_error",
                    response.get("message")?.asString ?: "Python 爬虫调用失败",
                )
            }
            val result = response.get("result")
            return if (validate) {
                true
            } else {
                result?.takeIf { !it.isJsonNull }?.asString ?: "{}"
            }
        } catch (e: SpiderException) {
            throw e
        } catch (e: Exception) {
            throw SpiderException(
                "spider_process_crashed",
                "Python 爬虫进程异常（${e.javaClass.simpleName}），请重试",
            )
        } finally {
            runCatching { socket.close() }
        }
    }

    private fun connectIsolated(attempts: Int): LocalSocket? {
        val address = LocalSocketAddress(
            PythonSpiderService.socketName(appContext.packageName),
            LocalSocketAddress.Namespace.ABSTRACT,
        )
        repeat(attempts) {
            try {
                return LocalSocket().apply { connect(address) }
            } catch (e: Exception) {
                Thread.sleep(100)
            }
        }
        return null
    }

    // -------------------------------------------------------------------- JS

    /** 内置 JS 引擎；糖果全平台 JS 站默认走 Go 核心，本路径为安卓内置 Rhino。 */
    private fun jsEngine(): JsSpiderRuntime = bundledJsEngine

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
        val siteKey: String,
        val scriptPath: String,
        val ext: String,
        val method: String,
        val args: List<Any?>,
        val isolated: Boolean = false,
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
                    siteKey = text("siteKey"),
                    scriptPath = text("scriptPath"),
                    // ext 约定为字符串；若上层传了 Map/List，转 JSON 字符串兼容。
                    ext = when (extValue) {
                        null -> ""
                        is String -> extValue
                        else -> Gson().toJson(extValue)
                    },
                    method = text("method"),
                    args = (map["args"] as? List<*>)?.toList() ?: emptyList(),
                    isolated = map["isolated"] == true,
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
        const val SNIFF_TIMEOUT_MS = 20_000L
        val MEDIA_EXT = Regex("""\.(m3u8|mp4|mkv|flv|mov|webm|m4v|avi)$""")
        val NON_MEDIA_EXT = Regex("""\.(ts|jpg|jpeg|png|gif|webp|svg|ico|css|js|json|woff2?|ttf)$""")
    }
}
