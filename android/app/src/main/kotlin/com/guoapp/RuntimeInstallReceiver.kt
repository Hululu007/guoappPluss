package com.guoapp

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller

/**
 * 运行时模块 PackageInstaller 安装结果接收器。
 * STATUS_PENDING_USER_ACTION 时拉起系统确认界面（电视盒子也要点确认）；
 * 其余状态转交 RuntimeModuleManager 的回调，最终通知 Dart 刷新状态。
 */
class RuntimeInstallReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE,
        )
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            @Suppress("DEPRECATION")
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (confirm != null) {
                confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                runCatching { context.startActivity(confirm) }
            }
            return
        }
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        RuntimeModuleManager.onInstallResult(
            status == PackageInstaller.STATUS_SUCCESS,
            message ?: "",
        )
    }
}
