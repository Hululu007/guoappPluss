package com.guoapp

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Environment
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 统一权限桥（通道 duanju/permissions）：通知（追剧/下载提醒）、
 * 存储（旧系统读写 + 新系统全部文件访问状态）。
 * 启动时批量申请走这里；全部文件访问的系统设置引导在模块
 * 热加载那边（UpdaterBridge），不在这里重复。
 */
class PermissionBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "duanju/permissions")
    private var pendingResult: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status())
                "request" -> request(
                    call.argument<List<String>>("names").orEmpty(),
                    result,
                )
                "openAppSettings" -> {
                    openAppSettings()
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
        "notifications" to (
            Build.VERSION.SDK_INT < 33 ||
                granted(Manifest.permission.POST_NOTIFICATIONS)
            ),
        "storage" to storageGranted(),
        "microphone" to granted(Manifest.permission.RECORD_AUDIO),
        // 问过且不再弹框 = 永久拒绝，只能去系统设置开。
        "microphonePermanent" to (
            !granted(Manifest.permission.RECORD_AUDIO) &&
                activity.getSharedPreferences("permissions", android.content.Context.MODE_PRIVATE)
                    .getBoolean("asked-microphone", false) &&
                !activity.shouldShowRequestPermissionRationale(
                    Manifest.permission.RECORD_AUDIO,
                )
            ),
        "sdk" to Build.VERSION.SDK_INT,
    )

    /** names: notifications / storage；已授予或本系统不适用的自动跳过。 */
    private fun request(names: List<String>, result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("permission_pending", "正在申请权限", null)
            return
        }
        val wanted = mutableListOf<String>()
        for (name in names) {
            when (name) {
                "notifications" -> if (
                    Build.VERSION.SDK_INT >= 33 &&
                    !granted(Manifest.permission.POST_NOTIFICATIONS)
                ) {
                    wanted.add(Manifest.permission.POST_NOTIFICATIONS)
                }
                "microphone" -> if (!granted(Manifest.permission.RECORD_AUDIO)) {
                    activity.getSharedPreferences(
                        "permissions",
                        android.content.Context.MODE_PRIVATE,
                    ).edit().putBoolean("asked-microphone", true).apply()
                    wanted.add(Manifest.permission.RECORD_AUDIO)
                }
                // 存储：Android 11+ 是全部文件访问（系统设置页），运行时
                // 弹窗申请不了，只回当前状态，由模块页引导去设置并复查。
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

    private fun openAppSettings() {
        runCatching {
            activity.startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", activity.packageName, null),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }

    fun onRequestPermissionsResult() {
        val result = pendingResult ?: return
        pendingResult = null
        result.success(status())
    }

    fun dispose() {
        pendingResult = null
    }

    companion object {
        const val REQUEST = 7304
    }
}
