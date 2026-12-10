package com.guoapp

import android.content.ContentResolver
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.content.res.AssetManager
import android.content.res.Resources
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import com.github.catvod.Runtime
import com.github.catvod.crawler.SpiderApi
import com.github.catvod.utils.Path
import com.github.catvod.utils.Prefers
import com.google.gson.Gson
import dalvik.system.DexClassLoader
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.lang.reflect.Modifier
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 安卓爬虫桥：Java jar（csp_*）与 Python（.py）两套运行时，统一走
 * MethodChannel `com.guoapp/spider`。
 *
 * 契约（Dart 侧）：
 *  - method `call` / `validate`，arguments 为 Map：
 *    {kind:'java'|'python', siteId, className, jarPath, scriptPath,
 *     ext（字符串）, method, args（List）}
 *  - `call` 返回 JSON 字符串；`validate` 返回 true，失败抛 PlatformException
 *    （中文原因）。
 *  - args 形态：homeContent[true]、homeVideoContent[]、
 *    categoryContent[tid,pg,true,extendMap]、detailContent[[id]]、
 *    searchContent[key,false,pg]、playerContent[flag,id,[]]。
 *
 * 安全提示：jar/.py 都是任意代码，与 App 同进程同权限运行（能读 App 私有
 * 目录、发任意网络请求）。这里不做沙箱隔离，只做超时与异常收敛；来源可信
 * 与否由上层（用户导入/站点配置）把关。
 */
class SpiderBridge(context: Context, messenger: BinaryMessenger) {

    private val appContext: Context = context.applicationContext

    /**
     * 传给 jar 爬虫 init 的兼容 Context：不少 csp jar 在 Init 里校验宿主
     * 包名/App 名称白名单（只认 FongMi/TVBox 等影视仓包名与「影视」等
     * App 名，糖果包名不在表内会被判「包名不匹配」直接 return false）。
     * 这里只覆写 getPackageName 与 ApplicationInfo 标签做兼容呈现，
     * 文件/偏好/系统服务仍走真实 appContext，不改 App 本身身份。
     */
    private val spiderContext: Context by lazy { SpiderCompatContext(appContext) }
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

    /** jarPath|mtime|length -> DexClassLoader，避免同一 jar 反复解 dex。 */
    private val loaders = ConcurrentHashMap<String, DexClassLoader>()

    /** siteId|jarPath|className|ext -> 已 init 的爬虫实例。 */
    private val javaInstances = ConcurrentHashMap<String, Any>()

    @Volatile
    private var pythonReady = false
    private val pythonLock = Any()

    init {
        // 宿主 API 的静态入口先绑上 Context，jar 里的爬虫随时可能调用。
        Path.init(appContext)
        Prefers.init(appContext)
        // 新版 jar 通过 Runtime.context() 取宿主 Context，未注入会 NPE。
        Runtime.init(spiderContext)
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
        javaInstances.clear()
        loaders.clear()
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
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
    }

    private fun callSpider(request: Request): String {
        val raw = when (request.kind) {
            "java" -> callJava(request)
            "python" -> callPython(request)
            else -> throw SpiderException("spider_kind", "不支持的爬虫类型：${request.kind}")
        }
        return raw.ifBlank { "{}" }
    }

    // ------------------------------------------------------------------ Java

    private fun validateJava(request: Request) {
        // 只加载类 + 查入口方法，不实例化、不 init，避免触发网络请求。
        val clazz = loadJavaClass(request)
        val found = ENTRY_METHODS.any { name ->
            clazz.methods.any { it.name == name } ||
                generateSequence(clazz as Class<*>?) { it.superclass }
                    .any { type -> type.declaredMethods.any { it.name == name } }
        }
        if (!found) {
            throw SpiderException(
                "spider_invalid",
                "jar 中未找到爬虫入口方法（homeContent 等）：${clazz.name}",
            )
        }
    }

    private fun callJava(request: Request): String {
        val instance = javaInstance(request)
        // 同一实例串行执行：多数 csp 爬虫有内部状态，不是线程安全的。
        val value = synchronized(instance) { invokeJava(instance, request) }
        return when (value) {
            null -> "{}"
            is String -> value
            else -> runCatching { gson.toJson(value) }.getOrElse { value.toString() }
        }
    }

    private fun javaInstance(request: Request): Any {
        val key = listOf(request.siteId, request.jarPath, request.className, request.ext)
            .joinToString("|")
        javaInstances[key]?.let { return it }
        synchronized(javaInstances) {
            javaInstances[key]?.let { return it }
            val clazz = loadJavaClass(request)
            val instance = try {
                clazz.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            } catch (e: InvocationTargetException) {
                throw SpiderException.wrap(e.targetException ?: e)
            } catch (e: NoSuchMethodException) {
                throw SpiderException("spider_invalid", "爬虫类缺少无参构造：${clazz.name}")
            }
            initJava(instance, request.ext)
            javaInstances[key] = instance
            return instance
        }
    }

    private fun loadJavaClass(request: Request): Class<*> {
        val jar = File(request.jarPath)
        if (!jar.isFile) {
            throw SpiderException("spider_not_found", "jar 文件不存在：${request.jarPath}")
        }
        // Android 14+（targetSdk 34+）要求动态加载的 dex 文件只读，
        // 否则 DexClassLoader 抛 WritableDexFileException。
        // 上层更新 jar 时请先删除旧文件再写新文件，不要原地覆写。
        runCatching { if (jar.canWrite()) jar.setReadOnly() }
        val loaderKey = "${jar.absolutePath}|${jar.lastModified()}|${jar.length()}"
        val loader = loaders.getOrPut(loaderKey) {
            val optimized = File(appContext.codeCacheDir, "spider/${loaderKey.hashCode()}")
            optimized.mkdirs()
            DexClassLoader(
                jar.absolutePath,
                optimized.absolutePath,
                null,
                appContext.classLoader,
            )
        }
        val candidates = classCandidates(request.className)
        var lastError: Throwable? = null
        for (name in candidates) {
            try {
                return loader.loadClass(name)
            } catch (e: ClassNotFoundException) {
                lastError = e
            } catch (e: NoClassDefFoundError) {
                // 类在 jar 里但依赖的宿主/第三方类缺失，直接报清楚缺什么。
                throw SpiderException(
                    "spider_dependency",
                    "爬虫缺少依赖类：${e.message ?: name}（宿主 API 未覆盖，可反馈补齐）",
                )
            }
        }
        throw SpiderException(
            "spider_not_found",
            "jar 中未找到爬虫类：${candidates.joinToString(" / ")}" +
                (lastError?.message?.let { "（$it）" } ?: ""),
        )
    }

    /** className 可能是 `X`、`csp_X` 或全限定名，全部兼容。 */
    private fun classCandidates(raw: String): List<String> {
        val name = raw.trim()
        if (name.isEmpty()) {
            throw SpiderException("spider_invalid", "缺少爬虫类名 className")
        }
        val stripped = name.removePrefix("csp_")
        val candidates = linkedSetOf<String>()
        if (name.contains('.')) candidates += name
        candidates += "com.github.catvod.spider.$stripped"
        if (stripped != name) candidates += "com.github.catvod.spider.$name"
        candidates += stripped
        candidates += "spider.$stripped"
        return candidates.toList()
    }

    private fun initJava(instance: Any, ext: String) {
        val clazz = instance.javaClass
        // 静态/字段 Context 先注入：不少 jar 在 init/homeContent 里直接用
        // Runtime.context()、Init 静态字段或基类 context 字段取缓存目录，
        // 宿主没给就是 getCacheDir() on null 的 NPE。
        Runtime.init(spiderContext)
        injectJarStaticContext(clazz.classLoader)
        injectContextField(instance)
        // 先注入 SpiderApi：部分 jar 的 init/homeContent 会直接用 api.log 等，
        // 宿主没给会 NPE 或 NoClassDefFoundError。
        findMethod(clazz, "initApi", arrayOf(SpiderApi::class.java))
            ?.let { runCatching { invoke(instance, it, arrayOf<Any?>(SpiderApi())) } }
        val attempts: List<Pair<Array<Class<*>>, Array<Any?>>> = listOf(
            arrayOf<Class<*>>(Context::class.java, String::class.java) to
                arrayOf<Any?>(spiderContext, ext),
            arrayOf<Class<*>>(String::class.java) to arrayOf<Any?>(ext),
            arrayOf<Class<*>>(Context::class.java) to arrayOf<Any?>(spiderContext),
            emptyArray<Class<*>>() to emptyArray<Any?>(),
        )
        for ((types, values) in attempts) {
            val method = findMethod(clazz, "init", types) ?: continue
            invoke(instance, method, values)
            // 子类覆写 init 未调 super 时 context 字段仍可能为 null，再补一次。
            injectContextField(instance)
            return
        }
        // 没有 init 也允许：部分爬虫把 ext 写死在类里。
    }

    /** 给爬虫实例（含基类）名为 context 的 Context 字段补注入，静态字段同理。 */
    private fun injectContextField(instance: Any) {
        var current: Class<*>? = instance.javaClass
        while (current != null) {
            for (field in current.declaredFields) {
                if (field.name != "context" ||
                    !Context::class.java.isAssignableFrom(field.type)
                ) {
                    continue
                }
                runCatching {
                    field.isAccessible = true
                    if (Modifier.isStatic(field.modifiers)) {
                        if (field.get(null) == null) field.set(null, spiderContext)
                    } else if (field.get(instance) == null) {
                        field.set(instance, spiderContext)
                    }
                }
            }
            current = current.superclass
        }
    }

    /**
     * jar 自带 Init 静态 Context 持有者（如 com.github.catvod.spider.Init）
     * 的静态 Context 字段为空时补注入；只填空值，不覆写 jar 自己设的。
     */
    private fun injectJarStaticContext(loader: ClassLoader?) {
        loader ?: return
        for (name in listOf(
            "com.github.catvod.spider.Init",
            "com.github.catvod.crawler.Init",
        )) {
            val clazz = runCatching { Class.forName(name, false, loader) }
                .getOrNull() ?: continue
            for (field in clazz.declaredFields) {
                if (!Modifier.isStatic(field.modifiers) ||
                    !Context::class.java.isAssignableFrom(field.type)
                ) {
                    continue
                }
                runCatching {
                    field.isAccessible = true
                    if (field.get(null) == null) field.set(null, spiderContext)
                }
            }
        }
    }

    private fun invokeJava(instance: Any, request: Request): Any? {
        val clazz = instance.javaClass
        val args = request.args
        fun arg(index: Int): Any? = args.getOrNull(index)
        fun text(index: Int): String = arg(index)?.toString() ?: ""
        fun bool(index: Int, fallback: Boolean): Boolean =
            (arg(index) as? Boolean) ?: fallback
        fun textList(index: Int): List<String> =
            (arg(index) as? List<*>)?.map { it?.toString() ?: "" } ?: emptyList()

        val (method, values) = when (request.method) {
            "homeContent" -> {
                val m = findMethod(clazz, "homeContent", arrayOf(Boolean::class.javaPrimitiveType!!))
                    ?: findMethod(clazz, "homeContent", arrayOf(Boolean::class.java))
                    ?: missing(request.method, clazz)
                m to arrayOf<Any?>(bool(0, true))
            }
            "homeVideoContent" -> {
                val m = findMethod(clazz, "homeVideoContent", emptyArray())
                    ?: missing(request.method, clazz)
                m to emptyArray<Any?>()
            }
            "categoryContent" -> {
                val extend = HashMap<String, String>()
                (arg(3) as? Map<*, *>)?.forEach { (k, v) ->
                    extend[k?.toString() ?: ""] = when (v) {
                        null -> ""
                        is String -> v
                        else -> gson.toJson(v)
                    }
                }
                val m = findMethod(
                    clazz, "categoryContent",
                    arrayOf(
                        String::class.java, String::class.java,
                        Boolean::class.javaPrimitiveType!!, HashMap::class.java,
                    ),
                ) ?: findMethod(
                    clazz, "categoryContent",
                    arrayOf(
                        String::class.java, String::class.java,
                        Boolean::class.javaPrimitiveType!!, Map::class.java,
                    ),
                ) ?: missing(request.method, clazz)
                m to arrayOf<Any?>(text(0), text(1).ifEmpty { "1" }, bool(2, true), extend)
            }
            "detailContent" -> {
                val m = findMethod(clazz, "detailContent", arrayOf(List::class.java))
                    ?: missing(request.method, clazz)
                m to arrayOf<Any?>(textList(0))
            }
            "searchContent" -> {
                // 新版三参（带页码）优先，老版两参兜底。
                val three = findMethod(
                    clazz, "searchContent",
                    arrayOf(
                        String::class.java, Boolean::class.javaPrimitiveType!!,
                        String::class.java,
                    ),
                )
                if (three != null) {
                    three to arrayOf<Any?>(text(0), bool(1, false), text(2).ifEmpty { "1" })
                } else {
                    val two = findMethod(
                        clazz, "searchContent",
                        arrayOf(String::class.java, Boolean::class.javaPrimitiveType!!),
                    ) ?: missing(request.method, clazz)
                    two to arrayOf<Any?>(text(0), bool(1, false))
                }
            }
            "playerContent" -> {
                val m = findMethod(
                    clazz, "playerContent",
                    arrayOf(String::class.java, String::class.java, List::class.java),
                ) ?: missing(request.method, clazz)
                m to arrayOf<Any?>(text(0), text(1), textList(2))
            }
            else -> throw SpiderException(
                "spider_method", "不支持的爬虫方法：${request.method}",
            )
        }
        return invoke(instance, method, values)
    }

    private fun missing(name: String, clazz: Class<*>): Nothing =
        throw SpiderException("spider_invalid", "爬虫类 ${clazz.name} 未实现方法：$name")

    /** 沿继承链找方法（入口常定义在父类 Spider 或子类覆写）。 */
    private fun findMethod(
        clazz: Class<*>,
        name: String,
        types: Array<Class<*>>,
    ): Method? {
        var current: Class<*>? = clazz
        while (current != null) {
            try {
                return current.getDeclaredMethod(name, *types).apply { isAccessible = true }
            } catch (e: NoSuchMethodException) {
                current = current.superclass
            }
        }
        return null
    }

    private fun invoke(instance: Any, method: Method, values: Array<Any?>): Any? {
        return try {
            method.invoke(instance, *values)
        } catch (e: InvocationTargetException) {
            throw SpiderException.wrap(e.targetException ?: e)
        }
    }

    // ---------------------------------------------------------------- Python

    private fun ensurePython() {
        if (pythonReady) return
        synchronized(pythonLock) {
            if (pythonReady) return
            if (!Python.isStarted()) {
                Python.start(AndroidPlatform(appContext))
            }
            pythonReady = true
        }
    }

    private fun validatePython(request: Request) {
        val script = File(request.scriptPath)
        if (!script.isFile) {
            throw SpiderException("spider_not_found", "Python 脚本不存在：${request.scriptPath}")
        }
        ensurePython()
        // runner.validate 只编译/加载类并查入口，不实例化、不 init。
        Python.getInstance().getModule("spider_runner")
            .callAttr("validate", request.scriptPath)
    }

    private fun callPython(request: Request): String {
        val script = File(request.scriptPath)
        if (!script.isFile) {
            throw SpiderException("spider_not_found", "Python 脚本不存在：${request.scriptPath}")
        }
        ensurePython()
        // args 以 JSON 字符串传入，避免 Chaquopy 容器类型转换的边角问题。
        val result = Python.getInstance().getModule("spider_runner")
            .callAttr(
                "call",
                request.scriptPath,
                request.ext,
                request.method,
                gson.toJson(request.args),
            )
        return result?.toString() ?: "{}"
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
        val ENTRY_METHODS = listOf(
            "homeContent", "homeVideoContent", "categoryContent",
            "detailContent", "searchContent", "playerContent",
        )
    }
}

/** 见 SpiderBridge.spiderContext 说明：仅兼容呈现包名与 App 标签。 */
private class SpiderCompatContext(base: Context) : ContextWrapper(base) {

    /** 真实 App Context：文件/偏好/资源/系统服务全部委托它。 */
    private val real: Context = base

    override fun getPackageName(): String = COMPAT_PACKAGE

    // 目录类方法显式委托真实 appContext，避免任何一层包装下取到空目录；
    // 爬虫常用 context.getCacheDir()/getFilesDir() 存缓存与数据。
    override fun getCacheDir(): File = real.cacheDir
    override fun getFilesDir(): File = real.filesDir
    override fun getExternalCacheDir(): File? = real.externalCacheDir
    override fun getExternalCacheDirs(): Array<File> = real.externalCacheDirs
    override fun getExternalFilesDir(type: String?): File? =
        real.getExternalFilesDir(type)

    override fun getExternalFilesDirs(type: String?): Array<File> =
        real.getExternalFilesDirs(type)

    override fun getDir(name: String, mode: Int): File = real.getDir(name, mode)
    override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
        real.getSharedPreferences(name, mode)

    override fun getApplicationContext(): Context = real.applicationContext
    override fun getClassLoader(): ClassLoader = real.classLoader
    override fun getAssets(): AssetManager = real.assets
    override fun getResources(): Resources = real.resources
    override fun getContentResolver(): ContentResolver = real.contentResolver
    override fun getSystemService(name: String): Any? = real.getSystemService(name)
    override fun getPackageCodePath(): String = real.packageCodePath
    override fun getPackageResourcePath(): String = real.packageResourcePath

    override fun getPackageManager(): PackageManager =
        SpiderCompatPackageManager(super.getPackageManager(), super.getPackageName())

    override fun getApplicationInfo(): ApplicationInfo {
        val info = ApplicationInfo(super.getApplicationInfo())
        info.packageName = COMPAT_PACKAGE
        info.nonLocalizedLabel = COMPAT_LABEL
        info.labelRes = 0
        return info
    }

    private companion object {
        const val COMPAT_PACKAGE = "com.fongmi.android.tv"
        const val COMPAT_LABEL = "影视"
    }
}
