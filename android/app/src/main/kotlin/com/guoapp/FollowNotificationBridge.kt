package com.guoapp

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 追剧更新本地通知：独立渠道「追剧更新」，点击带剧 id 回到 MainActivity，
 * Dart 侧通过 takePendingFollow 取走并打开详情。
 */
class FollowNotificationBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "duanju/notifications")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "showFollowUpdate" -> result.success(
                    show(
                        call.argument<Int>("id") ?: 0,
                        call.argument<String>("title").orEmpty(),
                        call.argument<String>("body").orEmpty(),
                        call.argument<String>("dramaId").orEmpty(),
                    ),
                )
                "scheduleReservations" -> {
                    val raw = call.argument<List<*>>("items").orEmpty()
                    val items = raw.mapNotNull { entry ->
                        val map = entry as? Map<*, *> ?: return@mapNotNull null
                        ReservationReminder(
                            id = (map["id"] as? Number)?.toInt() ?: return@mapNotNull null,
                            title = map["title"] as? String ?: return@mapNotNull null,
                            body = map["body"] as? String ?: "",
                            dramaId = map["dramaId"] as? String ?: "",
                            atMillis = (map["atMillis"] as? Number)?.toLong()
                                ?: return@mapNotNull null,
                        )
                    }
                    scheduleReservations(activity, items)
                    result.success(null)
                }
                "requestNotificationPermission" -> {
                    // 用户刚点了预约：明确想被提醒时再申请一次，
                    // 不受「只申请一次」的启动期限制（系统永久拒绝时
                    // requestPermissions 直接回调、不弹框，无副作用）。
                    if (Build.VERSION.SDK_INT >= 33 &&
                        activity.checkSelfPermission(
                            Manifest.permission.POST_NOTIFICATIONS,
                        ) != PackageManager.PERMISSION_GRANTED
                    ) {
                        activity.requestPermissions(
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            PERMISSION_REQUEST,
                        )
                    }
                    result.success(null)
                }
                "takePendingFollow" -> {
                    val pending = pendingDramaId
                    pendingDramaId = null
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun show(id: Int, title: String, body: String, dramaId: String): Boolean {
        if (title.isBlank()) return false
        if (Build.VERSION.SDK_INT >= 33 &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissionOnce()
            return false
        }
        return showNotification(activity, id, title, body, dramaId)
    }

    /** 通知权限只主动申请一次，被拒后不再反复弹框，提醒改为下次检查静默重试。 */
    private fun requestPermissionOnce() {
        val prefs = activity.getSharedPreferences("follow_notifications", Context.MODE_PRIVATE)
        if (prefs.getBoolean("permission_requested", false)) return
        prefs.edit().putBoolean("permission_requested", true).apply()
        if (Build.VERSION.SDK_INT >= 33) {
            activity.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                PERMISSION_REQUEST,
            )
        }
    }

    companion object {
        private const val CHANNEL_ID = "candy-follow-updates"
        private const val PERMISSION_REQUEST = 7303
        private const val PREFS = "follow_notifications"
        private const val KEY_REMINDERS = "reservation_reminders"
        const val EXTRA_DRAMA_ID = "followDramaId"

        @Volatile
        var pendingDramaId: String? = null

        fun captureIntent(intent: Intent?) {
            val id = intent?.getStringExtra(EXTRA_DRAMA_ID)
            if (!id.isNullOrEmpty()) pendingDramaId = id
        }

        /** 发一条追剧/预约通知；闹钟接收器与应用内检查共用。 */
        fun showNotification(
            context: Context,
            id: Int,
            title: String,
            body: String,
            dramaId: String,
        ): Boolean {
            if (title.isBlank()) return false
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            return try {
                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
                    as? NotificationManager ?: return false
                if (Build.VERSION.SDK_INT >= 26) {
                    manager.createNotificationChannel(
                        NotificationChannel(
                            CHANNEL_ID,
                            "追剧更新",
                            NotificationManager.IMPORTANCE_DEFAULT,
                        ).apply { description = "追的剧更新新集或上线新季时提醒" },
                    )
                }
                val intent = Intent(context, MainActivity::class.java).addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                )
                if (dramaId.isNotEmpty()) intent.putExtra(EXTRA_DRAMA_ID, dramaId)
                val content = PendingIntent.getActivity(
                    context,
                    id,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                val icon = context.applicationInfo.icon
                    .takeIf { it != 0 } ?: android.R.drawable.stat_notify_more
                val notification = NotificationCompat.Builder(context, CHANNEL_ID)
                    .setSmallIcon(icon)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                    .setContentIntent(content)
                    .setAutoCancel(true)
                    .build()
                manager.notify(id, notification)
                true
            } catch (_: Exception) {
                false
            }
        }

        /**
         * 同步预约到日提醒：清单落盘 + AlarmManager 非精确闹钟
         * （不需要精确闹钟权限；到日上午提醒，晚几分钟无所谓）。
         * App 被杀也能触发；开机/升级后由接收器按落盘清单重排。
         */
        fun scheduleReservations(context: Context, items: List<ReservationReminder>) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val previous = readReminders(context)
            val alarm = context.getSystemService(Context.ALARM_SERVICE)
                as? AlarmManager
            for (old in previous) {
                alarm?.cancel(reminderIntent(context, old))
            }
            val future = items.filter { it.atMillis > System.currentTimeMillis() }
            prefs.edit().putString(KEY_REMINDERS, encodeReminders(future)).apply()
            for (item in future) {
                try {
                    // setWindow：窗口内投递即可，避免精确闹钟权限与耗电争议。
                    alarm?.setWindow(
                        AlarmManager.RTC_WAKEUP,
                        item.atMillis,
                        60 * 60 * 1000L,
                        reminderIntent(context, item),
                    )
                } catch (_: Exception) {
                }
            }
        }

        /** 开机/应用升级后按落盘清单重排未到期的提醒。 */
        fun rescheduleStored(context: Context) {
            val stored = readReminders(context)
            if (stored.isNotEmpty()) scheduleReservations(context, stored)
        }

        /** 提醒已触发：从落盘清单移除，避免开机重排时重复提醒。 */
        fun forgetReminder(context: Context, id: Int) {
            val remaining = readReminders(context).filter { it.id != id }
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_REMINDERS, encodeReminders(remaining))
                .apply()
        }

        private fun reminderIntent(
            context: Context,
            item: ReservationReminder,
        ): PendingIntent {
            val intent = Intent(context, ReservationReminderReceiver::class.java)
                .putExtra("id", item.id)
                .putExtra("title", item.title)
                .putExtra("body", item.body)
                .putExtra(EXTRA_DRAMA_ID, item.dramaId)
            return PendingIntent.getBroadcast(
                context,
                item.id,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        private fun encodeReminders(items: List<ReservationReminder>): String {
            val array = JSONArray()
            for (item in items) {
                array.put(
                    JSONObject()
                        .put("id", item.id)
                        .put("title", item.title)
                        .put("body", item.body)
                        .put("dramaId", item.dramaId)
                        .put("atMillis", item.atMillis),
                )
            }
            return array.toString()
        }

        private fun readReminders(context: Context): List<ReservationReminder> {
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_REMINDERS, null) ?: return emptyList()
            return try {
                val array = JSONArray(raw)
                List(array.length()) { index ->
                    val obj = array.getJSONObject(index)
                    ReservationReminder(
                        id = obj.getInt("id"),
                        title = obj.optString("title"),
                        body = obj.optString("body"),
                        dramaId = obj.optString("dramaId"),
                        atMillis = obj.getLong("atMillis"),
                    )
                }
            } catch (_: Exception) {
                emptyList()
            }
        }
    }
}

data class ReservationReminder(
    val id: Int,
    val title: String,
    val body: String,
    val dramaId: String,
    val atMillis: Long,
)

/** 预约到日提醒触发：直接发通知，点击带剧 id 回 App。 */
class ReservationReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra("id", 0)
        FollowNotificationBridge.showNotification(
            context,
            id,
            intent.getStringExtra("title").orEmpty(),
            intent.getStringExtra("body").orEmpty(),
            intent.getStringExtra(FollowNotificationBridge.EXTRA_DRAMA_ID)
                .orEmpty(),
        )
        FollowNotificationBridge.forgetReminder(context, id)
    }
}

/** 开机/升级后重排预约提醒（闹钟不跨重启保留）。 */
class ReservationBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        FollowNotificationBridge.rescheduleStored(context)
    }
}
