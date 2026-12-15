package com.guoapp

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * 原生侧崩溃证据落盘：此前只有 Dart 框架错误与 Go panic 有
 * 记录，Java/Kotlin 未捕获异常、native 信号崩溃、系统低内存
 * 杀进程（LMK）闪退回桌面后无任何证据，只能靠猜。
 *
 * 两路证据统一写成与 Dart CrashReporter / Go saveNativeCrash
 * 相同的 pending-*.json 格式到 filesDir/crash/（Dart 支持
 * 目录即 filesDir），下次启动由 Dart 层静默上报、诊断页可见：
 *  - Thread 未捕获异常：落盘后链回原 handler，进程照常死，
 *    不吞崩溃、不改行为；
 *  - ApplicationExitInfo（API 30+）：启动时读上次进程退出
 *    原因，区分 native 崩溃 / Java 崩溃 / 低内存杀 / ANR /
 *    信号终止，并带退出时 PSS/RSS 内存量。API < 30（Android 10
 *    及以下）系统不提供退出原因，native 崩溃/低内存杀无此证据，
 *    只有未捕获异常一路，诊断页已如实标注。
 * 只记最小信息并脱敏（URL/本地路径/长令牌），与 Dart 侧同口径。
 */
object CrashEvidence {

    private var installed = false

    fun install(context: Context) {
        val appContext = context.applicationContext
        if (!installed) {
            installed = true
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                runCatching {
                    writePending(
                        appContext,
                        source = "android-uncaught",
                        type = error.javaClass.name,
                        message = error.message.orEmpty(),
                        stack = error.stackTraceToString()
                            .lines().take(30).joinToString("\n"),
                    )
                }
                if (previous != null) {
                    previous.uncaughtException(thread, error)
                } else {
                    // 无原 handler 时保持默认行为：杀进程，不假装没崩。
                    android.os.Process.killProcess(android.os.Process.myPid())
                    kotlin.system.exitProcess(10)
                }
            }
        }
        runCatching { recordPreviousExit(appContext) }
    }

    private fun recordPreviousExit(context: Context) {
        // API < 30 无 ApplicationExitInfo，如实缺口（见类注释），
        // 不拿别的信号冒充退出原因。
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        recordPreviousExitApi30(context)
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun recordPreviousExitApi30(context: Context) {
        val manager =
            context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                ?: return
        // 取 16 条而非 5 条：崩溃循环/多进程退出时异常记录可能
        // 被正常退出挤出前 5 条，漏记就是无证据闪退。
        val reasons = manager.getHistoricalProcessExitReasons(
            context.packageName, 0, 16,
        )
        if (reasons.isEmpty()) return
        val prefs = context.getSharedPreferences("crash_evidence", Context.MODE_PRIVATE)
        val lastSeen = prefs.getLong("last_exit_timestamp", 0L)
        val newest = reasons.maxOf { it.timestamp }
        // 首次启用本功能时系统里可能躺着很久以前的退出记录，
        // 只补记近 7 天的，避免把陈年崩溃当最近崩溃展示。
        val baseline = if (lastSeen > 0L) {
            lastSeen
        } else {
            System.currentTimeMillis() - 7L * 24 * 60 * 60 * 1000
        }
        // 上次启动后新发生的异常退出逐条补记（崩溃循环时可能
        // 多条，只记最新一条会丢次数与先后），正常退出不记；
        // 时间戳推进到最新一条，旧记录不重复上报。封顶 5 条
        // 防极端循环把待报目录刷满。
        val crashes = reasons
            .filter { it.timestamp > baseline && isAbnormalExit(it.reason) }
            .sortedByDescending { it.timestamp }
            .take(5)
        for (crash in crashes) {
            val trace = runCatching {
                crash.traceInputStream?.use { input ->
                    val buffer = ByteArray(8192)
                    var total = 0
                    while (total < buffer.size) {
                        val read = input.read(buffer, total, buffer.size - total)
                        if (read < 0) break
                        total += read
                    }
                    String(buffer, 0, total, Charsets.UTF_8)
                        .lines().take(30).joinToString("\n")
                }
            }.getOrNull().orEmpty()
            // 进程名只留后缀（主进程记 main）：子进程死亡与主
            // 进程闪退是两回事，不标清会误判；完整进程名含包名，
            // 没必要带进诊断。importance 区分前台/后台被杀。
            val processLabel = crash.processName
                ?.removePrefix(context.packageName)
                ?.takeIf { it.isNotEmpty() } ?: "main"
            writePending(
                context,
                source = "android-exit",
                type = "process-exit-" + exitReasonName(crash.reason),
                message = "reason=${exitReasonName(crash.reason)} " +
                    "status=${crash.status} pssKb=${crash.pss} rssKb=${crash.rss} " +
                    "process=$processLabel importance=${crash.importance} " +
                    "description=${crash.description.orEmpty()}",
                stack = trace,
                // 时间记退出时刻而非补记时刻：诊断页展示与
                // 未捕获异常去重都靠它，记成启动时刻会误导。
                timeMillis = crash.timestamp,
            )
        }
        if (newest > lastSeen) {
            prefs.edit().putLong("last_exit_timestamp", newest).apply()
        }
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun isAbnormalExit(reason: Int): Boolean = when (reason) {
        ApplicationExitInfo.REASON_SIGNALED,
        ApplicationExitInfo.REASON_LOW_MEMORY,
        ApplicationExitInfo.REASON_CRASH,
        ApplicationExitInfo.REASON_CRASH_NATIVE,
        ApplicationExitInfo.REASON_ANR,
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE,
        // 依赖进程死亡、权限变更、原因未明同样是「闪退回桌面」
        // 的真实成因，记下来诊断页人话区分，不记只能靠猜。
        // EXIT_SELF/USER_REQUESTED/USER_STOPPED 是正常退出，不记。
        ApplicationExitInfo.REASON_DEPENDENCY_DIED,
        ApplicationExitInfo.REASON_PERMISSION_CHANGE,
        ApplicationExitInfo.REASON_OTHER -> true
        else -> false
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun exitReasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_SIGNALED -> "signaled"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "low-memory"
        ApplicationExitInfo.REASON_CRASH -> "crash"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "crash-native"
        ApplicationExitInfo.REASON_ANR -> "anr"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE ->
            "excessive-resource"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE ->
            "initialization-failure"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "dependency-died"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "permission-change"
        ApplicationExitInfo.REASON_OTHER -> "other"
        else -> "reason-$reason"
    }

    /**
     * 桥层捕获到的严重 Error（OOM/栈溢出等）落盘：这类错误
     * 被 catch 后进程可能稍后仍被系统杀掉，不走未捕获
     * handler，不记就又是无证据闪退。
     */
    fun record(context: Context, source: String, error: Throwable) {
        runCatching {
            writePending(
                context.applicationContext,
                source = source,
                type = error.javaClass.name,
                message = error.message.orEmpty(),
                stack = error.stackTraceToString()
                    .lines().take(30).joinToString("\n"),
            )
        }
    }

    @Suppress("DEPRECATION") // versionCode 仅 API<28 兜底用
    private fun writePending(
        context: Context,
        source: String,
        type: String,
        message: String,
        stack: String,
        timeMillis: Long = System.currentTimeMillis(),
    ) {
        val dir = File(context.filesDir, "crash")
        if (!dir.exists()) dir.mkdirs()
        val scrubbedStack = scrub(stack)
        val head = scrubbedStack.lines().take(5).joinToString("\n")
        // 退出记录同因同栈（常为空栈）反复发生时靠时刻区分，
        // 否则指纹相同会被上报去重吞掉、诊断只剩一条；未捕获
        // 异常保持原指纹口径，同崩溃 24h 内不重复上报。
        val seed = if (source == "android-exit") {
            "$source\n$type\n$timeMillis\n$head"
        } else {
            "$source\n$type\n$head"
        }
        val fingerprint = sha256Hex(seed)
        val file = File(
            dir,
            "pending-$timeMillis-${fingerprint.take(12)}.json",
        )
        if (file.exists()) return
        val version = runCatching {
            val info = context.packageManager
                .getPackageInfo(context.packageName, 0)
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                info.versionCode.toLong()
            }
            val name = info.versionName.orEmpty()
            if (name.isEmpty()) "" else "$name+$code"
        }.getOrDefault("")
        val payload = JSONObject()
            .put("version", version)
            .put("platform", "android")
            .put(
                "osVersion",
                "Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})",
            )
            .put("source", source)
            .put("type", type)
            .put("message", scrub(message).take(500))
            .put("stack", scrubbedStack)
            .put("fingerprint", fingerprint)
            .put("time", isoTime(timeMillis))
        file.writeText(payload.toString())
        // 待报上限与 Dart 侧同口径（10 条）：一次崩溃可能产生
        // 未捕获异常 + 退出记录两份证据，反复崩溃且上报未开启
        // 时不无限堆积小文件，也不把未上报旧证据过早挤掉。
        val pending = dir.listFiles { entry ->
            entry.isFile && entry.name.startsWith("pending-")
        }?.sortedByDescending { it.lastModified() }.orEmpty()
        pending.drop(10).forEach { runCatching { it.delete() } }
    }

    private fun scrub(value: String): String = value
        .replace(Regex("""https?://\S+"""), "<url>")
        .replace(Regex("""(/[\w.\-]+)+/"""), "<path>/")
        .replace(Regex("""\b[A-Za-z0-9_\-]{32,}\b"""), "<token>")

    private fun sha256Hex(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    private fun isoTime(timeMillis: Long): String {
        val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        format.timeZone = TimeZone.getTimeZone("UTC")
        return format.format(Date(timeMillis))
    }
}
