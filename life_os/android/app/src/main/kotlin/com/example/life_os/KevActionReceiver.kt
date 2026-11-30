package com.example.life_os

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

class KevActionReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_INLINE_PROMPT = "com.example.life_os.ACTION_INLINE_PROMPT"
        const val ACTION_VOICE_FROM_NOTIF = "com.example.life_os.ACTION_VOICE_FROM_NOTIF"
        const val ACTION_TOGGLE_BUBBLE = "com.example.life_os.ACTION_TOGGLE_BUBBLE"
        const val KEY_REMOTE_INPUT_TEXT = "kev_inline_prompt_text"
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_INLINE_PROMPT -> {
                val results = RemoteInput.getResultsFromIntent(intent)
                val prompt = results?.getCharSequence(KEY_REMOTE_INPUT_TEXT)?.toString()?.trim()
                if (!prompt.isNullOrEmpty()) {
                    // Actualizar la notificación permanente para confirmar recepción y limpiar el spinner de RemoteInput
                    val serviceIntent = Intent(context, KevForegroundService::class.java).apply {
                        action = KevForegroundService.ACTION_UPDATE_STATUS
                        putExtra("statusText", "⏳ Procesando: \"$prompt\"...")
                    }
                    startKevServiceCompat(context, serviceIntent)

                    // Enviar el prompt a Flutter (KevCommandBarController)
                    MainActivity.dispatchExternalKevPrompt(context, prompt)
                }
            }
            ACTION_VOICE_FROM_NOTIF -> {
                val serviceIntent = Intent(context, KevForegroundService::class.java).apply {
                    action = KevForegroundService.ACTION_OPEN_VOICE_PANEL
                }
                startKevServiceCompat(context, serviceIntent)
            }
            ACTION_TOGGLE_BUBBLE -> {
                val serviceIntent = Intent(context, KevForegroundService::class.java).apply {
                    action = KevForegroundService.ACTION_TOGGLE_FLOATING_BUBBLE
                }
                startKevServiceCompat(context, serviceIntent)
            }
        }
    }

    private fun startKevServiceCompat(context: Context, intent: Intent) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        } catch (_: Exception) {
            try {
                context.startService(intent)
            } catch (_: Exception) {}
        }
    }
}
