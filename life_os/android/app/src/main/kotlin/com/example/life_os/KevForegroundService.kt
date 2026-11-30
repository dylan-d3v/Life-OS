package com.example.life_os

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.util.Locale
import kotlin.math.abs

class KevForegroundService : Service() {
    companion object {
        const val ACTION_CONFIGURE = "com.example.life_os.KEV_CONFIGURE"
        const val ACTION_UPDATE_STATUS = "com.example.life_os.KEV_UPDATE_STATUS"
        const val ACTION_OPEN_VOICE_PANEL = "com.example.life_os.KEV_OPEN_VOICE_PANEL"
        const val ACTION_TOGGLE_FLOATING_BUBBLE = "com.example.life_os.KEV_TOGGLE_FLOATING_BUBBLE"
        const val ACTION_STOP_ALL = "com.example.life_os.KEV_STOP_ALL"

        var isPersistentNotificationEnabled: Boolean = false
            private set
        var isFloatingBubbleEnabled: Boolean = false
            private set
        var currentStatusText: String = "Listo para órdenes de voz o texto (E2EE)"
            private set
    }

    private var windowManager: WindowManager? = null
    private var rootOverlayView: FrameLayout? = null
    private var collapsedPillView: TextView? = null
    private var expandedCardView: LinearLayout? = null
    private var overlayParams: WindowManager.LayoutParams? = null
    private var statusTextView: TextView? = null
    private var promptEditText: EditText? = null
    private var micToggleButton: TextView? = null
    private var sendArrowButton: TextView? = null

    private var speechRecognizer: SpeechRecognizer? = null
    private var isManualRecording: Boolean = false
    private var accumulatedTextBeforeUtterance: String = ""
    private var latestPartialText: String = ""
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        LifeOsNotificationHelper.ensureChannels(this)
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_CONFIGURE -> {
                isPersistentNotificationEnabled =
                    intent.getBooleanExtra("persistentEnabled", isPersistentNotificationEnabled)
                val requestedBubble =
                    intent.getBooleanExtra("bubbleEnabled", isFloatingBubbleEnabled)
                intent.getStringExtra("statusText")?.let {
                    currentStatusText = it
                }
                applyBubbleState(requestedBubble)
                syncServiceLifecycle()
            }
            ACTION_UPDATE_STATUS -> {
                val newStatus = intent.getStringExtra("statusText")
                val isError = intent.getBooleanExtra("isError", false)
                if (!newStatus.isNullOrEmpty()) {
                    currentStatusText = newStatus
                    updateOverlayStatus(
                        newStatus,
                        if (isError) Color.parseColor("#F87171") else Color.parseColor("#34D399")
                    )
                }
                if (isPersistentNotificationEnabled || isFloatingBubbleEnabled) {
                    updateForegroundNotification()
                }
            }
            ACTION_OPEN_VOICE_PANEL -> {
                if (canDrawOverlaysCompat()) {
                    applyBubbleState(true)
                    MainActivity.notifyBubbleStateChanged(true)
                    expandOverlay(autoStartVoice = true)
                    updateForegroundNotification()
                } else {
                    // Si aún no tiene permiso de overlay, abre la app directamente en el diálogo de Kev con voz activa
                    MainActivity.openAppWithKevVoice(this)
                }
            }
            ACTION_TOGGLE_FLOATING_BUBBLE -> {
                if (!isFloatingBubbleEnabled) {
                    if (canDrawOverlaysCompat()) {
                        applyBubbleState(true)
                        MainActivity.notifyBubbleStateChanged(true)
                    } else {
                        currentStatusText = "Concede el permiso 'Mostrar sobre otras apps' para activar el botón flotante"
                        requestOverlayPermissionActivity()
                    }
                } else {
                    applyBubbleState(false)
                    MainActivity.notifyBubbleStateChanged(false)
                }
                syncServiceLifecycle()
            }
            ACTION_STOP_ALL -> {
                isPersistentNotificationEnabled = false
                applyBubbleState(false)
                stopContinuousVoice()
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            else -> {
                syncServiceLifecycle()
            }
        }
        return START_STICKY
    }

    private fun syncServiceLifecycle() {
        if (!isPersistentNotificationEnabled && !isFloatingBubbleEnabled) {
            removeOverlayView()
            stopContinuousVoice()
            stopForegroundCompat()
            stopSelf()
            return
        }
        startOrUpdateForeground()
    }

    private fun startOrUpdateForeground() {
        val notification = buildPersistentNotification()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    LifeOsNotificationHelper.KEV_PERSISTENT_NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(
                    LifeOsNotificationHelper.KEV_PERSISTENT_NOTIFICATION_ID,
                    notification
                )
            }
        } catch (_: Exception) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(LifeOsNotificationHelper.KEV_PERSISTENT_NOTIFICATION_ID, notification)
        }
    }

    private fun updateForegroundNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(
            LifeOsNotificationHelper.KEV_PERSISTENT_NOTIFICATION_ID,
            buildPersistentNotification()
        )
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {}
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(LifeOsNotificationHelper.KEV_PERSISTENT_NOTIFICATION_ID)
    }

    private fun buildPersistentNotification(): Notification {
        LifeOsNotificationHelper.ensureChannels(this)

        val immutableFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        // Mutable flag necesario para RemoteInput en Android 12+ (API 31+)
        val mutableFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }

        // Intent al tocar el cuerpo de la notificación: abrir Life-OS
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(this, 700, openAppIntent, immutableFlag)

        // Acción 1: 🎙️ Hablar
        val voiceIntent = Intent(this, KevActionReceiver::class.java).apply {
            action = KevActionReceiver.ACTION_VOICE_FROM_NOTIF
        }
        val voicePendingIntent = PendingIntent.getBroadcast(this, 701, voiceIntent, immutableFlag)
        val voiceAction = Notification.Action.Builder(
            android.R.drawable.ic_btn_speak_now,
            "🎙️ Hablar",
            voicePendingIntent
        ).build()

        // Acción 2: ⌨️ Escribir (con RemoteInput nativo tipo WhatsApp)
        val inlineIntent = Intent(this, KevActionReceiver::class.java).apply {
            action = KevActionReceiver.ACTION_INLINE_PROMPT
        }
        val inlinePendingIntent = PendingIntent.getBroadcast(this, 702, inlineIntent, mutableFlag)
        val remoteInput = RemoteInput.Builder(KevActionReceiver.KEY_REMOTE_INPUT_TEXT)
            .setLabel("Escribe una orden para Kev...")
            .build()
        val writeAction = Notification.Action.Builder(
            android.R.drawable.ic_menu_send,
            "⌨️ Escribir",
            inlinePendingIntent
        ).addRemoteInput(remoteInput).build()

        // Acción 3: 🫧 Botón Flotante (Activar / Ocultar)
        val bubbleIntent = Intent(this, KevActionReceiver::class.java).apply {
            action = KevActionReceiver.ACTION_TOGGLE_BUBBLE
        }
        val bubblePendingIntent = PendingIntent.getBroadcast(this, 703, bubbleIntent, immutableFlag)
        val bubbleLabel = if (isFloatingBubbleEnabled) "🫧 Ocultar Flotante" else "🫧 Botón Flotante"
        val bubbleAction = Notification.Action.Builder(
            android.R.drawable.ic_menu_view,
            bubbleLabel,
            bubblePendingIntent
        ).build()

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, LifeOsNotificationHelper.KEV_PERSISTENT_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val appIcon = if (applicationInfo.icon != 0) {
            applicationInfo.icon
        } else {
            android.R.drawable.ic_btn_speak_now
        }

        builder
            .setSmallIcon(appIcon)
            .setContentTitle("✨ Kev AI — Life-OS Activo")
            .setContentText(currentStatusText)
            .setStyle(Notification.BigTextStyle().bigText(currentStatusText))
            .setContentIntent(contentPendingIntent)
            .setOngoing(true)
            .addAction(voiceAction)
            .addAction(writeAction)
            .addAction(bubbleAction)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }

        return builder.build()
    }

    // =========================================================================
    // BOTÓN FLOTANTE LATERAL Y PANEL DE VOZ/TEXTO ESTILO CHAT LLM
    // =========================================================================

    private fun canDrawOverlaysCompat(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this)
        } else {
            true
        }
    }

    private fun requestOverlayPermissionActivity() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val intent = Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")
                ).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
            } catch (_: Exception) {}
        }
    }

    private fun applyBubbleState(enabled: Boolean) {
        if (enabled && canDrawOverlaysCompat()) {
            isFloatingBubbleEnabled = true
            ensureOverlayCreated()
        } else {
            isFloatingBubbleEnabled = false
            removeOverlayView()
        }
    }

    private fun dp(value: Int): Int {
        return TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()
    }

    private fun ensureOverlayCreated() {
        if (rootOverlayView != null) return

        val layoutType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        // Por defecto inicia contraído (no roba foco de teclado de otras apps)
        overlayParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            layoutType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            val screenWidth = resources.displayMetrics.widthPixels
            val screenHeight = resources.displayMetrics.heightPixels
            x = screenWidth - dp(60)
            y = (screenHeight * 0.35).toInt()
        }

        val container = FrameLayout(this)

        // 1. Píldora contraída (Estilo Grabadora de Pantalla Android)
        val pillBg = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.parseColor("#E60F172A"))
            setStroke(dp(2), Color.parseColor("#6366F1"))
        }

        val pill = TextView(this).apply {
            text = "✨"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = pillBg
            layoutParams = FrameLayout.LayoutParams(dp(48), dp(48))
            elevation = dp(8).toFloat()
        }

        setupPillDragAndTap(pill)

        // 2. Tarjeta expandida (Barra estilo Chat LLM con Texto en vivo + [🎙️/⏹️] + [➤])
        val cardBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(18).toFloat()
            setColor(Color.parseColor("#F50F172A"))
            setStroke(dp(2), Color.parseColor("#6366F1"))
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            setPadding(dp(12), dp(10), dp(12), dp(10))
            layoutParams = FrameLayout.LayoutParams(dp(330), FrameLayout.LayoutParams.WRAP_CONTENT)
            visibility = View.GONE
            elevation = dp(12).toFloat()
        }

        // Cabecera de la tarjeta flotante: Título + Minimizar + Ocultar
        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val titleView = TextView(this).apply {
            text = "✨ Kev AI — Acceso Rápido"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTypeface(typeface, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val minimizeBtn = TextView(this).apply {
            text = " — "
            setTextColor(Color.parseColor("#94A3B8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(8), dp(2), dp(8), dp(2))
            setOnClickListener { collapseOverlay() }
        }

        val hideBtn = TextView(this).apply {
            text = " ✕ "
            setTextColor(Color.parseColor("#F87171"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(6), dp(2), dp(4), dp(2))
            setOnClickListener {
                applyBubbleState(false)
                MainActivity.notifyBubbleStateChanged(false)
                updateForegroundNotification()
            }
        }

        headerRow.addView(titleView)
        headerRow.addView(minimizeBtn)
        headerRow.addView(hideBtn)

        // Subtítulo de estado en vivo
        val statusView = TextView(this).apply {
            text = "Pulsa 🎙️ para dictar o escribe tu orden:"
            setTextColor(Color.parseColor("#38BDF8"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setPadding(0, dp(4), 0, dp(6))
        }
        statusTextView = statusView

        // Fila estilo Chat LLM: [ EditText en vivo ]  [ 🎙️ / ⏹️ ]  [ ➤ ]
        val inputRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val inputBg = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(12).toFloat()
            setColor(Color.parseColor("#1E293B"))
            setStroke(dp(1), Color.parseColor("#334155"))
        }

        val editText = EditText(this).apply {
            hint = "Habla o escribe a Kev..."
            setHintTextColor(Color.parseColor("#64748B"))
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            background = inputBg
            setPadding(dp(10), dp(8), dp(10), dp(8))
            maxLines = 3
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        promptEditText = editText

        // Botón Micrófono / Stop ([ 🎙️ / ⏹️ ])
        val micBtn = TextView(this).apply {
            text = "🎙️"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#1E293B"))
                setStroke(dp(1), Color.parseColor("#38BDF8"))
            }
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40)).apply {
                marginStart = dp(6)
            }
            setOnClickListener {
                if (isManualRecording) {
                    // El usuario hizo clic en el mismo botón para detener la grabación y conservar el texto
                    stopContinuousVoice()
                } else {
                    startContinuousVoice()
                }
            }
        }
        micToggleButton = micBtn

        // Botón Flecha de Envío a la derecha ([ ➤ ])
        val sendBtn = TextView(this).apply {
            text = "➤"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            setTypeface(typeface, Typeface.BOLD)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#6366F1"))
            }
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40)).apply {
                marginStart = dp(6)
            }
            setOnClickListener {
                submitOverlayPromptImmediately()
            }
        }
        sendArrowButton = sendBtn

        inputRow.addView(editText)
        inputRow.addView(micBtn)
        inputRow.addView(sendBtn)

        card.addView(headerRow)
        card.addView(statusView)
        card.addView(inputRow)

        container.addView(pill)
        container.addView(card)

        rootOverlayView = container
        collapsedPillView = pill
        expandedCardView = card

        try {
            windowManager?.addView(container, overlayParams)
        } catch (_: Exception) {
            rootOverlayView = null
        }
    }

    private fun setupPillDragAndTap(pill: View) {
        var initialX = 0
        var initialY = 0
        var initialTouchX = 0f
        var initialTouchY = 0f
        var isDragging = false

        pill.setOnTouchListener { _, event ->
            val params = overlayParams ?: return@setOnTouchListener false
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialX = params.x
                    initialY = params.y
                    initialTouchX = event.rawX
                    initialTouchY = event.rawY
                    isDragging = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - initialTouchX).toInt()
                    val dy = (event.rawY - initialTouchY).toInt()
                    if (abs(dx) > dp(6) || abs(dy) > dp(6)) {
                        isDragging = true
                    }
                    params.x = initialX + dx
                    params.y = initialY + dy
                    try {
                        windowManager?.updateViewLayout(rootOverlayView, params)
                    } catch (_: Exception) {}
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!isDragging) {
                        expandOverlay(autoStartVoice = false)
                    } else {
                        // Acoplar suavemente al borde izquierdo o derecho más cercano (estilo grabadora Android)
                        val screenWidth = resources.displayMetrics.widthPixels
                        params.x = if (params.x + dp(24) < screenWidth / 2) {
                            dp(8)
                        } else {
                            screenWidth - dp(56)
                        }
                        try {
                            windowManager?.updateViewLayout(rootOverlayView, params)
                        } catch (_: Exception) {}
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun expandOverlay(autoStartVoice: Boolean) {
        ensureOverlayCreated()
        val params = overlayParams ?: return
        collapsedPillView?.visibility = View.GONE
        expandedCardView?.visibility = View.VISIBLE

        // Permitir foco para que el usuario pueda usar el teclado si toca el EditText
        params.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        val screenWidth = resources.displayMetrics.widthPixels
        params.x = ((screenWidth - dp(330)) / 2).coerceAtLeast(dp(8))
        try {
            windowManager?.updateViewLayout(rootOverlayView, params)
        } catch (_: Exception) {}

        if (autoStartVoice && !isManualRecording) {
            startContinuousVoice()
        }
    }

    private fun collapseOverlay() {
        if (isManualRecording) {
            stopContinuousVoice()
        }
        val params = overlayParams ?: return
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        promptEditText?.windowToken?.let { imm.hideSoftInputFromWindow(it, 0) }

        expandedCardView?.visibility = View.GONE
        collapsedPillView?.visibility = View.VISIBLE

        params.flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        val screenWidth = resources.displayMetrics.widthPixels
        params.x = screenWidth - dp(56)
        try {
            windowManager?.updateViewLayout(rootOverlayView, params)
        } catch (_: Exception) {}
    }

    private fun removeOverlayView() {
        stopContinuousVoice()
        rootOverlayView?.let {
            try {
                windowManager?.removeView(it)
            } catch (_: Exception) {}
        }
        rootOverlayView = null
        collapsedPillView = null
        expandedCardView = null
    }

    // =========================================================================
    // GRABACIÓN DE VOZ CONTINUA ESTILO CHAT LLM (CONTROL MANUAL + FLECHA ➤)
    // =========================================================================

    private fun startContinuousVoice() {
        mainHandler.post {
            if (!SpeechRecognizer.isRecognitionAvailable(this)) {
                updateOverlayStatus(
                    "⚠️ El reconocimiento de voz no está disponible en este dispositivo.",
                    Color.parseColor("#F87171")
                )
                return@post
            }

            isManualRecording = true
            accumulatedTextBeforeUtterance = promptEditText?.text?.toString()?.trim() ?: ""
            latestPartialText = ""
            updateMicButtonVisual(recording = true)
            updateOverlayStatus(
                "🔴 Grabando voz... (Pulsa ⏹️ para parar o ➤ para enviar directo)",
                Color.parseColor("#F87171")
            )

            startListeningCycle()
        }
    }

    private fun startListeningCycle() {
        try {
            speechRecognizer?.destroy()
        } catch (_: Exception) {}

        val recognizer = SpeechRecognizer.createSpeechRecognizer(this)
        speechRecognizer = recognizer

        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}

            override fun onPartialResults(partialResults: Bundle?) {
                if (!isManualRecording) return
                val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val partial = matches?.firstOrNull()?.trim() ?: ""
                if (partial.isNotEmpty()) {
                    latestPartialText = partial
                    val combined = combineText(accumulatedTextBeforeUtterance, partial)
                    setEditTextLive(combined)
                }
            }

            override fun onResults(results: Bundle?) {
                val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val finalSegment = matches?.firstOrNull()?.trim() ?: latestPartialText
                if (finalSegment.isNotEmpty()) {
                    accumulatedTextBeforeUtterance =
                        combineText(accumulatedTextBeforeUtterance, finalSegment)
                    latestPartialText = ""
                    setEditTextLive(accumulatedTextBeforeUtterance)
                }
                // Si el usuario NO ha pulsado el botón de parar (⏹️) ni el de enviar (➤),
                // continuamos escuchando para que la grabación solo termine cuando el usuario lo decida.
                if (isManualRecording) {
                    mainHandler.postDelayed({
                        if (isManualRecording) {
                            startListeningCycle()
                        }
                    }, 120)
                }
            }

            override fun onError(error: Int) {
                if (!isManualRecording) return
                if (latestPartialText.isNotEmpty()) {
                    accumulatedTextBeforeUtterance =
                        combineText(accumulatedTextBeforeUtterance, latestPartialText)
                    latestPartialText = ""
                    setEditTextLive(accumulatedTextBeforeUtterance)
                }
                if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                    isManualRecording = false
                    updateMicButtonVisual(recording = false)
                    updateOverlayStatus(
                        "⚠️ Concede permiso de Micrófono en Life-OS para dictar por voz.",
                        Color.parseColor("#F87171")
                    )
                    MainActivity.openAppWithKevVoice(this@KevForegroundService)
                    return
                }
                // Ante pausas de silencio (ERROR_NO_MATCH / ERROR_SPEECH_TIMEOUT), seguir escuchando
                // hasta que el usuario pulse ⏹️ o ➤
                mainHandler.postDelayed({
                    if (isManualRecording) {
                        startListeningCycle()
                    }
                }, 200)
            }

            override fun onEvent(eventType: Int, params: Bundle?) {}
        })

        val recognizerIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }

        try {
            recognizer.startListening(recognizerIntent)
        } catch (_: Exception) {
            isManualRecording = false
            updateMicButtonVisual(recording = false)
        }
    }

    private fun stopContinuousVoice() {
        isManualRecording = false
        if (latestPartialText.isNotEmpty()) {
            accumulatedTextBeforeUtterance =
                combineText(accumulatedTextBeforeUtterance, latestPartialText)
            latestPartialText = ""
            setEditTextLive(accumulatedTextBeforeUtterance)
        }
        try {
            speechRecognizer?.stopListening()
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        } catch (_: Exception) {}
        speechRecognizer = null
        updateMicButtonVisual(recording = false)
        updateOverlayStatus(
            "Grabación detenida. Puedes editar el texto o pulsar ➤ para enviar.",
            Color.parseColor("#38BDF8")
        )
    }

    private fun submitOverlayPromptImmediately() {
        // Si estaba grabando cuando el usuario pulsó la flecha ➤, detenemos la grabación consolidando el texto
        if (isManualRecording) {
            stopContinuousVoice()
        }

        val finalPrompt = promptEditText?.text?.toString()?.trim() ?: ""
        if (finalPrompt.isEmpty()) {
            updateOverlayStatus(
                "⚠️ Habla o escribe una orden antes de pulsar ➤.",
                Color.parseColor("#FBBF24")
            )
            return
        }

        promptEditText?.setText("")
        accumulatedTextBeforeUtterance = ""
        latestPartialText = ""

        val statusMsg = "⏳ Procesando: \"$finalPrompt\"..."
        currentStatusText = statusMsg
        updateOverlayStatus(statusMsg, Color.parseColor("#818CF8"))
        updateForegroundNotification()

        // Enviar inmediatamente a Kev en Flutter
        MainActivity.dispatchExternalKevPrompt(this, finalPrompt)
    }

    private fun combineText(base: String, addition: String): String {
        val b = base.trim()
        val a = addition.trim()
        if (b.isEmpty()) return a
        if (a.isEmpty()) return b
        return "$b $a"
    }

    private fun setEditTextLive(text: String) {
        mainHandler.post {
            promptEditText?.setText(text)
            promptEditText?.setSelection(text.length)
        }
    }

    private fun updateMicButtonVisual(recording: Boolean) {
        mainHandler.post {
            micToggleButton?.apply {
                text = if (recording) "⏹️" else "🎙️"
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(if (recording) Color.parseColor("#DC2626") else Color.parseColor("#1E293B"))
                    setStroke(
                        dp(1),
                        if (recording) Color.parseColor("#FCA5A5") else Color.parseColor("#38BDF8")
                    )
                }
            }
        }
    }

    private fun updateOverlayStatus(text: String, color: Int) {
        mainHandler.post {
            statusTextView?.text = text
            statusTextView?.setTextColor(color)
        }
    }

    override fun onDestroy() {
        removeOverlayView()
        super.onDestroy()
    }
}
