package com.guoapp

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import com.jiaguoliang.candy.runtime.api.JarSpiderRuntime
import com.jiaguoliang.candy.runtime.api.JsSpiderRuntime
import com.jiaguoliang.candy.runtime.api.PythonSpiderRuntime
import com.jiaguoliang.candy.runtime.api.RuntimeModuleSpec
import dalvik.system.DexClassLoader
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.zip.ZipFile

/**
 * 运行时模块宿主侧管理（照 FongMi catalog 形态自建，通用接口）：
 * 三个引擎模块 python / js / jar，装上即可兼容任意 FongMi/TVBox
 * 接口，换接口只换站点脚本与 ext，引擎不变。流程：
 * 拉 catalog 清单 -> 按 id/packageName/compatibilityId/ABI/minSdk 选包 ->
 * 多加速源下载（国内/电视盒子 GitHub 直连常超时，失败自动换源、
 * 断点续传）校验 size/sha256 -> 校验包名、签名、runtime.json ->
 * PackageInstaller 安装（系统确认框）-> DexClassLoader 加载入口类。
 *
 * 签名默认须与宿主一致；其他宿主（如上游小果）复用同一批模块包时，
 * 把模块发布者签名写进自己 Manifest 的 trustedSigners meta-data
 * （RuntimeModuleSpec.TRUSTED_SIGNERS_META_DATA），即可加载。
 *
 * 模块未装/不兼容/签名不对时返回 null：Python 用宿主内置同一份
 * 引擎源码兜底，JS 用 Go 核心引擎兜底，现有站点不断。
 */
class RuntimeModuleManager(context: Context) {

    private val appContext: Context = context.applicationContext

    /** 一个引擎模块的规格（与 RuntimeModuleSpec 常量一一对应）。 */
    private data class Spec(
        val id: String,
        val packageName: String,
        val compatibilityId: String,
        val entryClass: String,
        val childFirstPrefixes: List<String>,
    )

    private val specs = listOf(
        Spec(
            RuntimeModuleSpec.PYTHON_MODULE_ID,
            RuntimeModuleSpec.PYTHON_PACKAGE_NAME,
            RuntimeModuleSpec.PYTHON_COMPATIBILITY_ID,
            RuntimeModuleSpec.PYTHON_ENTRY_CLASS,
            listOf(
                "com.jiaguoliang.candy.runtime.python.",
                "com.chaquo.python.",
            ),
        ),
        Spec(
            RuntimeModuleSpec.JAR_MODULE_ID,
            RuntimeModuleSpec.JAR_PACKAGE_NAME,
            RuntimeModuleSpec.JAR_COMPATIBILITY_ID,
            RuntimeModuleSpec.JAR_ENTRY_CLASS,
            listOf(
                "com.jiaguoliang.candy.runtime.jar.",
                "com.github.catvod.",
                "com.orhanobut.logger.",
                "okhttp3.", "okio.", "com.google.gson.", "org.jsoup.",
            ),
        ),
        Spec(
            RuntimeModuleSpec.JS_MODULE_ID,
            RuntimeModuleSpec.JS_PACKAGE_NAME,
            RuntimeModuleSpec.JS_COMPATIBILITY_ID,
            RuntimeModuleSpec.JS_ENTRY_CLASS,
            listOf(
                "com.jiaguoliang.candy.runtime.js.",
                "org.mozilla.javascript.",
                "okhttp3.", "okio.", "com.google.gson.",
            ),
        ),
    ).associateBy { it.id }

    private class Loaded(val engine: Any, val versionCode: Long)

    private val loaded = mutableMapOf<String, Loaded>()
    private val restartRequiredIds = mutableSetOf<String>()

    /**
     * 宿主内置 Python 已启动（解释器进程级单例、native 库已加载）：
     * 此时再加载模块版 Chaquopy 会冲突，模块须重启 App 后优先接管。
     */
    @Volatile
    private var bundledPythonStarted = false

    fun markBundledPythonStarted() {
        bundledPythonStarted = true
        if (loaded[RuntimeModuleSpec.PYTHON_MODULE_ID] == null &&
            installedInfo(specs.getValue(RuntimeModuleSpec.PYTHON_MODULE_ID)) != null
        ) {
            synchronized(this) {
                restartRequiredIds += RuntimeModuleSpec.PYTHON_MODULE_ID
            }
        }
    }

    fun catalogUrl(): String {
        val meta = runCatching {
            appContext.packageManager.getApplicationInfo(
                appContext.packageName,
                PackageManager.GET_META_DATA,
            ).metaData?.getString(RuntimeModuleSpec.CATALOG_META_DATA)
        }.getOrNull()
        return meta?.takeIf { it.isNotBlank() }
            ?: RuntimeModuleSpec.DEFAULT_CATALOG_URL
    }

    private fun specFor(moduleId: String): Spec =
        specs[moduleId] ?: throw IllegalArgumentException("未知运行时模块：$moduleId")

    // ------------------------------------------------------------------ 状态

    /** 已安装模块状态（不联网），给 Dart 运行时页签显示。 */
    fun status(moduleId: String): Map<String, Any?> {
        val spec = specFor(moduleId)
        val info = installedInfo(spec)
        val runtimeJson = info?.applicationInfo?.sourceDir
            ?.let { readRuntimeJson(File(it)) }
        val compatibilityOk = runtimeJson != null &&
            runtimeJson.get("compatibilityId")?.asString == spec.compatibilityId &&
            runtimeJson.get("entryClass")?.asString == spec.entryClass
        return mapOf(
            "id" to moduleId,
            "installed" to (info != null),
            "versionCode" to (info?.let { versionCodeOf(it) } ?: 0L),
            "versionName" to (info?.versionName ?: ""),
            "compatibilityOk" to compatibilityOk,
            "signatureOk" to (info != null && signatureTrusted(info)),
            "loadedVersionCode" to (synchronized(this) {
                loaded[moduleId]?.versionCode ?: 0L
            }),
            "restartRequired" to synchronized(this) {
                moduleId in restartRequiredIds
            },
            // 内置引擎兜底还在：模块没装站点也能跑（JS 为 Go 核心）。
            "bundledFallback" to true,
            "catalogUrl" to catalogUrl(),
        )
    }

    private fun installedInfo(spec: Spec): PackageInfo? = runCatching {
        @Suppress("DEPRECATION")
        appContext.packageManager.getPackageInfo(
            spec.packageName,
            PackageManager.GET_SIGNING_CERTIFICATES,
        )
    }.getOrNull()

    private fun versionCodeOf(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }

    /**
     * 模块签名须与宿主一致，或在宿主 Manifest trustedSigners 名单内
     * （通用模块给其他宿主复用），防止第三方冒充模块包被加载执行。
     */
    private fun signatureTrusted(info: PackageInfo): Boolean {
        val module = signingDigests(info)
        if (module.isEmpty()) return false
        val host = signingDigests(
            runCatching {
                @Suppress("DEPRECATION")
                appContext.packageManager.getPackageInfo(
                    appContext.packageName,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            }.getOrNull(),
        )
        if (host.isNotEmpty() && host == module) return true
        val trusted = runCatching {
            appContext.packageManager.getApplicationInfo(
                appContext.packageName,
                PackageManager.GET_META_DATA,
            ).metaData?.getString(RuntimeModuleSpec.TRUSTED_SIGNERS_META_DATA)
        }.getOrNull()
            ?.split(',', ';', ' ', '\n')
            ?.map { it.trim().lowercase().replace(":", "") }
            ?.filter { it.isNotEmpty() }
            ?.toSet()
            ?: emptySet()
        return trusted.isNotEmpty() && module.all { it in trusted }
    }

    private fun signingDigests(info: PackageInfo?): Set<String> {
        if (info == null) return emptySet()
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.toList() ?: emptyList()
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.toList() ?: emptyList()
        }
        return signatures.map { signature ->
            MessageDigest.getInstance("SHA-256")
                .digest(signature.toByteArray())
                .joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    /** 从 APK 的 assets/runtime.json 读模块自描述元数据。 */
    private fun readRuntimeJson(apk: File): JsonObject? = runCatching {
        ZipFile(apk).use { zip ->
            val entry = zip.getEntry("assets/runtime.json") ?: return null
            val text = zip.getInputStream(entry).bufferedReader().readText()
            JsonParser.parseString(text).asJsonObject
        }
    }.getOrNull()

    // ------------------------------------------------------------------ 清单

    data class Artifact(
        val abi: String,
        val minSdk: Int,
        val size: Long,
        val sha256: String,
        val url: String,
        /** catalog 里可选的加速地址（新清单自带，旧清单靠宿主按 url 派生）。 */
        val mirrors: List<String> = emptyList(),
    )

    data class CatalogModule(
        val id: String,
        val packageName: String,
        val compatibilityId: String,
        val versionCode: Long,
        val versionName: String,
        val artifact: Artifact,
    )

    /** 拉 catalog 并选出本机可装的模块包；没有/不兼容返回 null。 */
    fun fetchCatalogModule(moduleId: String): CatalogModule? {
        val spec = specFor(moduleId)
        val text = httpGetText(catalogUrl())
        val root = JsonParser.parseString(text).asJsonObject
        val modules = root.getAsJsonArray("modules") ?: return null
        for (element in modules) {
            val module = element.asJsonObject
            if (module.get("id")?.asString != moduleId) continue
            // compatibilityId 对不上当没发布：旧宿主不装用不了的新模块。
            if (module.get("packageName")?.asString != spec.packageName) continue
            if (module.get("compatibilityId")?.asString !=
                spec.compatibilityId
            ) {
                continue
            }
            val artifacts = module.getAsJsonArray("artifacts") ?: continue
            val artifact = artifacts.map { it.asJsonObject }
                .map {
                    Artifact(
                        abi = it.get("abi")?.asString ?: "",
                        minSdk = it.get("minSdk")?.asInt ?: 0,
                        size = it.get("size")?.asLong ?: 0L,
                        sha256 = it.get("sha256")?.asString ?: "",
                        url = it.get("url")?.asString ?: "",
                        mirrors = it.getAsJsonArray("mirrors")
                            ?.mapNotNull { mirror ->
                                mirror.takeIf { element ->
                                    element.isJsonPrimitive
                                }?.asString?.takeIf { value ->
                                    isHttpsUrl(value)
                                }
                            }
                            ?: emptyList(),
                    )
                }
                .filter { candidate ->
                    // 清单经加速镜像到达，不可信：只认 https、64 位
                    // sha256 与有界大小（size<=0 时下载无上限填盘）。
                    candidate.minSdk <= Build.VERSION.SDK_INT &&
                        isHttpsUrl(candidate.url) &&
                        candidate.sha256.matches(Regex("[0-9a-fA-F]{64}")) &&
                        candidate.size in 1..MAX_MODULE_BYTES
                }
                // 本机 ABI 优先序选包（SUPPORTED_ABIS 已按偏好排序），
                // universal 兜底；Python 多 ABI artifact 靠这里选对。
                .minByOrNull { candidate ->
                    when {
                        candidate.abi == RuntimeModuleSpec.ABI_UNIVERSAL ->
                            Build.SUPPORTED_ABIS.size
                        candidate.abi in Build.SUPPORTED_ABIS ->
                            Build.SUPPORTED_ABIS.indexOf(candidate.abi)
                        else -> Int.MAX_VALUE
                    }
                }
                ?.takeIf { it.abi == RuntimeModuleSpec.ABI_UNIVERSAL ||
                    it.abi in Build.SUPPORTED_ABIS }
                ?: continue
            return CatalogModule(
                id = moduleId,
                packageName = spec.packageName,
                compatibilityId = spec.compatibilityId,
                versionCode = module.get("versionCode")?.asLong ?: 0L,
                versionName = module.get("versionName")?.asString ?: "",
                artifact = artifact,
            )
        }
        return null
    }

    /** 检查更新（联网）：返回清单版本与是否比已装新。 */
    fun checkUpdate(moduleId: String): Map<String, Any?> {
        val spec = specFor(moduleId)
        val catalog = fetchCatalogModule(moduleId)
            ?: return mapOf(
                "id" to moduleId,
                "available" to false,
                "message" to "清单里没有与本机兼容的模块包",
            )
        val installed = installedInfo(spec)?.let { versionCodeOf(it) } ?: 0L
        return mapOf(
            "id" to moduleId,
            "available" to (catalog.versionCode > installed),
            "versionCode" to catalog.versionCode,
            "versionName" to catalog.versionName,
            "size" to catalog.artifact.size,
            "abi" to catalog.artifact.abi,
            "installedVersionCode" to installed,
        )
    }

    // ------------------------------------------------------------------ 安装

    /**
     * 下载 + 校验 + 提交 PackageInstaller；系统确认框由
     * RuntimeInstallReceiver 拉起，最终结果经 onInstallResult 回调。
     * 返回 "installing" 表示已提交、等系统确认。
     */
    fun install(moduleId: String): Map<String, Any?> {
        val spec = specFor(moduleId)
        val catalog = fetchCatalogModule(moduleId)
            ?: throw IllegalStateException("清单里没有与本机兼容的模块包")
        val dir = File(appContext.cacheDir, "runtime").apply { mkdirs() }
        // versionName/abi 来自清单，拼文件名必须消毒防 ../ 穿越。
        val safeVersion = catalog.versionName
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
        val safeAbi = catalog.artifact.abi
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
        val apk = File(
            dir,
            "runtime-${catalog.id}-$safeVersion" +
                if (catalog.artifact.abi == RuntimeModuleSpec.ABI_UNIVERSAL) {
                    ".apk"
                } else {
                    "-$safeAbi.apk"
                },
        )
        download(
            downloadRoutes(catalog.artifact.url, catalog.artifact.mirrors),
            apk,
            catalog.artifact.size,
            catalog.artifact.sha256,
        )
        verifyDownloaded(apk, spec, catalog)
        commitInstall(spec, apk)
        return mapOf(
            "id" to moduleId,
            "state" to "installing",
            "versionCode" to catalog.versionCode,
            "versionName" to catalog.versionName,
        )
    }

    private fun verifyDownloaded(apk: File, spec: Spec, catalog: CatalogModule) {
        val artifact = catalog.artifact
        if (artifact.size > 0 && apk.length() != artifact.size) {
            throw IllegalStateException(
                "模块包大小不一致（${apk.length()} != ${artifact.size}）",
            )
        }
        val digest = MessageDigest.getInstance("SHA-256")
        apk.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        val sha256 = digest.digest()
            .joinToString("") { "%02x".format(it) }
        if (!sha256.equals(artifact.sha256, ignoreCase = true)) {
            throw IllegalStateException("模块包 sha256 校验失败，已拒绝安装")
        }
        @Suppress("DEPRECATION")
        val info = appContext.packageManager.getPackageArchiveInfo(
            apk.absolutePath,
            PackageManager.GET_SIGNING_CERTIFICATES,
        ) ?: throw IllegalStateException("模块包无法解析")
        if (info.packageName != spec.packageName) {
            throw IllegalStateException("模块包名不一致：${info.packageName}")
        }
        if (versionCodeOf(info) != catalog.versionCode) {
            throw IllegalStateException("模块包版本与清单不一致")
        }
        if (!signatureTrusted(info)) {
            throw IllegalStateException("模块包签名不受信任，已拒绝安装")
        }
        val runtimeJson = readRuntimeJson(apk)
            ?: throw IllegalStateException("模块包缺少 assets/runtime.json")
        if (runtimeJson.get("compatibilityId")?.asString !=
            spec.compatibilityId ||
            runtimeJson.get("entryClass")?.asString != spec.entryClass ||
            runtimeJson.get("packageName")?.asString != spec.packageName
        ) {
            throw IllegalStateException("模块 runtime.json 与清单不一致")
        }
    }

    private fun commitInstall(spec: Spec, apk: File) {
        val installer = appContext.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL,
        ).apply {
            setAppPackageName(spec.packageName)
        }
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            apk.inputStream().use { input ->
                session.openWrite("module.apk", 0, apk.length()).use { output ->
                    input.copyTo(output)
                    session.fsync(output)
                }
            }
            val intent = Intent(appContext, RuntimeInstallReceiver::class.java)
                .setAction(ACTION_INSTALL_RESULT)
            val pending = PendingIntent.getBroadcast(
                appContext,
                sessionId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_MUTABLE,
            )
            session.commit(pending.intentSender)
        }
    }

    /** 卸载走系统界面确认。 */
    fun uninstall(moduleId: String) {
        val spec = specFor(moduleId)
        val intent = Intent(
            Intent.ACTION_DELETE,
            Uri.parse("package:${spec.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        appContext.startActivity(intent)
    }

    // ------------------------------------------------------------------ 加载

    fun pythonEngineOrNull(): PythonSpiderRuntime? {
        // 内置 Python 已启动时不能再载模块版 Chaquopy，重启后接管。
        if (bundledPythonStarted &&
            synchronized(this) {
                loaded[RuntimeModuleSpec.PYTHON_MODULE_ID] == null
            }
        ) {
            return null
        }
        return engineOrNull(RuntimeModuleSpec.PYTHON_MODULE_ID)
            as PythonSpiderRuntime?
    }

    fun jsEngineOrNull(): JsSpiderRuntime? =
        engineOrNull(RuntimeModuleSpec.JS_MODULE_ID) as JsSpiderRuntime?

    fun jarEngineOrNull(): JarSpiderRuntime? =
        engineOrNull(RuntimeModuleSpec.JAR_MODULE_ID) as JarSpiderRuntime?

    /**
     * 加载已安装的引擎模块；未装/不兼容/签名不受信任返回 null（走兜底）。
     * 已加载旧版而模块已更新时继续用旧版并标 restartRequired。
     * init 传模块包 Context：Python 从模块 assets 解压运行时，
     * JS 读模块 assets。
     */
    @Synchronized
    private fun engineOrNull(moduleId: String): Any? {
        val spec = specFor(moduleId)
        val info = installedInfo(spec) ?: return null
        val installedVersion = versionCodeOf(info)
        loaded[moduleId]?.let { current ->
            if (current.versionCode != installedVersion) {
                restartRequiredIds += moduleId
            }
            return current.engine
        }
        if (!signatureTrusted(info)) return null
        val appInfo = info.applicationInfo ?: return null
        val sourceDir = appInfo.sourceDir ?: return null
        val runtimeJson = readRuntimeJson(File(sourceDir))
            ?: return null
        if (runtimeJson.get("compatibilityId")?.asString !=
            spec.compatibilityId
        ) {
            return null
        }
        val optimized = File(
            appContext.codeCacheDir,
            "runtime-$moduleId/$installedVersion",
        ).apply { mkdirs() }
        val loader = RuntimeDexClassLoader(
            sourceDir,
            optimized.absolutePath,
            // Python 带 .so：native 库目录指向模块已安装的 lib 目录。
            appInfo.nativeLibraryDir,
            appContext.classLoader,
            spec.childFirstPrefixes,
        )
        val entryClass = loader.loadClass(spec.entryClass)
        val engine = entryClass.getDeclaredConstructor().newInstance()
        val moduleContext = runCatching {
            appContext.createPackageContext(
                spec.packageName,
                Context.CONTEXT_INCLUDE_CODE or Context.CONTEXT_IGNORE_SECURITY,
            )
        }.getOrNull() ?: appContext
        // 两个接口都有 init(Context)，反射调用避免逐类型分支；
        // 接口类父优先加载，方法签名两侧一致。
        entryClass.getMethod("init", Context::class.java)
            .invoke(engine, moduleContext)
        loaded[moduleId] = Loaded(engine, installedVersion)
        restartRequiredIds -= moduleId
        return engine
    }

    /**
     * 拉 catalog：加速源逐个试（清单本身也在 GitHub Release 上，
     * 国内直连同样会超时），返回内容不是 JSON 当该源失败继续换。
     */
    private fun httpGetText(url: String): String {
        val failures = mutableListOf<String>()
        for (route in downloadRoutes(url)) {
            try {
                val text = httpGetTextOnce(route)
                if (text.trimStart().startsWith("{")) return text
                failures += "${routeHost(route)}：返回的不是清单"
            } catch (failure: Exception) {
                failures += "${routeHost(route)}：${failure.message}"
            }
        }
        throw IllegalStateException(
            "拉取模块清单失败（已试 ${failures.size} 条线路）：" +
                failures.joinToString("；"),
        )
    }

    private fun httpGetTextOnce(url: String): String {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 10_000
        connection.readTimeout = 15_000
        connection.setRequestProperty("User-Agent", "Candy (Android)")
        try {
            if (connection.responseCode !in 200..299) {
                throw IllegalStateException("HTTP ${connection.responseCode}")
            }
            // 清单大小封顶，防镜像返回无限大内容撑爆内存。
            val bytes = connection.inputStream.use { input ->
                val buffer = java.io.ByteArrayOutputStream()
                val chunk = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    buffer.write(chunk, 0, read)
                    if (buffer.size() > MAX_CATALOG_BYTES) {
                        throw IllegalStateException("模块清单过大")
                    }
                }
                buffer.toByteArray()
            }
            return String(bytes, Charsets.UTF_8)
        } finally {
            connection.disconnect()
        }
    }

    /**
     * 多线路下载模块包：加速源在前、GitHub 直连兜底，逐条试；
     * .part 断点跨线路保留（Range 续传，电视盒子弱网不用重下），
     * 单条线路太慢/断流/内容不对（大小或 sha256 不符，如加速站
     * 返回落地页）自动换下一条，全部失败才报错。
     */
    private fun download(
        routes: List<String>,
        target: File,
        expectedSize: Long,
        expectedSha256: String,
    ) {
        val temp = File(target.parentFile, target.name + ".part")
        val failures = mutableListOf<String>()
        for (route in routes) {
            try {
                downloadOnce(route, temp, expectedSize)
                if (expectedSize > 0 && temp.length() != expectedSize) {
                    val actual = temp.length()
                    temp.delete()
                    throw IllegalStateException(
                        "大小不一致（$actual != $expectedSize）",
                    )
                }
                if (expectedSha256.isNotBlank() &&
                    !sha256Of(temp).equals(expectedSha256, ignoreCase = true)
                ) {
                    temp.delete()
                    throw IllegalStateException("sha256 校验失败")
                }
                if (target.exists()) target.delete()
                check(temp.renameTo(target)) { "模块包落盘失败" }
                return
            } catch (failure: Exception) {
                failures += "${routeHost(route)}：${failure.message}"
            }
        }
        throw IllegalStateException(
            "下载模块包失败（已试 ${failures.size} 条线路）：" +
                failures.joinToString("；"),
        )
    }

    private fun downloadOnce(route: String, temp: File, expectedSize: Long) {
        var existing = if (temp.exists()) temp.length() else 0L
        if (expectedSize > 0 && existing > expectedSize) {
            temp.delete()
            existing = 0L
        }
        if (expectedSize > 0 && existing == expectedSize) return
        val connection = URL(route).openConnection() as HttpURLConnection
        connection.connectTimeout = 10_000
        // 读超时只卡断流：有数据在流就不误杀慢速盒子。
        connection.readTimeout = 30_000
        connection.setRequestProperty("User-Agent", "Candy (Android)")
        if (existing > 0) {
            connection.setRequestProperty("Range", "bytes=$existing-")
        }
        try {
            val code = connection.responseCode
            if (code == 416 && expectedSize > 0 && existing == expectedSize) {
                return
            }
            if (code !in 200..299) {
                throw IllegalStateException("HTTP $code")
            }
            // 服务器忽略 Range 回 200 时从头写，避免拼出坏包。
            val append = existing > 0 && code == 206
            var received = if (append) existing else 0L
            val startedAt = System.currentTimeMillis()
            val startedBytes = received
            connection.inputStream.use { input ->
                java.io.FileOutputStream(temp, append).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        received += read
                        if (received > MAX_MODULE_BYTES ||
                            (expectedSize > 0 && received > expectedSize)
                        ) {
                            throw IllegalStateException("下载内容大于清单大小")
                        }
                        // 线路几乎跑不动就换源（.part 保留续传）：
                        // 国内裸连 GitHub 常见只跑几 KB/s，干等不如换。
                        val elapsed = System.currentTimeMillis() - startedAt
                        if (elapsed > SLOW_ROUTE_WINDOW_MS &&
                            received - startedBytes <
                            SLOW_ROUTE_MIN_BYTES &&
                            (expectedSize <= 0 || received < expectedSize)
                        ) {
                            throw IllegalStateException("线路太慢，已换源")
                        }
                    }
                }
            }
            if (expectedSize > 0 && received < expectedSize) {
                throw IllegalStateException(
                    "下载中断（$received/$expectedSize）",
                )
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun sha256Of(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun routeHost(route: String): String =
        runCatching { URL(route).host }.getOrNull() ?: route

    companion object {
        /**
         * GitHub 加速前缀（前缀 + 完整原始地址）：与应用内更新同一批
         * 实测源（ghproxy.imciel.com 最快，gh-proxy.com 偏慢靠后），
         * 再补 Jordan 下载脚本里实测的 gh.nny.de5.net/gh.llkk.cc 等；
         * 顺序即尝试顺序，GitHub 直连永远最后兜底。catalog 生成脚本
         * scripts/runtime_catalog.py 与 Dart runtime_modules.dart 同表。
         */
        val MIRROR_PREFIXES = listOf(
            "https://ghproxy.imciel.com/",
            "https://gh-proxy.org/",
            "https://gh.nny.de5.net/",
            "https://gh.llkk.cc/",
            "https://edgeone.gh-proxy.org/",
            "https://ghfast.top/",
            "https://gh-proxy.com/",
        )

        /** 单条线路慢速判定：窗口内没跑够字节数就换源续传。 */
        private const val SLOW_ROUTE_WINDOW_MS = 15_000L
        private const val SLOW_ROUTE_MIN_BYTES = 256L * 1024
        private const val MAX_MODULE_BYTES = 512L * 1024 * 1024
        private const val MAX_CATALOG_BYTES = 2 * 1024 * 1024

        fun isHttpsUrl(value: String): Boolean {
            val url = runCatching { URL(value.trim()) }.getOrNull()
                ?: return false
            return url.protocol == "https" && url.host.isNotEmpty()
        }

        /**
         * 一个 GitHub 地址的全部下载线路：catalog 自带 mirrors 在前，
         * 再按加速前缀派生，原始直连最后；非 GitHub 地址不派生
         * （自建清单/内网地址原样用，只试 mirrors + 原始地址）。
         */
        fun downloadRoutes(
            url: String,
            mirrors: List<String> = emptyList(),
        ): List<String> {
            val safeMirrors = mirrors.filter { isHttpsUrl(it) }
            val host = runCatching { URL(url).host.lowercase() }
                .getOrNull() ?: return (safeMirrors + url).distinct()
            val onGitHub = host == "github.com" ||
                host.endsWith(".github.com") ||
                host.endsWith("githubusercontent.com")
            if (!onGitHub) return (safeMirrors + url).distinct()
            return (safeMirrors + MIRROR_PREFIXES.map { it + url } + url)
                .distinct()
        }

        const val ACTION_INSTALL_RESULT =
            "com.jiaguoliang.candy.runtime.INSTALL_RESULT"

        /** 安装结果回调（RuntimeChannel 注册，通知 Dart 刷新）。 */
        @Volatile
        var installResultListener: ((Boolean, String) -> Unit)? = null

        fun onInstallResult(success: Boolean, message: String) {
            installResultListener?.invoke(success, message)
        }
    }
}

/**
 * 模块 DexClassLoader：引擎与第三方依赖子优先（取模块那一份，
 * 宿主以后移除内置副本也不断）；接口库
 * com.jiaguoliang.candy.runtime.api. 与 Android 框架父优先，
 * 保证接口类只有宿主一份、入口类能 cast。
 */
private class RuntimeDexClassLoader(
    dexPath: String,
    optimizedDirectory: String,
    librarySearchPath: String?,
    parent: ClassLoader,
    private val childFirstPrefixes: List<String>,
) : DexClassLoader(dexPath, optimizedDirectory, librarySearchPath, parent) {

    override fun loadClass(name: String, resolve: Boolean): Class<*> {
        if (childFirstPrefixes.none { name.startsWith(it) }) {
            return super.loadClass(name, resolve)
        }
        synchronized(this) {
            findLoadedClass(name)?.let { loadedClass ->
                if (resolve) resolveClass(loadedClass)
                return loadedClass
            }
            return try {
                val loadedClass = findClass(name)
                if (resolve) resolveClass(loadedClass)
                loadedClass
            } catch (failure: ClassNotFoundException) {
                super.loadClass(name, resolve)
            }
        }
    }
}
