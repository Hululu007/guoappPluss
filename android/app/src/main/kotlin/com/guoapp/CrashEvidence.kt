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
 *    信号终止，并带退出时 PSS/RSS 内存量。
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
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        recordPreviousExitApi30(context)
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun recordPreviousExitApi30(context: Context) {
        val manager =
            context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                ?: return
        val reasons = manager.getHistoricalProcessExitReasons(
            context.packageName, 0, 5,
        )
        if (reasons.isEmpty()) return
        val prefs = context.getSharedPreferences("crash_evidence", Context.MODE_PRIVATE)
        val lastSeen = prefs.getLong("last_exit_timestamp", 0L)
        val newest = reasons.maxOf { it.timestamp }
        // 只补记上次启动后新发生的异常退出，正常退出不记；
        // 时间戳推进到最新一条，旧记录不重复上报。
        val crash = reasons
            .filter { it.timestamp > lastSeen && isAbnormalExit(it.reason) }
            .maxByOrNull { it.timestamp }
        if (crash != null) {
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
            writePending(
                context,
                source = "android-exit",
                type = "process-exit-" + exitReasonName(crash.reason),
                message = "reason=${exitReasonName(crash.reason)} " +
                    "status=${crash.status} pssKb=${crash.pss} rssKb=${crash.rss} " +
                    "description=${crash.description.orEmpty()}",
                stack = trace,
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
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> true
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

    private fun writePending(
        context: Context,
        source: String,
        type: String,
        message: String,
        stack: String,
    ) {
        val dir = File(context.filesDir, "crash")
        if (!dir.exists()) dir.mkdirs()
        val scrubbedStack = scrub(stack)
        val head = scrubbedStack.lines().take(5).joinToString("\n")
        val fingerprint = sha256Hex("$source\n$type\n$head")
        val file = File(
            dir,
            "pending-${System.currentTimeMillis()}-${fingerprint.take(12)}.json",
        )
        if (file.exists()) return
        val version = runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0)
                .versionName.orEmpty()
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
            .put("time", isoNow())
        file.writeText(payload.toString())
        // 待报上限与 Dart 侧同口径（5 条）：反复崩溃且上报
        // 未开启时不无限堆积小文件。
        val pending = dir.listFiles { entry ->
            entry.isFile && entry.name.startsWith("pending-")
        }?.sortedByDescending { it.lastModified() }.orEmpty()
        pending.drop(5).forEach { runCatching { it.delete() } }
    }

    private fun scrub(value: String): String = value
        .replace(Regex("""https?://\S+"""), "<url>")
        .replace(Regex("""(/[\w.\-]+)+/"""), "<path>/")
        .replace(Regex("""\b[A-Za-z0-9_\-]{32,}\b"""), "<token>")

    private fun sha256Hex(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    private fun isoNow(): String {
        val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        format.timeZone = TimeZone.getTimeZone("UTC")
        return format.format(Date())
    }
}
