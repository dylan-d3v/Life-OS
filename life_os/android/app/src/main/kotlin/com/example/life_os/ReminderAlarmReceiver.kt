package com.example.life_os

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class ReminderAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val notificationId = intent.getIntExtra("notificationId", 1001)
        val title = intent.getStringExtra("title") ?: "Recordatorio de Life-OS"
        val body = intent.getStringExtra("body") ?: "Tienes un pendiente programado."
        val tone = intent.getStringExtra("tone") ?: "default"

        LifeOsNotificationHelper.showSystemNotification(
            context = context,
            notificationId = notificationId,
            title = title,
            body = body,
            tone = tone
        )
    }
}
