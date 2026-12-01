package com.example.life_os

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build

object LifeOsNotificationHelper {
    const val REMINDER_CHANNEL_HIGH = "life_os_reminders_high"
    const val REMINDER_CHANNEL_ALARM = "life_os_reminders_alarm"
    const val REMINDER_CHANNEL_SILENT = "life_os_reminders_silent"
    const val KEV_PERSISTENT_CHANNEL = "life_os_kev_persistent"
    const val KEV_PERSISTENT_NOTIFICATION_ID = 777001
    private const val PREFS_ALARMS = "life_os_scheduled_alarms_prefs"
    private const val KEY_ALARM_IDS = "scheduled_alarm_ids"

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val highChannel = NotificationChannel(
            REMINDER_CHANNEL_HIGH,
            "Recordatorios y Alertas de Life-OS",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Notificaciones del sistema para tareas, eventos y resumen diario"
            enableVibration(true)
            setShowBadge(true)
        }

        val alarmSoundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val alarmAudioAttrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

        val alarmChannel = NotificationChannel(
            REMINDER_CHANNEL_ALARM,
            "Alarmas de Tareas y Horario Diario",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Alarmas sonoras de alta prioridad para tareas y horario diario"
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 600, 300, 600, 300, 800)
            setSound(alarmSoundUri, alarmAudioAttrs)
            setBypassDnd(true)
            setShowBadge(true)
        }

        val silentChannel = NotificationChannel(
            REMINDER_CHANNEL_SILENT,
            "Recordatorios Silenciosos de Life-OS",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Alertas visuales sin sonido"
            enableVibration(false)
            setSound(null, null)
        }

        val kevChannel = NotificationChannel(
            KEV_PERSISTENT_CHANNEL,
            "Asistente Kev — Acceso Rápido Permanente",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Mantiene a Kev disponible en la barra de notificaciones y botón flotante"
            enableVibration(false)
            setSound(null, null)
            setShowBadge(false)
        }

        manager.createNotificationChannel(highChannel)
        manager.createNotificationChannel(alarmChannel)
        manager.createNotificationChannel(silentChannel)
        manager.createNotificationChannel(kevChannel)
    }

    fun showSystemNotification(
        context: Context,
        notificationId: Int,
        title: String,
        body: String,
        tone: String
    ) {
        ensureChannels(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val launchIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(
            context,
            notificationId,
            launchIntent,
            pendingFlags
        )

        val channelId = when (tone) {
            "silent" -> REMINDER_CHANNEL_SILENT
            "alarm" -> REMINDER_CHANNEL_ALARM
            else -> REMINDER_CHANNEL_HIGH
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }

        val appIcon = if (context.applicationInfo.icon != 0) {
            context.applicationInfo.icon
        } else {
            android.R.drawable.ic_popup_reminder
        }

        builder
            .setSmallIcon(appIcon)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setContentIntent(contentIntent)
            .setAutoCancel(true)

        if (tone == "alarm" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            builder.setCategory(Notification.CATEGORY_ALARM)
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            if (tone != "silent") {
                builder.setDefaults(Notification.DEFAULT_ALL)
                builder.setPriority(Notification.PRIORITY_HIGH)
            } else {
                builder.setPriority(Notification.PRIORITY_LOW)
            }
        }

        manager.notify(notificationId, builder.build())
    }

    fun scheduleAlarm(
        context: Context,
        notificationId: Int,
        title: String,
        body: String,
        triggerAtMillis: Long,
        tone: String
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = Intent(context, ReminderAlarmReceiver::class.java).apply {
            putExtra("notificationId", notificationId)
            putExtra("title", title)
            putExtra("body", body)
            putExtra("tone", tone)
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getBroadcast(context, notificationId, intent, flags)

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (alarmManager.canScheduleExactAlarms()) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                } else {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerAtMillis,
                        pendingIntent
                    )
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
            } else {
                alarmManager.setExact(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
            }
            saveScheduledAlarmId(context, notificationId)
        } catch (_: SecurityException) {
            // Fallback seguro si el sistema restringe alarmas exactas
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
            } else {
                alarmManager.set(AlarmManager.RTC_WAKEUP, triggerAtMillis, pendingIntent)
            }
            saveScheduledAlarmId(context, notificationId)
        }
    }

    fun cancelAlarm(context: Context, notificationId: Int) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = Intent(context, ReminderAlarmReceiver::class.java)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getBroadcast(context, notificationId, intent, flags)
        alarmManager.cancel(pendingIntent)

        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(notificationId)
        removeScheduledAlarmId(context, notificationId)
    }

    fun cancelAllAlarms(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_ALARMS, Context.MODE_PRIVATE)
        val ids = prefs.getStringSet(KEY_ALARM_IDS, emptySet())?.toSet() ?: emptySet()
        for (idStr in ids) {
            val id = idStr.toIntOrNull()
            if (id != null) {
                cancelAlarm(context, id)
            }
        }
        prefs.edit().remove(KEY_ALARM_IDS).apply()
    }

    private fun saveScheduledAlarmId(context: Context, id: Int) {
        val prefs = context.getSharedPreferences(PREFS_ALARMS, Context.MODE_PRIVATE)
        val current = prefs.getStringSet(KEY_ALARM_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        current.add(id.toString())
        prefs.edit().putStringSet(KEY_ALARM_IDS, current).apply()
    }

    private fun removeScheduledAlarmId(context: Context, id: Int) {
        val prefs = context.getSharedPreferences(PREFS_ALARMS, Context.MODE_PRIVATE)
        val current = prefs.getStringSet(KEY_ALARM_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        current.remove(id.toString())
        prefs.edit().putStringSet(KEY_ALARM_IDS, current).apply()
    }
}
