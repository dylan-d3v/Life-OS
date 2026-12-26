#include "nvs_manager.h"

const char* NvsManager::NVS_NAMESPACE = "lifeos";

NvsManager::NvsManager()
    : _isOpened(false) {
}

NvsManager::~NvsManager() {
    end();
}

bool NvsManager::begin() {
    if (_isOpened) {
        return true;
    }
    _isOpened = _prefs.begin(NVS_NAMESPACE, false);
    if (_isOpened) {
        Serial.println(F("[NVS] Almacenamiento seguro no volátil abierto correctamente."));
    } else {
        Serial.println(F("[NVS] Advertencia: No se pudo abrir el espacio de nombres NVS"));
    }
    return _isOpened;
}

void NvsManager::end() {
    if (_isOpened) {
        _prefs.end();
        _isOpened = false;
    }
}

String NvsManager::getStringSafe(const char* key, const char* defaultValue) {
    if (!_isOpened) begin();
    if (!_prefs.isKey(key)) {
        return String(defaultValue);
    }
    return _prefs.getString(key, defaultValue);
}

float NvsManager::getFloatSafe(const char* key, float defaultValue) {
    if (!_isOpened) begin();
    if (!_prefs.isKey(key)) {
        return defaultValue;
    }
    return _prefs.getFloat(key, defaultValue);
}

String NvsManager::getWifiSSID() {
    return getStringSafe("wifi_ssid", WIFI_DEFAULT_SSID);
}

void NvsManager::setWifiSSID(const String& ssid) {
    if (!_isOpened) begin();
    _prefs.putString("wifi_ssid", ssid);
}

String NvsManager::getWifiPass() {
    return getStringSafe("wifi_pass", WIFI_DEFAULT_PASS);
}

void NvsManager::setWifiPass(const String& pass) {
    if (!_isOpened) begin();
    _prefs.putString("wifi_pass", pass);
}

String NvsManager::getGatewayUrl() {
    return getStringSafe("gateway_url", LIFE_OS_GATEWAY_URL);
}

void NvsManager::setGatewayUrl(const String& url) {
    if (!_isOpened) begin();
    _prefs.putString("gateway_url", url);
}

String NvsManager::getDeviceToken() {
    return getStringSafe("device_token", "");
}

void NvsManager::setDeviceToken(const String& token) {
    if (!_isOpened) begin();
    _prefs.putString("device_token", token);
}

String NvsManager::getGroqKey() {
    return getStringSafe("groq_key", GROQ_DEFAULT_API_KEY);
}

void NvsManager::setGroqKey(const String& key) {
    if (!_isOpened) begin();
    _prefs.putString("groq_key", key);
}

String NvsManager::getGeminiKey() {
    return getStringSafe("gemini_key", GEMINI_DEFAULT_API_KEY);
}

void NvsManager::setGeminiKey(const String& key) {
    if (!_isOpened) begin();
    _prefs.putString("gemini_key", key);
}

String NvsManager::getE2eeKeyB64() {
    String compileTimeKey = String(LIFE_OS_E2EE_KEY_B64);
    compileTimeKey.trim();
    if (compileTimeKey.length() > 0) {
        return compileTimeKey;
    }
    return getStringSafe("e2ee_key_b64", "");
}

void NvsManager::setE2eeKeyB64(const String& keyB64) {
    if (!_isOpened) begin();
    _prefs.putString("e2ee_key_b64", keyB64);
}

String NvsManager::getSupabaseAccessToken() {
    return getStringSafe("sb_token", "");
}

String NvsManager::getSupabaseRefreshToken() {
    return getStringSafe("sb_ref", "");
}

String NvsManager::getSupabaseUserId() {
    return getStringSafe("sb_uid", "");
}

uint32_t NvsManager::getSupabaseExpiresAt() {
    if (!_isOpened) begin();
    if (!_prefs.isKey("sb_exp")) return 0;
    return _prefs.getUInt("sb_exp", 0);
}

void NvsManager::saveSupabaseSession(const String& accessToken, const String& refreshToken, const String& userId, uint32_t expiresAt) {
    if (!_isOpened) begin();
    _prefs.putString("sb_token", accessToken);
    _prefs.putString("sb_ref", refreshToken);
    _prefs.putString("sb_uid", userId);
    _prefs.putUInt("sb_exp", expiresAt);
}

void NvsManager::clearSupabaseSession() {
    if (!_isOpened) begin();
    _prefs.remove("sb_token");
    _prefs.remove("sb_ref");
    _prefs.remove("sb_uid");
    _prefs.remove("sb_exp");
}

float NvsManager::getVolume() {
    // 0.45f (45%) por defecto para proteger el parlante 8 Ohm 0.5W
    return getFloatSafe("vol", 0.45f);
}

void NvsManager::setVolume(float volume) {
    if (!_isOpened) begin();
    _prefs.putFloat("vol", volume);
}

float NvsManager::getMicGain() {
    float gain = getFloatSafe("mic_gain", MIC_DIGITAL_GAIN);
    if (gain < 0.5f) gain = 0.5f;
    if (gain > 25.0f) gain = 25.0f;
    return gain;
}

void NvsManager::setMicGain(float gain) {
    if (!_isOpened) begin();
    if (gain < 0.5f) gain = 0.5f;
    if (gain > 25.0f) gain = 25.0f;
    _prefs.putFloat("mic_gain", gain);
}

bool NvsManager::hasWifiConfigured() {
    if (!_isOpened) begin();
    return _prefs.isKey("wifi_ssid") && _prefs.getString("wifi_ssid").length() > 0;
}

void NvsManager::factoryReset() {
    if (!_isOpened) begin();
    _prefs.clear();
    Serial.println(F("[NVS] Configuración restablecida de fábrica."));
}

