#pragma once

#include <Arduino.h>
#include "audio_player.h"
#include "audio_recorder.h"
#include "kev_autonomous_service.h"
#include "nvs_manager.h"
#include "oled_display.h"
#include "power_manager.h"
#include "supabase_client.h"
#include "tts_service.h"

struct Esp32RemoteConfigData {
    int version;
    float speakerVolume;          // 0.10f .. 0.45f (tope duro 8 Ohm 0.5W @ 3.3V)
    float micGain;                // 2.5f .. 15.0f
    bool ttsEnabled;
    String ttsVoice;
    uint8_t oledBrightnessPct;    // 15 .. 100
    uint8_t oledSleepBrightnessPct; // 15 .. 85
    bool oledInverted;
    String llmDefaultProvider;    // "groq" | "gemini"
    bool llmFallbackEnabled;
    String groqModel;
    String geminiModel;
    uint16_t inactivitySleepSec;  // 15 .. 120
};

enum class RemoteSyncResult {
    UP_TO_DATE,
    APPLIED_NEW_VERSION,
    NO_REMOTE_CONFIG,
    SYNC_FAILED
};

/**
 * =============================================================================
 * Remote Config Service - Control Remoto Inalámbrico desde Life-OS (Móvil/PC)
 * =============================================================================
 * Carga instantáneamente desde NVS al arrancar, consulta `life_os_esp32_config_v1`
 * en `Supabase Auth user_metadata`, aplica clamps físicos de seguridad a todos los
 * periféricos y publica el acuse de recibo (`life_os_esp32_status_v1`).
 */
class RemoteConfigService {
public:
    RemoteConfigService();

    void loadFromNvs(NvsManager& nvs);

    void applyToHardware(AudioPlayer& player,
                         AudioRecorder& recorder,
                         OledDisplay& oled,
                         PowerManager& power,
                         KevAutonomousService& kev,
                         TtsService& tts) const;

    RemoteSyncResult syncFromCloud(SupabaseClientService& supabase,
                                   NvsManager& nvs,
                                   AudioPlayer& player,
                                   AudioRecorder& recorder,
                                   OledDisplay& oled,
                                   PowerManager& power,
                                   KevAutonomousService& kev,
                                   TtsService& tts,
                                   int wifiRssi);

    const Esp32RemoteConfigData& getConfig() const { return _cfg; }
    static uint8_t pctToOledContrast(uint8_t pct);

private:
    Esp32RemoteConfigData _cfg;

    static void clampConfig(Esp32RemoteConfigData& c);
};
