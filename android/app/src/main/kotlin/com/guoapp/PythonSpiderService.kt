package com.guoapp

import android.app.Service
import android.content.Intent
import android.net.LocalServerSocket
import android.net.LocalSocket
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import android.os.IBinder
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.jiaguoliang.candy.runtime.api.SpiderDeadline
import com.jiaguoliang.candy.runtime.api.SpiderRuntimeException
import com.jiaguoliang.candy.runtime.python.PythonSpiderEngine
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.util.concurrent.Executors

/**
 * Python 爬虫独立进程（:spider）宿主，spike 批默认关。
 *
 * py native 段错误/死循环/OOM 只死本进程，主进程播放不受影响；
 * 主进程经本机 socket + JSON-lines 调用（令牌校验，不用
 * Binder 传大 JSON，1MB 上限 detail/search 易超）。
 * 协议：一行请求 {op,siteKey,scriptPath,ext,method,argsJson,
 * deadlineMs}，一行响应 {ok,result} 或 {ok:false,code,message}。
 */
class PythonSpiderService : Service() {

    private val gson = Gson()
    private val engineDelegate = lazy { PythonSpiderEngine().apply { init(applicationContext) } }
    private val engine by engineDelegate
    private var server: LocalServerSocket? = null
    private val serving = AtomicBoolean(false)
    private val workers = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "guoapp-spider-proc").apply { isDaemon = true }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (serving.compareAndSet(false, true)) {
            workers.execute { serve() }
        }
        return START_NOT_STICKY
    }

    private fun serve() {
        val socket = try {
            LocalServerSocket(socketName(packageName))
        } catch (e: Exception) {
            serving.set(false)
            stopSelf()
            return
        }
        server = socket
        while (true) {
            val client = try {
                socket.accept()
            } catch (e: Exception) {
                break
            }
            workers.execute { handle(client) }
        }
    }

    private fun handle(client: LocalSocket) {
        try {
            val reader = BufferedReader(InputStreamReader(client.inputStream, Charsets.UTF_8))
            val writer = BufferedWriter(OutputStreamWriter(client.outputStream, Charsets.UTF_8))
            val line = reader.readLine() ?: return
            val response = execute(line)
            writer.write(gson.toJson(response))
            writer.write("\n")
            writer.flush()
        } catch (e: Exception) {
            // 连接断开/进程将死：主进程按崩溃处理并重启本进程。
        } finally {
            runCatching { client.close() }
        }
    }

    private fun execute(line: String): Map<String, Any?> {
        val request = try {
            gson.fromJson(line, JsonObject::class.java)
        } catch (e: Exception) {
            return failure("spider_invalid", "爬虫进程请求格式错误")
        }
        fun text(key: String): String =
            request.get(key)?.takeIf { !it.isJsonNull }?.asString ?: ""
        if (text("token") != token(applicationContext)) {
            return failure("spider_invalid", "爬虫进程令牌校验失败")
        }
        val deadlineMs = request.get("deadlineMs")?.takeIf { !it.isJsonNull }?.asLong ?: 0L
        if (deadlineMs > 0) SpiderDeadline.set(deadlineMs)
        return try {
            val result: Any = when (text("op")) {
                "validate" -> {
                    engine.validate(text("scriptPath"))
                    true
                }
                "call" -> engine.call(
                    text("siteKey"),
                    text("scriptPath"),
                    text("ext"),
                    text("method"),
                    text("argsJson").ifBlank { "[]" },
                )
                else -> return failure("spider_invalid", "爬虫进程不支持的操作")
            }
            mapOf("ok" to true, "result" to result)
        } catch (e: SpiderRuntimeException) {
            failure(e.code, e.message ?: "Python 爬虫调用失败")
        } catch (e: Throwable) {
            if (e is OutOfMemoryError || e is StackOverflowError) {
                CrashEvidence.record(applicationContext, "spider-process", e)
            }
            failure("spider_error", "爬虫执行失败（${e.javaClass.simpleName}）")
        } finally {
            SpiderDeadline.clear()
        }
    }

    private fun failure(code: String, message: String): Map<String, Any?> =
        mapOf("ok" to false, "code" to code, "message" to message)

    override fun onDestroy() {
        runCatching { server?.close() }
        server = null
        workers.shutdownNow()
        if (engineDelegate.isInitialized()) {
            runCatching { engine.dispose() }
        }
        super.onDestroy()
    }

    companion object {
        fun socketName(packageName: String): String = "guoapp-spider-$packageName"

        /** 私有目录令牌：抽象 socket 任何应用可连，请求必须带
         *  主进程生成的令牌，其他应用读不到私有文件调不动。 */
        fun token(context: android.content.Context): String {
            val file = File(context.filesDir, "spider-token")
            // 双进程首启竞态：文件锁内读/建 + 临时文件改名，
            // 两边拿到同一令牌，不再 spider_invalid。
            val lockFile = File(context.filesDir, "spider-token.lock")
            return try {
                java.io.RandomAccessFile(lockFile, "rw").use { raf ->
                    raf.channel.lock().use {
                        val existing = runCatching { file.readText().trim() }.getOrNull()
                        if (!existing.isNullOrEmpty()) {
                            existing
                        } else {
                            val created = java.util.UUID.randomUUID().toString()
                            val tmp = File(context.filesDir, "spider-token.tmp")
                            tmp.writeText(created)
                            if (!tmp.renameTo(file)) {
                                runCatching { file.readText().trim() }
                                    .getOrNull()?.takeIf { it.isNotEmpty() } ?: created
                            } else {
                                created
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                runCatching { file.readText().trim() }.getOrNull()
                    ?.takeIf { it.isNotEmpty() }
                    ?: java.util.UUID.randomUUID().toString()
            }
        }
    }
}
