#pragma once

#include <Arduino.h>
#include <Preferences.h>
#include "config.h"

/**
 * =============================================================================
 * NVS Manager - Almacenamiento Seguro No Volátil (Preferences / Flash NVS)
 * =============================================================================
 * Permite persistir y recuperar credenciales de Wi-Fi, URLs del gateway,
 * tokens del dispositivo y preferencias de usuario sin perderlas al apagar
 * o reiniciar el microcontrolador.
 */
class NvsManager {
public:
    NvsManager();
    ~NvsManager();

    /**
     * Inicializa el espacio de nombres de Preferences ("lifeos").
     * @return true si NVS se abrió correctamente.
     */
    bool begin();

    /**
     * Cierra el almacenamiento NVS.
     */
    void end();

    // Gestión de Credenciales Wi-Fi
    String getWifiSSID();
    void setWifiSSID(const String& ssid);

    String getWifiPass();
    void setWifiPass(const String& pass);

    // Configuración de Gateway y Token
    String getGatewayUrl();
    void setGatewayUrl(const String& url);

    String getDeviceToken();
    void setDeviceToken(const String& token);

    // API Keys de IA (Groq Whisper/LLM y Gemini TTS)
    String getGroqKey();
    void setGroqKey(const String& key);

    String getGeminiKey();
    void setGeminiKey(const String& key);

    // Clave derivada E2EE AES-256 (Base64 de 32 bytes) cacheada en NVS
    String getE2eeKeyB64();
    void setE2eeKeyB64(const String& keyB64);

    // Sesión Supabase cacheada en NVS para sobrevivir a Deep Sleep
    String getSupabaseAccessToken();
    String getSupabaseRefreshToken();
    String getSupabaseUserId();
    uint32_t getSupabaseExpiresAt();
    void saveSupabaseSession(const String& accessToken, const String& refreshToken, const String& userId, uint32_t expiresAt);
    void clearSupabaseSession();

    // Preferencias de Usuario y Audio
    float getVolume();
    void setVolume(float volume);

    float getMicGain();
    void setMicGain(float gain);

    // Parámetros de Configuración Remota del Satélite ESP32
    int getRemoteConfigVersion();
    uint8_t getOledBrightnessPct();
    uint8_t getOledSleepBrightnessPct();
    bool getOledInverted();
    bool getTtsEnabled();
    String getTtsVoice();
    String getLlmDefaultProvider();
    bool getLlmFallbackEnabled();
    String getGroqModel();
    String getGeminiModel();
    uint16_t getInactivitySleepSec();

    void saveRemoteConfigParams(int version,
                                float speakerVol,
                                float micGain,
                                bool ttsEnabled,
                                const String& ttsVoice,
                                uint8_t oledBrightnessPct,
                                uint8_t oledSleepBrightnessPct,
                                bool oledInverted,
                                const String& llmDefaultProvider,
                                bool llmFallbackEnabled,
                                const String& groqModel,
                                const String& geminiModel,
                                uint16_t sleepSec);

    // Control de celebraciones automáticas (evita repetir el disparo 00:00 el mismo año)
    int getLastCelebratedNewYear();
    void setLastCelebratedNewYear(int year);

    /**
     * Comprueba si hay credenciales Wi-Fi guardadas en NVS.
     */
    bool hasWifiConfigured();

    /**
     * Restablece todos los valores a los valores por defecto del archivo config.h.
     */
    void factoryReset();

private:
    Preferences _prefs;
    bool _isOpened;

    String getStringSafe(const char* key, const char* defaultValue);
    float getFloatSafe(const char* key, float defaultValue);
    int getIntSafe(const char* key, int defaultValue);
    bool getBoolSafe(const char* key, bool defaultValue);

    static const char* NVS_NAMESPACE;
};

