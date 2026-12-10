package com.guoapp

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 统一权限桥（通道 duanju/permissions）：麦克风（小智语音）、通知
 * （追剧/下载提醒）、存储（旧系统读写 + 新系统全部文件访问状态）。
 * 启动时批量申请、使用时再次申请都走这里；系统设置里授权后由
 * Dart 侧在回前台时复查并继续原动作。
 * 语音识别走系统 SpeechRecognizer，转文字后交给小智聊天，
 * 不依赖小智云端 Opus 语音通道。
 */
class PermissionBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "duanju/permissions")
    private var pendingResult: MethodChannel.Result? = null
    private var recognizer: SpeechRecognizer? = null
    private var listening = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status())
                "request" -> request(
                    call.argument<List<String>>("names").orEmpty(),
                    result,
                )
                "openAppSettings" -> result.success(openAppSettings())
                "openAllFilesSettings" -> result.success(openAllFilesSettings())
                "speechAvailable" -> result.success(
                    SpeechRecognizer.isRecognitionAvailable(activity),
                )
                "startSpeech" -> startSpeech(
                    call.argument<String>("language") ?: "zh-CN",
                    result,
                )
                "stopSpeech" -> {
                    recognizer?.stopListening()
                    result.success(null)
                }
                "cancelSpeech" -> {
                    cancelSpeech()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun granted(permission: String): Boolean =
        activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun storageGranted(): Boolean = when {
        Build.VERSION.SDK_INT < 29 ->
            granted(Manifest.permission.READ_EXTERNAL_STORAGE) &&
                granted(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        // Android 10：导出走 MediaStore 不需要权限；全部文件访问该版本
        // 系统不支持申请，热加载扫描另有降级提示。
        Build.VERSION.SDK_INT == 29 -> true
        else -> Environment.isExternalStorageManager()
    }

    private fun status(): Map<String, Any> = mapOf(
        "microphone" to granted(Manifest.permission.RECORD_AUDIO),
        "notifications" to (
            Build.VERSION.SDK_INT < 33 ||
                granted(Manifest.permission.POST_NOTIFICATIONS)
            ),
        "storage" to storageGranted(),
        "sdk" to Build.VERSION.SDK_INT,
    )

    /** names: microphone / notifications / storage；已授予或本系统不适用的自动跳过。 */
    private fun request(names: List<String>, result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("permission_pending", "正在申请权限", null)
            return
        }
        val wanted = mutableListOf<String>()
        for (name in names) {
            when (name) {
                "microphone" -> if (!granted(Manifest.permission.RECORD_AUDIO)) {
                    wanted.add(Manifest.permission.RECORD_AUDIO)
                }
                "notifications" -> if (
                    Build.VERSION.SDK_INT >= 33 &&
                    !granted(Manifest.permission.POST_NOTIFICATIONS)
                ) {
                    wanted.add(Manifest.permission.POST_NOTIFICATIONS)
                }
                // 存储：Android 11+ 是全部文件访问（系统设置页），运行时
                // 弹窗申请不了，只回当前状态，由 Dart 引导去设置并复查。
                "storage" -> if (Build.VERSION.SDK_INT < 29) {
                    if (!granted(Manifest.permission.READ_EXTERNAL_STORAGE)) {
                        wanted.add(Manifest.permission.READ_EXTERNAL_STORAGE)
                    }
                    if (!granted(Manifest.permission.WRITE_EXTERNAL_STORAGE)) {
                        wanted.add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                    }
                }
            }
        }
        if (wanted.isEmpty()) {
            result.success(status())
            return
        }
        pendingResult = result
        activity.requestPermissions(wanted.toTypedArray(), REQUEST)
    }

    fun onRequestPermissionsResult() {
        val result = pendingResult ?: return
        pendingResult = null
        result.success(status())
    }

    private fun openAppSettings(): Boolean = runCatching {
        activity.startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${activity.packageName}"),
            ),
        )
        true
    }.getOrDefault(false)

    private fun openAllFilesSettings(): Boolean {
        if (Build.VERSION.SDK_INT < 30) return openAppSettings()
        return runCatching {
            activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:${activity.packageName}"),
                ),
            )
            true
        }.getOrElse {
            // 个别 TV 盒子没有这个设置页，退回应用详情页。
            openAppSettings()
        }
    }

    private fun startSpeech(language: String, result: MethodChannel.Result) {
        if (!granted(Manifest.permission.RECORD_AUDIO)) {
            result.error("microphone_denied", "还没有麦克风权限", null)
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
            result.error("speech_unavailable", "这台设备没有语音识别服务", null)
            return
        }
        cancelSpeech()
        val speech = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer = speech
        speech.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) = emit("ready", "")
            override fun onBeginningOfSpeech() = emit("begin", "")
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() = emit("end", "")
            override fun onError(error: Int) {
                listening = false
                emit("error", "", error)
            }

            override fun onResults(results: Bundle?) {
                listening = false
                emit("final", firstText(results))
            }

            override fun onPartialResults(partialResults: Bundle?) =
                emit("partial", firstText(partialResults))

            override fun onEvent(eventType: Int, params: Bundle?) {}
        })
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, activity.packageName)
        }
        listening = true
        speech.startListening(intent)
        result.success(true)
    }

    private fun firstText(bundle: Bundle?): String =
        bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            ?.firstOrNull().orEmpty()

    private fun emit(type: String, text: String, code: Int = 0) {
        channel.invokeMethod(
            "speechEvent",
            mapOf("type" to type, "text" to text, "code" to code),
        )
    }

    private fun cancelSpeech() {
        if (listening) recognizer?.cancel()
        listening = false
        recognizer?.destroy()
        recognizer = null
    }

    fun dispose() {
        cancelSpeech()
        pendingResult = null
    }

    companion object {
        const val REQUEST = 7304
    }
}
