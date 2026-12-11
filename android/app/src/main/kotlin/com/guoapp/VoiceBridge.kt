package com.guoapp

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 小智长按说话语音桥（通道 duanju/voice）：系统 SpeechRecognizer 识别，
 * 事件回推 Dart 画声纹/填输入框。
 *
 * 口径参考唐三果：录音权限必须先在宿主 App 申请下来再启动识别，
 * 否则识别器拿到空权限只会失败（“给了权限也输入不了”多半是
 * Manifest 没声明 RECORD_AUDIO，或 Android 11+ 没声明 <queries>
 * 识别服务导致 isRecognitionAvailable=false，两者都在 Manifest 补齐）。
 * 权限申请本身走 PermissionBridge，这里只查不弹。
 *
 * Dart -> 原生：start / stop（松手，等最终结果）/ cancel（上滑取消）
 * 原生 -> Dart 事件（invokeMethod "event"）：
 *   {type: ready|level|partial|final|error, level: 0..1, text, code, message}
 */
class VoiceBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "duanju/voice")
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var listening = false
    private var stopping = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> start(result)
                "stop" -> {
                    stop()
                    result.success(null)
                }
                "cancel" -> {
                    cancel()
                    result.success(null)
                }
                "available" -> result.success(
                    SpeechRecognizer.isRecognitionAvailable(activity),
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun emit(event: Map<String, Any?>) {
        main.post { channel.invokeMethod("event", event) }
    }

    private fun start(result: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            result.error("no_permission", "麦克风权限未授予", null)
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
            result.error("unavailable", "这台设备没有可用的语音识别服务", null)
            return
        }
        // SpeechRecognizer 必须在主线程创建/调用。
        main.post {
            destroyRecognizer()
            val rec = try {
                SpeechRecognizer.createSpeechRecognizer(activity)
            } catch (e: Exception) {
                result.error("unavailable", "语音识别启动失败：${e.message}", null)
                return@post
            }
            recognizer = rec
            stopping = false
            rec.setRecognitionListener(listener)
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                )
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                // 松手由 Dart 调 stop 结束，别让引擎自己早停截断一句话。
                putExtra(
                    RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                    3000L,
                )
                putExtra(
                    RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                    3000L,
                )
                putExtra(
                    RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS,
                    1000L,
                )
            }
            try {
                rec.startListening(intent)
                listening = true
                result.success(null)
            } catch (e: Exception) {
                destroyRecognizer()
                result.error("start_failed", "语音识别启动失败：${e.message}", null)
            }
        }
    }

    private fun stop() {
        main.post {
            val rec = recognizer ?: return@post
            if (!listening) return@post
            stopping = true
            // stopListening 后引擎回 onResults/onError；个别引擎不回，
            // Dart 侧有超时兜底用 partial 文本。
            runCatching { rec.stopListening() }
        }
    }

    private fun cancel() {
        main.post {
            stopping = false
            runCatching { recognizer?.cancel() }
            destroyRecognizer()
        }
    }

    private fun destroyRecognizer() {
        listening = false
        recognizer?.let { runCatching { it.destroy() } }
        recognizer = null
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        main.post { destroyRecognizer() }
    }

    private val listener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {
            emit(mapOf("type" to "ready"))
        }

        override fun onBeginningOfSpeech() {}

        override fun onRmsChanged(rmsdB: Float) {
            // rmsdB 常见范围约 -2..10，归一化给声纹动画。
            val level = ((rmsdB + 2f) / 12f).coerceIn(0f, 1f)
            emit(mapOf("type" to "level", "level" to level.toDouble()))
        }

        override fun onBufferReceived(buffer: ByteArray?) {}

        override fun onEndOfSpeech() {}

        override fun onError(error: Int) {
            val wasStopping = stopping
            destroyRecognizer()
            stopping = false
            // 松手后引擎常以 NO_MATCH/SPEECH_TIMEOUT 收尾，Dart 用
            // partial 兜底，这里仍如实上报由 Dart 决定文案。
            emit(
                mapOf(
                    "type" to "error",
                    "code" to error,
                    "stopping" to wasStopping,
                    "message" to errorMessage(error),
                ),
            )
        }

        override fun onResults(results: Bundle?) {
            val text = results
                ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()
            destroyRecognizer()
            stopping = false
            emit(mapOf("type" to "final", "text" to text))
        }

        override fun onPartialResults(partialResults: Bundle?) {
            val text = partialResults
                ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()
            if (text.isNotEmpty()) {
                emit(mapOf("type" to "partial", "text" to text))
            }
        }

        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private fun errorMessage(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "录音失败，检查麦克风是否被占用"
        SpeechRecognizer.ERROR_CLIENT -> "语音识别被中断"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "麦克风权限未授予"
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "网络不通，语音识别需要联网"
        SpeechRecognizer.ERROR_NO_MATCH -> "没听清，再说一遍"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "语音识别忙，稍后再试"
        SpeechRecognizer.ERROR_SERVER -> "语音识别服务异常"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "没听到声音"
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED,
        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "当前设备不支持中文语音识别"
        else -> "语音识别失败（$error）"
    }
}
