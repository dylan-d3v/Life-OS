#include "remote_config_service.h"
#include <ArduinoJson.h>
#include <time.h>

RemoteConfigService::RemoteConfigService() {
    _cfg.version = 0;
    _cfg.speakerVolume = 0.45f;
    _cfg.micGain = MIC_DIGITAL_GAIN;
    _cfg.ttsEnabled = true;
    _cfg.ttsVoice = "Kore";
    _cfg.oledBrightnessPct = 81;
    _cfg.oledSleepBrightnessPct = 56;
    _cfg.oledInverted = false;
    _cfg.llmDefaultProvider = "gemini";
    _cfg.llmFallbackEnabled = true;
    _cfg.groqModel = "openai/gpt-oss-20b";
    _cfg.geminiModel = "gemini-3.6-flash";
    _cfg.inactivitySleepSec = 30;
}

uint8_t RemoteConfigService::pctToOledContrast(uint8_t pct) {
    if (pct < 15) pct = 15;
    if (pct > 100) pct = 100;
    // Mapeo lineal de [15% .. 100%] -> [0x26 (38) .. 0xFF (255)]
    uint32_t contrast = 38UL + (((uint32_t)(pct - 15) * (255UL - 38UL)) / 85UL);
    if (contrast < 0x26) contrast = 0x26;
    if (contrast > 0xFF) contrast = 0xFF;
    return (uint8_t)contrast;
}

void RemoteConfigService::clampConfig(Esp32RemoteConfigData& c) {
    if (c.version < 0) c.version = 0;

    // Tope duro de protección para parlante 8 Ohm 0.5W @ 3.3V
    if (c.speakerVolume < 0.10f) c.speakerVolume = 0.10f;
    if (c.speakerVolume > 0.45f) c.speakerVolume = 0.45f;

    if (c.micGain < 2.5f) c.micGain = 2.5f;
    if (c.micGain > 15.0f) c.micGain = 15.0f;

    c.ttsVoice.trim();
    if (c.ttsVoice.isEmpty()) c.ttsVoice = "Kore";

    if (c.oledBrightnessPct < 15) c.oledBrightnessPct = 15;
    if (c.oledBrightnessPct > 100) c.oledBrightnessPct = 100;

    if (c.oledSleepBrightnessPct < 15) c.oledSleepBrightnessPct = 15;
    if (c.oledSleepBrightnessPct > 85) c.oledSleepBrightnessPct = 85;

    c.llmDefaultProvider.trim();
    c.llmDefaultProvider.toLowerCase();
    if (c.llmDefaultProvider != "groq") {
        c.llmDefaultProvider = "gemini";
    }

    c.groqModel.trim();
    if (c.groqModel.isEmpty()) c.groqModel = "openai/gpt-oss-20b";

    c.geminiModel.trim();
    if (c.geminiModel.isEmpty()) c.geminiModel = "gemini-3.6-flash";

    if (c.inactivitySleepSec < 15) c.inactivitySleepSec = 15;
    if (c.inactivitySleepSec > 120) c.inactivitySleepSec = 120;
}

void RemoteConfigService::loadFromNvs(NvsManager& nvs) {
    _cfg.version = nvs.getRemoteConfigVersion();
    _cfg.speakerVolume = nvs.getVolume();
    _cfg.micGain = nvs.getMicGain();
    _cfg.ttsEnabled = nvs.getTtsEnabled();
    _cfg.ttsVoice = nvs.getTtsVoice();
    _cfg.oledBrightnessPct = nvs.getOledBrightnessPct();
    _cfg.oledSleepBrightnessPct = nvs.getOledSleepBrightnessPct();
    _cfg.oledInverted = nvs.getOledInverted();
    _cfg.llmDefaultProvider = nvs.getLlmDefaultProvider();
    _cfg.llmFallbackEnabled = nvs.getLlmFallbackEnabled();
    _cfg.groqModel = nvs.getGroqModel();
    _cfg.geminiModel = nvs.getGeminiModel();
    _cfg.inactivitySleepSec = nvs.getInactivitySleepSec();
    clampConfig(_cfg);
}

void RemoteConfigService::applyToHardware(AudioPlayer& player,
                                          AudioRecorder& recorder,
                                          OledDisplay& oled,
                                          PowerManager& power,
                                          KevAutonomousService& kev,
                                          TtsService& tts) const {
    player.setVolume(_cfg.speakerVolume);
    recorder.setDigitalGain(_cfg.micGain);

    oled.setDisplayConfig(
        pctToOledContrast(_cfg.oledBrightnessPct),
        pctToOledContrast(_cfg.oledSleepBrightnessPct),
        _cfg.oledInverted
    );

    power.setInactivityTimeoutMs((uint32_t)_cfg.inactivitySleepSec * 1000UL);

    kev.setRoutingPolicy(
        (_cfg.llmDefaultProvider == "gemini"),
        _cfg.llmFallbackEnabled,
        _cfg.groqModel,
        _cfg.geminiModel
    );

    tts.setVoice(_cfg.ttsVoice);
}

RemoteSyncResult RemoteConfigService::syncFromCloud(SupabaseClientService& supabase,
                                                    NvsManager& nvs,
                                                    AudioPlayer& player,
                                                    AudioRecorder& recorder,
                                                    OledDisplay& oled,
                                                    PowerManager& power,
                                                    KevAutonomousService& kev,
                                                    TtsService& tts,
                                                    int wifiRssi) {
    if (!supabase.isConfigured()) {
        return RemoteSyncResult::SYNC_FAILED;
    }

    String rawCfgJson;
    if (!supabase.fetchRemoteConfigJson(rawCfgJson)) {
        Serial.printf("[REMOTE-CFG] No se pudo consultar config remota: %s\n",
                      supabase.getLastError().c_str());
        return RemoteSyncResult::SYNC_FAILED;
    }

    if (rawCfgJson.isEmpty()) {
        return RemoteSyncResult::NO_REMOTE_CONFIG;
    }

    JsonDocument doc;
    if (deserializeJson(doc, rawCfgJson)) {
        Serial.println(F("[REMOTE-CFG] JSON remoto inválido."));
        return RemoteSyncResult::SYNC_FAILED;
    }

    int remoteVersion = doc["v"] | 0;
    if (remoteVersion <= 0) {
        return RemoteSyncResult::NO_REMOTE_CONFIG;
    }

    bool isNewVersion = (remoteVersion != _cfg.version);

    if (isNewVersion) {
        Esp32RemoteConfigData next = _cfg;
        next.version = remoteVersion;
        if (doc["vol"].is<float>() || doc["vol"].is<double>() || doc["vol"].is<int>()) {
            next.speakerVolume = doc["vol"].as<float>();
        }
        if (doc["mic_gain"].is<float>() || doc["mic_gain"].is<double>() || doc["mic_gain"].is<int>()) {
            next.micGain = doc["mic_gain"].as<float>();
        }
        if (doc["tts_on"].is<bool>()) {
            next.ttsEnabled = doc["tts_on"].as<bool>();
        }
        if (doc["tts_voice"].is<const char*>()) {
            next.ttsVoice = doc["tts_voice"].as<String>();
        }
        if (doc["oled_br"].is<int>()) {
            next.oledBrightnessPct = (uint8_t)doc["oled_br"].as<int>();
        }
        if (doc["oled_sbr"].is<int>()) {
            next.oledSleepBrightnessPct = (uint8_t)doc["oled_sbr"].as<int>();
        }
        if (doc["oled_inv"].is<bool>()) {
            next.oledInverted = doc["oled_inv"].as<bool>();
        }
        if (doc["llm_def"].is<const char*>()) {
            next.llmDefaultProvider = doc["llm_def"].as<String>();
        }
        if (doc["llm_fb"].is<bool>()) {
            next.llmFallbackEnabled = doc["llm_fb"].as<bool>();
        }
        if (doc["groq_m"].is<const char*>()) {
            next.groqModel = doc["groq_m"].as<String>();
        }
        if (doc["gem_m"].is<const char*>()) {
            next.geminiModel = doc["gem_m"].as<String>();
        }
        if (doc["sleep_s"].is<int>()) {
            next.inactivitySleepSec = (uint16_t)doc["sleep_s"].as<int>();
        }

        clampConfig(next);
        _cfg = next;

        nvs.saveRemoteConfigParams(
            _cfg.version,
            _cfg.speakerVolume,
            _cfg.micGain,
            _cfg.ttsEnabled,
            _cfg.ttsVoice,
            _cfg.oledBrightnessPct,
            _cfg.oledSleepBrightnessPct,
            _cfg.oledInverted,
            _cfg.llmDefaultProvider,
            _cfg.llmFallbackEnabled,
            _cfg.groqModel,
            _cfg.geminiModel,
            _cfg.inactivitySleepSec
        );

        applyToHardware(player, recorder, oled, power, kev, tts);

        Serial.printf("[REMOTE-CFG] Aplicada v%d: Vol=%d%% | Mic=%.1fx | OLED=%u%%%s | LLM=%s (FB=%s) | TTS=%s (%s) | Sleep=%us\n",
                      _cfg.version,
                      (int)(_cfg.speakerVolume * 100.0f),
                      _cfg.micGain,
                      (unsigned int)_cfg.oledBrightnessPct,
                      _cfg.oledInverted ? " [INV]" : "",
                      kev.getActivePrimaryModel().c_str(),
                      _cfg.llmFallbackEnabled ? "ON" : "OFF",
                      _cfg.ttsEnabled ? "ON" : "OFF",
                      _cfg.ttsVoice.c_str(),
                      (unsigned int)_cfg.inactivitySleepSec);
    }

    // Publicar ACK en la nube cuando se aplica una nueva versión para que la app muestre "Sincronizado"
    if (isNewVersion) {
        JsonDocument ack;
        ack["applied_v"] = _cfg.version;
        time_t now = time(nullptr);
        if (now > 1700000000) {
            ack["seen_s"] = (uint32_t)now;
        }
        ack["fw"] = "1.3";
        ack["heap_kb"] = (int)(ESP.getFreeHeap() / 1024);
        ack["rssi"] = wifiRssi;
        ack["llm"] = kev.getActivePrimaryModel();

        String ackJson;
        serializeJson(ack, ackJson);
        supabase.publishDeviceStatusJson(ackJson);
        return RemoteSyncResult::APPLIED_NEW_VERSION;
    }

    return RemoteSyncResult::UP_TO_DATE;
}
