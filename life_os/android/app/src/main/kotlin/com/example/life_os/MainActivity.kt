package com.example.life_os

import android.Manifest
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.hardware.fingerprint.FingerprintManager
import android.media.MediaPlayer
import android.net.Uri
import java.io.File
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL_NAME = "com.example.life_os/native_system"
        private const val REQ_NOTIFICATIONS = 9101
        private const val REQ_RECORD_AUDIO = 9102

        var activeChannel: MethodChannel? = null
            private set

        private val pendingExternalPrompts = mutableListOf<String>()
        private var pendingOpenKevVoice = false

        fun dispatchExternalKevPrompt(context: Context, prompt: String) {
            val channel = activeChannel
            if (channel != null) {
                Handler(Looper.getMainLooper()).post {
                    channel.invokeMethod("onExternalKevPrompt", mapOf("prompt" to prompt))
                }
            } else {
                pendingExternalPrompts.add(prompt)
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                }
                context.startActivity(launchIntent)
            }
        }

        fun openAppWithKevVoice(context: Context) {
            val channel = activeChannel
            if (channel != null) {
                Handler(Looper.getMainLooper()).post {
                    channel.invokeMethod("onOpenKevVoiceModal", null)
                }
            } else {
                pendingOpenKevVoice = true
            }
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            context.startActivity(launchIntent)
        }

        fun notifyBubbleStateChanged(enabled: Boolean) {
            val channel = activeChannel ?: return
            Handler(Looper.getMainLooper()).post {
                channel.invokeMethod(
                    "onKevSettingsChangedFromNative",
                    mapOf("bubbleEnabled" to enabled)
                )
            }
        }
    }

    private var inAppRecognizer: SpeechRecognizer? = null
    private var previewMediaPlayer: MediaPlayer? = null
    private var inAppManualRecording: Boolean = false
    private var inAppAccumulatedText: String = ""
    private var inAppLatestPartial: String = ""
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        LifeOsNotificationHelper.ensureChannels(this)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        activeChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestSystemPermissions" -> {
                    requestNotificationAndAudioPermissions()
                    result.success(true)
                }
                "showSystemNotification" -> {
                    val id = call.argument<Int>("notificationId") ?: 1001
                    val title = call.argument<String>("title") ?: "Life-OS"
                    val body = call.argument<String>("body") ?: ""
                    val tone = call.argument<String>("tone") ?: "default"
                    LifeOsNotificationHelper.showSystemNotification(this, id, title, body, tone)
                    result.success(true)
                }
                "scheduleSystemReminder" -> {
                    val id = call.argument<Int>("notificationId") ?: 1001
                    val title = call.argument<String>("title") ?: "Life-OS"
                    val body = call.argument<String>("body") ?: ""
                    val scheduledAtMillis = call.argument<Number>("scheduledAtMillis")?.toLong()
                        ?: System.currentTimeMillis()
                    val tone = call.argument<String>("tone") ?: "default"
                    LifeOsNotificationHelper.scheduleAlarm(
                        this,
                        id,
                        title,
                        body,
                        scheduledAtMillis,
                        tone
                    )
                    result.success(true)
                }
                "cancelSystemReminder" -> {
                    val id = call.argument<Int>("notificationId") ?: 1001
                    LifeOsNotificationHelper.cancelAlarm(this, id)
                    result.success(true)
                }
                "cancelAllSystemReminders" -> {
                    LifeOsNotificationHelper.cancelAllAlarms(this)
                    result.success(true)
                }
                "configureKevSystemService" -> {
                    val persistentEnabled = call.argument<Boolean>("persistentEnabled") ?: false
                    val bubbleEnabled = call.argument<Boolean>("bubbleEnabled") ?: false
                    val statusText = call.argument<String>("statusText")
                    if (persistentEnabled || bubbleEnabled) {
                        requestNotificationAndAudioPermissions()
                    }
                    configureKevService(persistentEnabled, bubbleEnabled, statusText)
                    result.success(
                        mapOf(
                            "persistentEnabled" to persistentEnabled,
                            "bubbleEnabled" to (bubbleEnabled && canDrawOverlaysCompat()),
                            "canDrawOverlays" to canDrawOverlaysCompat()
                        )
                    )
                }
                "updateKevExecutionResult" -> {
                    val message = call.argument<String>("message") ?: "Listo"
                    val isError = call.argument<Boolean>("isError") ?: false
                    val serviceIntent = Intent(this, KevForegroundService::class.java).apply {
                        action = KevForegroundService.ACTION_UPDATE_STATUS
                        putExtra("statusText", message)
                        putExtra("isError", isError)
                    }
                    startKevServiceCompat(serviceIntent)
                    result.success(true)
                }
                "canDrawOverlays" -> {
                    result.success(canDrawOverlaysCompat())
                }
                "requestOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                    }
                    result.success(canDrawOverlaysCompat())
                }
                "startInAppVoice" -> {
                    val initialText = call.argument<String>("initialText") ?: ""
                    startInAppContinuousVoice(initialText)
                    result.success(true)
                }
                "stopInAppVoice" -> {
                    val finalText = stopInAppContinuousVoice()
                    result.success(finalText)
                }
                "consumePendingExternalActions" -> {
                    val prompts = ArrayList(pendingExternalPrompts)
                    pendingExternalPrompts.clear()
                    val openVoice = pendingOpenKevVoice
                    pendingOpenKevVoice = false
                    result.success(
                        mapOf(
                            "prompts" to prompts,
                            "openVoice" to openVoice
                        )
                    )
                }
                "getAppDataDirectory" -> {
                    result.success(filesDir.absolutePath)
                }
                "checkBiometricAvailability" -> {
                    result.success(checkAndroidBiometricAvailability())
                }
                "authenticateBiometric" -> {
                    val title = call.argument<String>("title") ?: "Verificar identidad"
                    val reason = call.argument<String>("reason")
                        ?: "Confirma tu huella digital para continuar"
                    authenticateWithAndroidBiometrics(title, reason, result)
                }
                "playWavPreview" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes != null && bytes.isNotEmpty()) {
                        playWavPreviewBytes(bytes)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "stopWavPreview" -> {
                    stopWavPreview()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestNotificationAndAudioPermissions() {
        val permissionsToRequest = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                permissionsToRequest.add(Manifest.permission.RECORD_AUDIO)
            }
            if (permissionsToRequest.isNotEmpty()) {
                requestPermissions(permissionsToRequest.toTypedArray(), REQ_NOTIFICATIONS)
            }
        }
    }

    private fun canDrawOverlaysCompat(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this)
        } else {
            true
        }
    }

    private fun configureKevService(
        persistentEnabled: Boolean,
        bubbleEnabled: Boolean,
        statusText: String?
    ) {
        if (!persistentEnabled && !bubbleEnabled) {
            val stopIntent = Intent(this, KevForegroundService::class.java).apply {
                action = KevForegroundService.ACTION_STOP_ALL
            }
            try {
                startService(stopIntent)
            } catch (_: Exception) {}
            return
        }

        val intent = Intent(this, KevForegroundService::class.java).apply {
            action = KevForegroundService.ACTION_CONFIGURE
            putExtra("persistentEnabled", persistentEnabled)
            putExtra("bubbleEnabled", bubbleEnabled)
            if (!statusText.isNullOrEmpty()) {
                putExtra("statusText", statusText)
            }
        }
        startKevServiceCompat(intent)
    }

    private fun startKevServiceCompat(intent: Intent) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (_: Exception) {
            try {
                startService(intent)
            } catch (_: Exception) {}
        }
    }

    // =========================================================================
    // GRABACIÓN DE VOZ CONTINUA DENTRO DE LA APP (KevCommandBarDialog)
    // =========================================================================

    private fun startInAppContinuousVoice(initialText: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_RECORD_AUDIO)
            return
        }

        inAppManualRecording = true
        inAppAccumulatedText = initialText.trim()
        inAppLatestPartial = ""
        activeChannel?.invokeMethod("onVoiceRecordingStateChanged", mapOf("isRecording" to true))
        startInAppListeningCycle()
    }

    private fun startInAppListeningCycle() {
        try {
            inAppRecognizer?.destroy()
        } catch (_: Exception) {}

        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            inAppManualRecording = false
            activeChannel?.invokeMethod(
                "onVoiceRecordingStateChanged",
                mapOf("isRecording" to false, "error" to "Reconocimiento de voz no disponible")
            )
            return
        }

        val recognizer = SpeechRecognizer.createSpeechRecognizer(this)
        inAppRecognizer = recognizer

        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}

            override fun onPartialResults(partialResults: Bundle?) {
                if (!inAppManualRecording) return
                val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val partial = matches?.firstOrNull()?.trim() ?: ""
                if (partial.isNotEmpty()) {
                    inAppLatestPartial = partial
                    val combined = combineStrings(inAppAccumulatedText, partial)
                    activeChannel?.invokeMethod(
                        "onVoiceTextUpdated",
                        mapOf("text" to combined, "isFinalSegment" to false)
                    )
                }
            }

            override fun onResults(results: Bundle?) {
                val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val segment = matches?.firstOrNull()?.trim() ?: inAppLatestPartial
                if (segment.isNotEmpty()) {
                    inAppAccumulatedText = combineStrings(inAppAccumulatedText, segment)
                    inAppLatestPartial = ""
                    activeChannel?.invokeMethod(
                        "onVoiceTextUpdated",
                        mapOf("text" to inAppAccumulatedText, "isFinalSegment" to true)
                    )
                }
                if (inAppManualRecording) {
                    mainHandler.postDelayed({
                        if (inAppManualRecording) {
                            startInAppListeningCycle()
                        }
                    }, 120)
                }
            }

            override fun onError(error: Int) {
                if (!inAppManualRecording) return
                if (inAppLatestPartial.isNotEmpty()) {
                    inAppAccumulatedText = combineStrings(inAppAccumulatedText, inAppLatestPartial)
                    inAppLatestPartial = ""
                    activeChannel?.invokeMethod(
                        "onVoiceTextUpdated",
                        mapOf("text" to inAppAccumulatedText, "isFinalSegment" to true)
                    )
                }
                mainHandler.postDelayed({
                    if (inAppManualRecording) {
                        startInAppListeningCycle()
                    }
                }, 200)
            }

            override fun onEvent(eventType: Int, params: Bundle?) {}
        })

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }

        try {
            recognizer.startListening(intent)
        } catch (_: Exception) {
            inAppManualRecording = false
            activeChannel?.invokeMethod("onVoiceRecordingStateChanged", mapOf("isRecording" to false))
        }
    }

    private fun stopInAppContinuousVoice(): String {
        inAppManualRecording = false
        if (inAppLatestPartial.isNotEmpty()) {
            inAppAccumulatedText = combineStrings(inAppAccumulatedText, inAppLatestPartial)
            inAppLatestPartial = ""
        }
        try {
            inAppRecognizer?.stopListening()
            inAppRecognizer?.cancel()
            inAppRecognizer?.destroy()
        } catch (_: Exception) {}
        inAppRecognizer = null
        activeChannel?.invokeMethod(
            "onVoiceRecordingStateChanged",
            mapOf("isRecording" to false, "text" to inAppAccumulatedText)
        )
        return inAppAccumulatedText
    }

    private fun combineStrings(base: String, addition: String): String {
        val b = base.trim()
        val a = addition.trim()
        if (b.isEmpty()) return a
        if (a.isEmpty()) return b
        return "$b $a"
    }

    // =========================================================================
    // AUTENTICACIÓN BIOMÉTRICA NATIVA ANDROID (HUELLA DIGITAL / BIOMETRÍA)
    // =========================================================================

    private fun checkAndroidBiometricAvailability(): Map<String, Any> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bm = getSystemService(BiometricManager::class.java)
                val code = bm?.canAuthenticate(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.BIOMETRIC_WEAK
                ) ?: BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE
                val status = when (code) {
                    BiometricManager.BIOMETRIC_SUCCESS -> "available"
                    -1 -> { // BIOMETRIC_STATUS_UNKNOWN en algunos OEMs
                        val hasFp = packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
                        if (hasFp) "available" else "unavailable"
                    }
                    BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "not_enrolled"
                    BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "no_hardware"
                    else -> "unavailable"
                }
                mapOf(
                    "available" to (status == "available"),
                    "status" to status,
                    "label" to "Huella Digital"
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val bm = getSystemService(BiometricManager::class.java)
                @Suppress("DEPRECATION")
                val code = bm?.canAuthenticate() ?: BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE
                val status = when (code) {
                    BiometricManager.BIOMETRIC_SUCCESS -> "available"
                    -1 -> { // BIOMETRIC_STATUS_UNKNOWN en algunos OEMs
                        val hasFp = packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
                        if (hasFp) "available" else "unavailable"
                    }
                    BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "not_enrolled"
                    BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "no_hardware"
                    else -> "unavailable"
                }
                mapOf(
                    "available" to (status == "available"),
                    "status" to status,
                    "label" to "Huella Digital"
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                @Suppress("DEPRECATION")
                val fm = getSystemService(Context.FINGERPRINT_SERVICE) as? FingerprintManager
                @Suppress("DEPRECATION")
                val hasHw = fm?.isHardwareDetected == true
                @Suppress("DEPRECATION")
                val enrolled = fm?.hasEnrolledFingerprints() == true
                val status = when {
                    hasHw && enrolled -> "available"
                    hasHw && !enrolled -> "not_enrolled"
                    else -> "no_hardware"
                }
                mapOf(
                    "available" to (hasHw && enrolled),
                    "status" to status,
                    "label" to "Huella Digital"
                )
            } else {
                mapOf("available" to false, "status" to "no_hardware", "label" to "Huella Digital")
            }
        } catch (e: Exception) {
            mapOf(
                "available" to false,
                "status" to "unavailable",
                "label" to "Huella Digital",
                "error" to (e.message ?: "Error al consultar sensor biométrico")
            )
        }
    }

    private fun authenticateWithAndroidBiometrics(
        title: String,
        reason: String,
        result: MethodChannel.Result
    ) {
        val completed = AtomicBoolean(false)
        fun finishOnce(authenticated: Boolean, errorMsg: String? = null) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.post {
                    result.success(
                        mapOf(
                            "authenticated" to authenticated,
                            "error" to errorMsg
                        )
                    )
                }
            }
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            if (km?.isKeyguardSecure == true) {
                finishOnce(false, "Se requiere Android 9+ para BiometricPrompt nativo.")
            } else {
                finishOnce(false, "El dispositivo no tiene bloqueo biométrico configurado.")
            }
            return
        }

        try {
            val builder = BiometricPrompt.Builder(this)
                .setTitle(title)
                .setDescription(reason)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.BIOMETRIC_WEAK
                )
            }

            builder.setNegativeButton("Cancelar", mainExecutor) { _, _ ->
                finishOnce(false, "Cancelado por el usuario")
            }

            val prompt = builder.build()
            val cancellationSignal = CancellationSignal()

            prompt.authenticate(
                cancellationSignal,
                mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(
                        authResult: BiometricPrompt.AuthenticationResult?
                    ) {
                        finishOnce(true, null)
                    }

                    override fun onAuthenticationError(
                        errorCode: Int,
                        errString: CharSequence?
                    ) {
                        finishOnce(false, errString?.toString() ?: "Autenticación cancelada")
                    }

                    override fun onAuthenticationFailed() {
                        // Permite reintentar en el propio diálogo nativo de Android
                    }
                }
            )
        } catch (e: Exception) {
            finishOnce(false, e.message ?: "No se pudo iniciar el lector de huella")
        }
    }

    private fun playWavPreviewBytes(wavBytes: ByteArray) {
        stopWavPreview()
        try {
            val tmpFile = File(cacheDir, "life_os_kev_preview.wav")
            tmpFile.writeBytes(wavBytes)
            val player = MediaPlayer().apply {
                setDataSource(tmpFile.absolutePath)
                setOnCompletionListener { mp ->
                    try {
                        mp.release()
                    } catch (_: Exception) {}
                    if (previewMediaPlayer === mp) {
                        previewMediaPlayer = null
                    }
                }
                prepare()
                start()
            }
            previewMediaPlayer = player
        } catch (_: Exception) {
            stopWavPreview()
        }
    }

    private fun stopWavPreview() {
        try {
            previewMediaPlayer?.stop()
        } catch (_: Exception) {}
        try {
            previewMediaPlayer?.release()
        } catch (_: Exception) {}
        previewMediaPlayer = null
    }

    override fun onDestroy() {
        stopWavPreview()
        stopInAppContinuousVoice()
        if (activeChannel != null) {
            activeChannel = null
        }
        super.onDestroy()
    }
}
