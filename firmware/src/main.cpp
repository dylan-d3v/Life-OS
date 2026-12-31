#include <Arduino.h>
#include "config.h"
#include "i2s_audio_driver.h"
#include "audio_recorder.h"
#include "audio_player.h"
#include "button_manager.h"
#include "wifi_manager.h"
#include "power_manager.h"
#include "nvs_manager.h"
#include "stt_service.h"
#include "kev_bridge_service.h"
#include "tts_service.h"
#include "oled_display.h"
#include "crypto_service.h"
#include "supabase_client.h"
#include "kev_autonomous_service.h"
#include "remote_config_service.h"
#include "celebration_service.h"

/**
 * =============================================================================
 * Life-OS Pocket Assistant - Firmware Principal (con Pantalla OLED 0.96" I2C)
 * =============================================================================
 */

// Periféricos y Controladores de Hardware
I2SAudioDriver audioDriver;
AudioRecorder audioRecorder;
AudioPlayer audioPlayer;
OledDisplay oledDisplay;
ButtonManager pttButton(PIN_BUTTON_PTT, BUTTON_DEBOUNCE_MS);
PowerManager powerManager(PIN_BATTERY_ADC, PIN_BUTTON_PTT, INACTIVITY_SLEEP_MS);
NvsManager nvsManager;
WiFiManager wifiManager;

// Servicios de Red, Criptografía, Configuración Remota e Inteligencia
CryptoService cryptoService;
SupabaseClientService supabaseClient;
KevAutonomousService kevAutonomous;
RemoteConfigService remoteConfigService;
CelebrationService celebrationService;
SttService sttService;
KevBridgeService kevBridge;
TtsService ttsService;

// Temporizadores auxiliares de refresco visual
static unsigned long lastUiRefreshMs = 0;
static unsigned long lastRecUiMs = 0;

void updateOledStatus() {
    BatteryStatus bat = powerManager.readBattery();
    bool onUsb = (bat.percentage == 100 && bat.voltage >= 4.19f);
    oledDisplay.setStatusInfo(
        wifiManager.isConnected(),
        wifiManager.getRSSI(),
        bat.percentage,
        onUsb
    );
}

void suspendWithOledClock() {
    if (oledDisplay.isAvailable()) {
        oledDisplay.showDeepSleepClockScreen();
        uint32_t secsNextMin = OledDisplay::getSecondsUntilNextMinute();
        powerManager.enterDeepSleep(secsNextMin);
    } else {
        powerManager.enterDeepSleep(0);
    }
}

void printWakeupReason() {
    esp_sleep_wakeup_cause_t wakeupReason = esp_sleep_get_wakeup_cause();
    switch (wakeupReason) {
        case ESP_SLEEP_WAKEUP_EXT0:
            Serial.println(F("[POWER] Despertado por botón Push-to-Talk (RTC GPIO EXT0)"));
            break;
        case ESP_SLEEP_WAKEUP_TIMER:
            Serial.println(F("[POWER] Despertado silencioso por temporizador RTC (Reloj OLED)"));
            break;
        default:
            Serial.printf("[POWER] Inicio normal / Reset (Causa: %d)\n", wakeupReason);
            break;
    }
}

void setup() {
    // Asegurar zona horaria de Ecuador (UTC-5) incluso tras volver de Deep Sleep
    OledDisplay::initTimezone();
    pttButton.begin();

    // Si despertó únicamente por el temporizador de 1 minuto para actualizar la hora grande en reposo
    // y el usuario NO está presionando el botón PTT: refrescar pantalla rápido sin encender Wi-Fi ni audio
    if (esp_sleep_get_wakeup_cause() == ESP_SLEEP_WAKEUP_TIMER && digitalRead(PIN_BUTTON_PTT) == HIGH) {
        nvsManager.begin();
        oledDisplay.setDisplayConfig(
            RemoteConfigService::pctToOledContrast(nvsManager.getOledBrightnessPct()),
            RemoteConfigService::pctToOledContrast(nvsManager.getOledSleepBrightnessPct()),
            nvsManager.getOledInverted()
        );
        if (oledDisplay.begin(false)) {
            // Verificar si el reloj RTC acaba de marcar las 00:00 del 1 de enero (Año Nuevo)
            int newYearTarget = 0;
            if (CelebrationService::shouldTriggerMidnightNewYear(nvsManager, newYearTarget)) {
                Serial.begin(115200);
                delay(80);
                nvsManager.setLastCelebratedNewYear(newYearTarget);
                if (audioPlayer.begin()) {
                    audioPlayer.setVolume(nvsManager.getVolume());
                }
                celebrationService.playNewYearShow(newYearTarget, oledDisplay, audioPlayer, PIN_BUTTON_PTT);
                audioPlayer.stop();
            }
            oledDisplay.showDeepSleepClockScreen();
            powerManager.enterDeepSleep(OledDisplay::getSecondsUntilNextMinute());
        } else {
            powerManager.enterDeepSleep(0);
        }
        return;
    }

    Serial.begin(115200);
    delay(300);

    Serial.println();
    Serial.println(F("=================================================="));
    Serial.println(F("  LIFE-OS POCKET ASSISTANT - FIRMWARE v1.1 (OLED)"));
    Serial.printf( "  Target: %s\n", 
#if defined(BOARD_ESP32_S3)
        "ESP32-S3"
#else
        "ESP32 Clásico (WROOM-32)"
#endif
    );
    Serial.printf( "  Frecuencia CPU: %u MHz\n", getCpuFrequencyMhz());
    Serial.printf( "  Memoria Libre: %u KB\n", ESP.getFreeHeap() / 1024);
    Serial.println(F("=================================================="));

    printWakeupReason();

    // 1. Inicializar almacenamiento no volátil (NVS), cargar config remota previa y energía
    nvsManager.begin();
    remoteConfigService.loadFromNvs(nvsManager);
    oledDisplay.setDisplayConfig(
        RemoteConfigService::pctToOledContrast(remoteConfigService.getConfig().oledBrightnessPct),
        RemoteConfigService::pctToOledContrast(remoteConfigService.getConfig().oledSleepBrightnessPct),
        remoteConfigService.getConfig().oledInverted
    );

    // 2. Inicializar pantalla OLED 0.96" I2C (SDA=D21, SCL=D19) ya con el brillo/inversión del usuario
    if (oledDisplay.begin()) {
        oledDisplay.showBootScreen("Iniciando sistema...");
    }

    pinMode(PIN_LED_STATUS, OUTPUT);
    digitalWrite(PIN_LED_STATUS, LOW);
    powerManager.begin();
    powerManager.setInactivityTimeoutMs((uint32_t)remoteConfigService.getConfig().inactivitySleepSec * 1000UL);

    // Telemetría de batería
    BatteryStatus bat = powerManager.readBattery();
    Serial.printf("[BATERÍA] Voltaje: %.2f V (%d%% de carga)%s\n", 
                  bat.voltage, bat.percentage, bat.isLow ? " [ALERTA: BATERÍA BAJA]" : "");

    // 3. Inicializar altavoz (MAX98357A)
    if (audioPlayer.begin()) {
        audioPlayer.setVolume(remoteConfigService.getConfig().speakerVolume);
        if (bat.isLow) {
            audioPlayer.playTone(SystemTone::BATTERY_LOW);
        } else {
            audioPlayer.playTone(SystemTone::STARTUP);
        }
    }

    // Si la batería es críticamente baja, proteger la celda entrando en Deep Sleep
    if (bat.voltage < (BATTERY_VOLTAGE_MIN - 0.1f) && bat.voltage > 1.5f) {
        Serial.println(F("[POWER] Batería crítica. Suspendiendo dispositivo de inmediato."));
        oledDisplay.showResultScreen(false, "Bateria critica. Cargue el dispositivo.");
        delay(1500);
        suspendWithOledClock();
    }

    // 4. Inicializar entrada de micrófono (INMP441) y grabador WAV con ganancia calibrada
    float micGain = nvsManager.getMicGain();
    audioDriver.initMicrophone();
    audioRecorder.begin(&audioDriver, micGain);

    // 5. Conexión Wi-Fi y sincronización de fecha/hora real (NTP Ecuador UTC-5)
    oledDisplay.showBootScreen("Conectando a Wi-Fi...");
    String ssid = nvsManager.getWifiSSID();
    String pass = nvsManager.getWifiPass();
    bool wifiOk = wifiManager.connect(ssid.c_str(), pass.c_str(), 8000);
    if (wifiOk) {
        struct tm tmpTime;
        if (!OledDisplay::getCurrentTime(tmpTime)) {
            oledDisplay.showBootScreen("Sincronizando reloj...");
            OledDisplay::syncTimeFromNtp(3500);
        }
    } else {
        Serial.println(F("[AVISO] Wi-Fi no conectada. Funcionando en modo local"));
    }

    // 6. Configuración de cifrado E2EE (AES-256-GCM) y servicios de backend
    String e2eeKeyB64 = nvsManager.getE2eeKeyB64();
    if (e2eeKeyB64.length() > 0) {
        if (cryptoService.setKeyFromBase64(e2eeKeyB64)) {
            Serial.println(F("[CRYPTO] Clave AES-256 cargada desde Base64 (0 ms)."));
        } else {
            Serial.printf("[CRYPTO] Error cargando clave Base64: %s\n", cryptoService.getLastError().c_str());
        }
    } else if (String(SUPABASE_USER_EMAIL).length() > 0 && String(LIFE_OS_MASTER_PASSWORD).length() > 0) {
        oledDisplay.showBootScreen("Derivando clave E2EE...");
        if (cryptoService.deriveKeyFromMasterPassword(SUPABASE_USER_EMAIL, LIFE_OS_MASTER_PASSWORD)) {
            nvsManager.setE2eeKeyB64(cryptoService.getKeyBase64());
            Serial.println(F("[CRYPTO] Clave AES-256 derivada y cacheada en NVS."));
        } else {
            Serial.printf("[CRYPTO] Error derivando clave E2EE: %s\n", cryptoService.getLastError().c_str());
        }
    } else {
        Serial.println(F("[CRYPTO] Aviso: Sin clave E2EE en secrets.h (pendiente para Camino A)."));
    }

    if (cryptoService.isReady()) {
        if (cryptoService.runSelfTest()) {
            Serial.println(F("[CRYPTO] Motor AES-256-GCM verificado (compatible con EncryptedPayload v1)."));
        } else {
            Serial.printf("[CRYPTO] Self-test falló: %s\n", cryptoService.getLastError().c_str());
        }
    }

    String gatewayUrl = nvsManager.getGatewayUrl();
    String groqKey = nvsManager.getGroqKey();
    String geminiKey = nvsManager.getGeminiKey();

    sttService.configure(groqKey, "whisper-large-v3-turbo");
    supabaseClient.configure(
        SUPABASE_DEFAULT_URL,
        SUPABASE_DEFAULT_ANON_KEY,
        SUPABASE_USER_EMAIL,
        SUPABASE_USER_PASSWORD,
        &nvsManager
    );
    kevAutonomous.configure(groqKey, &cryptoService, &supabaseClient, remoteConfigService.getConfig().groqModel);
    kevBridge.configure(gatewayUrl, nvsManager.getDeviceToken());
    ttsService.configure(gatewayUrl + "/tts");
    if (geminiKey.length() > 15) {
        kevAutonomous.configureFallbackGemini(geminiKey, remoteConfigService.getConfig().geminiModel);
        ttsService.configureGemini(geminiKey, "gemini-2.5-flash-preview-tts", remoteConfigService.getConfig().ttsVoice);
        Serial.println(F("[TTS] Gemini TTS Streaming en español disponible (24 kHz PCM, Vol máx 45%)."));
    }

    // Aplicar política guardada en NVS y sincronizar ajustes remotos desde Supabase si hay Wi-Fi
    remoteConfigService.applyToHardware(
        audioPlayer, audioRecorder, oledDisplay, powerManager, kevAutonomous, ttsService
    );
    if (wifiOk && supabaseClient.isConfigured()) {
        RemoteSyncResult syncRes = remoteConfigService.syncFromCloud(
            supabaseClient, nvsManager, audioPlayer, audioRecorder,
            oledDisplay, powerManager, kevAutonomous, ttsService,
            wifiManager.getRSSI()
        );
        if (syncRes == RemoteSyncResult::APPLIED_NEW_VERSION) {
            String msg = "Config remota v" + String(remoteConfigService.getConfig().version) + " aplicada!";
            oledDisplay.showResultScreen(true, msg);
            delay(900);
        }
    }

    if (kevAutonomous.isReady()) {
        Serial.printf("[MODE] CAMINO A ACTIVO (14 Tools CRUD E2EE): Primario=%s (Fallback=%s) + AES-256-GCM + Supabase.\n",
                      kevAutonomous.getActivePrimaryModel().c_str(),
                      remoteConfigService.getConfig().llmFallbackEnabled ? "ON" : "OFF");
    } else {
        Serial.println(F("[MODE] Camino A pendiente de credenciales en secrets.h (Supabase/E2EE). Usando fallback."));
    }

    // 7. Mostrar pantalla principal activa estilo Smartphone
    updateOledStatus();
    oledDisplay.showReadyScreen();
    lastUiRefreshMs = millis();

    Serial.println(F("[READY] Asistente listo. Mantén presionado PTT para hablar con Kev."));
}

void processVoiceCommand() {
    digitalWrite(PIN_LED_STATUS, HIGH);
    audioPlayer.playTone(SystemTone::PROCESSING);
    updateOledStatus();
    oledDisplay.showProcessingScreen("Transcribiendo audio...");

    // Si no hay Wi-Fi activa, hacer reproducción loopback acústica local
    if (!wifiManager.isConnected()) {
        Serial.println(F("[PIPELINE] Sin conexión Wi-Fi: Reproduciendo muestra localmente..."));
        oledDisplay.showResultScreen(true, "Modo local sin Wi-Fi");
        if (audioRecorder.isPagedMode()) {
            audioPlayer.setSampleRate(audioRecorder.getSampleRate());
            const uint8_t pages = audioRecorder.getAllocatedPageCount();
            for (uint8_t p = 0; p < pages; p++) {
                const uint8_t* ptr = nullptr;
                size_t len = audioRecorder.getPageBytes(p, &ptr);
                if (ptr != nullptr && len > 0) {
                    audioPlayer.playMonoPcm8Chunk(ptr, len);
                }
            }
            audioPlayer.finishStream();
        } else {
            audioPlayer.playWav(audioRecorder.getWavBuffer(), audioRecorder.getWavSize());
        }
        audioRecorder.releaseBuffer();
        audioPlayer.playTone(SystemTone::SUCCESS);
        delay(1500);
        oledDisplay.showReadyScreen();
        digitalWrite(PIN_LED_STATUS, LOW);
        powerManager.resetInactivityTimer();
        return;
    }

    // PASO 1: Transcripción de Audio a Texto (STT en streaming paginado)
    Serial.println(F("[PIPELINE 1/3] Enviando audio a STT..."));
    String transcription = "";
    bool sttOk = false;

    if (nvsManager.getGroqKey().length() > 0) {
        sttOk = sttService.transcribeGroq(audioRecorder, transcription);
    } else if (!audioRecorder.isPagedMode()) {
        sttOk = sttService.transcribeGateway(nvsManager.getGatewayUrl() + "/stt", 
                                            audioRecorder.getWavBuffer(), 
                                            audioRecorder.getWavSize(), 
                                            transcription);
    }

    // Liberar de inmediato las páginas WAV para recuperar ~219 KB de Heap libre antes de LLM/Supabase/TTS
    audioRecorder.releaseBuffer();

    if (!sttOk || transcription.isEmpty()) {
        Serial.printf("[PIPELINE] Falló STT: %s\n", sttService.getLastError().c_str());
        audioPlayer.playTone(SystemTone::ERROR_TONE);
        oledDisplay.showResultScreen(false, "No se pudo transcribir el audio.");
        delay(2200);
        oledDisplay.showReadyScreen();
        digitalWrite(PIN_LED_STATUS, LOW);
        powerManager.resetInactivityTimer();
        return;
    }

    Serial.printf("[PIPELINE 2/3] Texto reconocido: \"%s\"\n", transcription.c_str());

    // Interceptación festiva local (0 ms, $0 tokens LLM): "Feliz año nuevo"
    int celebrationYear = 0;
    if (CelebrationService::detectNewYearVoiceCommand(transcription, celebrationYear)) {
        celebrationService.playNewYearShow(celebrationYear, oledDisplay, audioPlayer, PIN_BUTTON_PTT);
        updateOledStatus();
        oledDisplay.showReadyScreen();
        digitalWrite(PIN_LED_STATUS, LOW);
        powerManager.resetInactivityTimer();
        return;
    }

    oledDisplay.showProcessingScreen("Consultando a Kev...");

    // PASO 2 (CAMINO A - 100% AUTÓNOMO): Kev LLM -> AES-256-GCM -> Supabase REST -> OLED + Gemini TTS
    if (kevAutonomous.isReady()) {
        AutonomousKevResult autoRes;
        bool autoOk = kevAutonomous.processVoiceTranscription(transcription, autoRes);

        if (!autoOk || !autoRes.success) {
            Serial.printf("[PIPELINE] Error en Camino A: %s\n", autoRes.error.c_str());
            audioPlayer.playTone(SystemTone::ERROR_TONE);
            oledDisplay.showResultScreen(false, autoRes.error.isEmpty() ? "Error procesando orden." : autoRes.error);
            delay(3000);
            updateOledStatus();
            oledDisplay.showReadyScreen();
            digitalWrite(PIN_LED_STATUS, LOW);
            powerManager.resetInactivityTimer();
            return;
        }

        Serial.printf("[PIPELINE 3/3] Acción autónoma [%s] OK -> OLED: \"%s\" | TTS: \"%s\"\n",
                      autoRes.actionName.c_str(),
                      autoRes.oledSummary.c_str(),
                      autoRes.ttsMessage.c_str());

        // Confirmación visual instantánea en OLED + tono breve de éxito
        audioPlayer.playTone(SystemTone::SUCCESS);
        oledDisplay.showResultScreen(true, autoRes.oledSummary);

        // Confirmación hablada autónoma con Gemini TTS Streaming (si ttsEnabled está activo en config remota)
        bool spokeOk = false;
        if (remoteConfigService.getConfig().ttsEnabled &&
            ttsService.hasGeminiConfigured() &&
            !autoRes.ttsMessage.isEmpty()) {
            spokeOk = ttsService.speakGeminiStream(autoRes.ttsMessage, &audioPlayer);
        }

        if (!spokeOk) {
            delay(3000);
        } else {
            delay(800); // Mantener el texto en OLED un instante tras terminar de hablar
        }

        updateOledStatus();
        oledDisplay.showReadyScreen();
        digitalWrite(PIN_LED_STATUS, LOW);
        powerManager.resetInactivityTimer();
        return;
    }

    // FALLBACK LEGACY (solo si aún faltan credenciales Supabase/E2EE en secrets.h)
    KevResponse kevResponse;
    bool kevOk = kevBridge.sendTextCommand(transcription, kevResponse);

    if (!kevOk || !kevResponse.success) {
        Serial.printf("[PIPELINE] Camino A sin credenciales completas y Gateway no disponible. Mostrando transcripción.\n");
        audioPlayer.playTone(SystemTone::SUCCESS);
        oledDisplay.showResultScreen(true, "Oido: " + transcription);
        delay(3500);
        oledDisplay.showReadyScreen();
        digitalWrite(PIN_LED_STATUS, LOW);
        powerManager.resetInactivityTimer();
        return;
    }

    Serial.printf("[PIPELINE 3/3] Acción legacy: %s. Confirmación: \"%s\"\n",
                  kevResponse.actionName.c_str(), kevResponse.summary.c_str());

    audioPlayer.playTone(SystemTone::SUCCESS);
    String displayMsg = kevResponse.summary.isEmpty() ? kevResponse.ttsMessage : kevResponse.summary;
    oledDisplay.showResultScreen(true, displayMsg);
    delay(2800);

    updateOledStatus();
    oledDisplay.showReadyScreen();
    digitalWrite(PIN_LED_STATUS, LOW);
    powerManager.resetInactivityTimer();
}

void loop() {
    pttButton.update();

    // Evento: Botón presionado (Inicio de Push-to-Talk)
    if (pttButton.wasPressed()) {
        powerManager.resetInactivityTimer();
        digitalWrite(PIN_LED_STATUS, HIGH);
        audioPlayer.playTone(SystemTone::START_LISTENING);
        audioRecorder.startRecording();
        lastRecUiMs = 0;
        oledDisplay.showListeningScreen(0, audioRecorder.getMaxDurationMs());
        Serial.println(F("[PTT] Grabando voz..."));
    }

    // Muestreo continuo mientras el botón esté presionado
    if (pttButton.isPressed() && audioRecorder.isRecording()) {
        bool stillRecording = audioRecorder.recordStep();
        if (!stillRecording) {
            // Alcanzó el tope de 15 s: llenar barra al 100% y emitir tono breve de aviso
            oledDisplay.showListeningScreen(audioRecorder.getMaxDurationMs(), audioRecorder.getMaxDurationMs());
            audioPlayer.playTone(SystemTone::STOP_LISTENING);
        } else if (millis() - lastRecUiMs >= 80) {
            lastRecUiMs = millis();
            oledDisplay.showListeningScreen(audioRecorder.getDurationMs(), audioRecorder.getMaxDurationMs());
        }
    }

    // Evento: Botón soltado (Fin de Push-to-Talk)
    if (pttButton.wasReleased()) {
        digitalWrite(PIN_LED_STATUS, LOW);
        audioRecorder.stopRecording();
        audioPlayer.playTone(SystemTone::STOP_LISTENING);

        if (audioRecorder.getWavSize() > 44 && audioRecorder.getDurationMs() >= 380) {
            Serial.printf("[PTT] Grabación completada (%u ms). Iniciando pipeline...\n",
                          (unsigned int)audioRecorder.getDurationMs());
            processVoiceCommand();
        } else if (wifiManager.isConnected() && supabaseClient.isConfigured()) {
            // Toque corto (<380 ms) estando despierto: sincronizar configuración remota al instante
            Serial.println(F("[PTT] Toque corto detectado -> Sincronizando configuración remota desde Supabase..."));
            audioRecorder.releaseBuffer();
            oledDisplay.showProcessingScreen("Sincronizando config...");
            RemoteSyncResult syncRes = remoteConfigService.syncFromCloud(
                supabaseClient, nvsManager, audioPlayer, audioRecorder,
                oledDisplay, powerManager, kevAutonomous, ttsService,
                wifiManager.getRSSI()
            );
            int ver = remoteConfigService.getConfig().version;
            if (syncRes == RemoteSyncResult::APPLIED_NEW_VERSION) {
                audioPlayer.playTone(SystemTone::SUCCESS);
                oledDisplay.showResultScreen(true, "Config v" + String(ver) + " aplicada!");
            } else if (syncRes == RemoteSyncResult::UP_TO_DATE || syncRes == RemoteSyncResult::NO_REMOTE_CONFIG) {
                audioPlayer.playTone(SystemTone::PROCESSING);
                oledDisplay.showResultScreen(true, ver > 0 ? ("Config al dia (v" + String(ver) + ")") : "Sin cambios remotos.");
            } else {
                audioPlayer.playTone(SystemTone::ERROR_TONE);
                oledDisplay.showResultScreen(false, "Error sincronizando config.");
            }
            delay(1400);
            updateOledStatus();
            oledDisplay.showReadyScreen();
            powerManager.resetInactivityTimer();
        } else {
            Serial.println(F("[PTT] Grabación descartada (muy corta)"));
            audioPlayer.playTone(SystemTone::ERROR_TONE);
            oledDisplay.showResultScreen(false, "Pulsacion muy corta. Manten presionado.");
            delay(1500);
            updateOledStatus();
            oledDisplay.showReadyScreen();
            powerManager.resetInactivityTimer();
        }
    }

    // Refrescar el reloj superior izquierdo estilo smartphone cada 10 segundos mientras está en espera
    if (!pttButton.isPressed() && !audioRecorder.isRecording() && (millis() - lastUiRefreshMs >= 10000)) {
        lastUiRefreshMs = millis();

        // Si el satélite está despierto justo cuando cambia a las 00:00 del 1 de enero
        int newYearTarget = 0;
        if (CelebrationService::shouldTriggerMidnightNewYear(nvsManager, newYearTarget)) {
            nvsManager.setLastCelebratedNewYear(newYearTarget);
            celebrationService.playNewYearShow(newYearTarget, oledDisplay, audioPlayer, PIN_BUTTON_PTT);
            powerManager.resetInactivityTimer();
        }

        updateOledStatus();
        oledDisplay.showReadyScreen();
    }

    // Comprobar expiración del temporizador de inactividad -> Mostrar Reloj Grande y entrar en Deep Sleep
    if (!pttButton.isPressed() && powerManager.hasInactivityExpired()) {
        Serial.printf("[POWER] Inactividad alcanzada (%u ms). Mostrando reloj de descanso y suspendiendo...\n", 
                      powerManager.getInactivityElapsedMs());
        suspendWithOledClock();
    }

    delay(2);
}
