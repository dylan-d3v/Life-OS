#include "supabase_client.h"
#include <ArduinoJson.h>
#include <HTTPClient.h>
#include <WiFiClientSecure.h>
#include <time.h>
#include "config.h"

SupabaseClientService::SupabaseClientService()
    : _nvs(nullptr),
      _expiresAt(0),
      _lastHttpCode(0),
      _lastError("") {
}

SupabaseClientService::~SupabaseClientService() {
}

void SupabaseClientService::configure(const String& supabaseUrl,
                                      const String& anonKey,
                                      const String& userEmail,
                                      const String& userPassword,
                                      NvsManager* nvsManager) {
    _baseUrl = supabaseUrl;
    _baseUrl.trim();
    while (_baseUrl.endsWith("/")) {
        _baseUrl.remove(_baseUrl.length() - 1);
    }

    _anonKey = anonKey;
    _anonKey.trim();

    _userEmail = userEmail;
    _userEmail.trim();

    _userPassword = userPassword;
    _nvs = nvsManager;

    // Cargar sesión previa cacheada en NVS (si existe) para evitar re-login tras Deep Sleep
    if (_nvs != nullptr) {
        _accessToken = _nvs->getSupabaseAccessToken();
        _refreshToken = _nvs->getSupabaseRefreshToken();
        _userId = _nvs->getSupabaseUserId();
        _expiresAt = _nvs->getSupabaseExpiresAt();
    }
}

bool SupabaseClientService::isConfigured() const {
    return _baseUrl.length() > 10 &&
           _anonKey.length() > 20 &&
           _userEmail.length() > 3 &&
           _userPassword.length() > 0;
}

bool SupabaseClientService::isTokenValidNow() const {
    if (_accessToken.length() < 20 || _userId.length() < 32) {
        return false;
    }

    time_t now = time(nullptr);
    if (now < 1700000000) {
        // Sin reloj NTP confirmado aún: confiar en el token solo si viene de esta sesión en RAM
        // (si devuelve 401, insertRow renovará automáticamente)
        return (_expiresAt > 0);
    }

    // Margen de seguridad de 90 segundos antes de expiración
    return ((uint32_t)now + 90UL) < _expiresAt;
}

bool SupabaseClientService::parseAuthResponse(const String& responseBody) {
    // Filtro de ArduinoJson para descartar metadatos grandes de GoTrue y ahorrar RAM
    JsonDocument filter;
    filter["access_token"] = true;
    filter["refresh_token"] = true;
    filter["expires_at"] = true;
    filter["expires_in"] = true;
    filter["user"]["id"] = true;

    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, responseBody, DeserializationOption::Filter(filter));
    if (err) {
        _lastError = "Error parseando JSON de Auth Supabase: " + String(err.c_str());
        return false;
    }

    const char* tok = doc["access_token"];
    const char* uid = doc["user"]["id"];
    if (tok == nullptr || uid == nullptr || strlen(tok) < 20 || strlen(uid) < 32) {
        _lastError = "Respuesta Auth Supabase incompleta (sin access_token o user.id)";
        return false;
    }

    _accessToken = String(tok);
    _userId = String(uid);
    if (doc["refresh_token"].is<const char*>()) {
        _refreshToken = doc["refresh_token"].as<String>();
    }

    uint32_t expAt = doc["expires_at"] | 0UL;
    if (expAt == 0) {
        uint32_t expIn = doc["expires_in"] | 3600UL;
        time_t now = time(nullptr);
        expAt = (now > 1700000000) ? ((uint32_t)now + expIn) : expIn;
    }
    _expiresAt = expAt;

    if (_nvs != nullptr) {
        _nvs->saveSupabaseSession(_accessToken, _refreshToken, _userId, _expiresAt);
    }

    Serial.printf("[SUPABASE] Sesión autenticada OK (uid=%s..., exp=%u)\n",
                  _userId.substring(0, 8).c_str(), (unsigned int)_expiresAt);
    return true;
}

bool SupabaseClientService::authenticateWithRefreshToken() {
    if (_refreshToken.isEmpty()) {
        return false;
    }

    Serial.println(F("[SUPABASE] Renovando JWT vía refresh_token..."));
    WiFiClientSecure client;
    client.setInsecure();

    HTTPClient http;
    String url = _baseUrl + "/auth/v1/token?grant_type=refresh_token";
    if (!http.begin(client, url)) {
        _lastError = "No se pudo inicializar HTTPClient para refresh_token";
        return false;
    }

    http.setTimeout(HTTP_REQUEST_TIMEOUT_MS);
    http.addHeader("apikey", _anonKey);
    http.addHeader("Content-Type", "application/json");

    JsonDocument req;
    req["refresh_token"] = _refreshToken;
    String body;
    serializeJson(req, body);

    _lastHttpCode = http.POST(body);
    String resp = http.getString();
    http.end();
    client.stop();

    if (_lastHttpCode == HTTP_CODE_OK) {
        return parseAuthResponse(resp);
    }

    Serial.printf("[SUPABASE] Refresh falló (HTTP %d), usando login con contraseña...\n", _lastHttpCode);
    return false;
}

bool SupabaseClientService::authenticateWithPassword() {
    if (!isConfigured()) {
        _lastError = "Credenciales de Supabase incompletas en secrets.h";
        return false;
    }

    Serial.println(F("[SUPABASE] Autenticando usuario en GoTrue (grant_type=password)..."));
    WiFiClientSecure client;
    client.setInsecure();

    HTTPClient http;
    String url = _baseUrl + "/auth/v1/token?grant_type=password";
    if (!http.begin(client, url)) {
        _lastError = "No se pudo inicializar HTTPClient para Auth Supabase";
        return false;
    }

    http.setTimeout(HTTP_REQUEST_TIMEOUT_MS);
    http.addHeader("apikey", _anonKey);
    http.addHeader("Content-Type", "application/json");

    JsonDocument req;
    req["email"] = _userEmail;
    req["password"] = _userPassword;
    String body;
    serializeJson(req, body);

    _lastHttpCode = http.POST(body);
    String resp = http.getString();
    http.end();
    client.stop();

    if (_lastHttpCode == HTTP_CODE_OK) {
        return parseAuthResponse(resp);
    }

    _lastError = "Error Auth Supabase HTTP " + String(_lastHttpCode) + ": " + resp.substring(0, 140);
    Serial.printf("[SUPABASE] %s\n", _lastError.c_str());
    return false;
}

bool SupabaseClientService::ensureAuthenticated() {
    _lastError = "";
    if (!isConfigured()) {
        _lastError = "Supabase no configurado en secrets.h";
        return false;
    }

    if (isTokenValidNow()) {
        return true;
    }

    if (_refreshToken.length() > 0 && authenticateWithRefreshToken()) {
        return true;
    }

    return authenticateWithPassword();
}

bool SupabaseClientService::postInsertInternal(const char* table, const String& jsonBody, int& outHttpCode) {
    WiFiClientSecure client;
    client.setInsecure();

    HTTPClient http;
    String url = _baseUrl + "/rest/v1/" + String(table);
    if (!http.begin(client, url)) {
        _lastError = "No se pudo abrir conexión HTTPS con Supabase PostgREST";
        outHttpCode = -1;
        return false;
    }

    http.setTimeout(HTTP_REQUEST_TIMEOUT_MS);
    http.addHeader("apikey", _anonKey);
    http.addHeader("Authorization", "Bearer " + _accessToken);
    http.addHeader("Content-Type", "application/json");
    http.addHeader("Prefer", "return=minimal");

    outHttpCode = http.POST(jsonBody);
    String resp = "";
    if (outHttpCode < 200 || outHttpCode >= 300) {
        resp = http.getString();
    }
    http.end();
    client.stop();

    if (outHttpCode == 201 || outHttpCode == 200 || outHttpCode == 204) {
        Serial.printf("[SUPABASE] INSERT OK en '%s' (HTTP %d)\n", table, outHttpCode);
        return true;
    }

    _lastError = "Error PostgREST '" + String(table) + "' HTTP " + String(outHttpCode) + ": " + resp.substring(0, 160);
    Serial.printf("[SUPABASE] %s\n", _lastError.c_str());
    return false;
}

bool SupabaseClientService::insertRow(const char* table, const String& jsonBody) {
    _lastError = "";
    _lastHttpCode = 0;

    if (table == nullptr || jsonBody.isEmpty()) {
        _lastError = "Tabla o payload JSON vacío";
        return false;
    }

    if (!ensureAuthenticated()) {
        return false;
    }

    int code = 0;
    if (postInsertInternal(table, jsonBody, code)) {
        _lastHttpCode = code;
        return true;
    }

    _lastHttpCode = code;

    // Si el JWT expiró o fue revocado (HTTP 401), re-autenticar una sola vez y reintentar
    if (code == 401) {
        Serial.println(F("[SUPABASE] HTTP 401 detectado, renovando sesión y reintentando INSERT..."));
        _accessToken = "";
        _expiresAt = 0;
        if (_nvs != nullptr) {
            _nvs->clearSupabaseSession();
        }
        if (authenticateWithPassword()) {
            if (postInsertInternal(table, jsonBody, code)) {
                _lastHttpCode = code;
                return true;
            }
            _lastHttpCode = code;
        }
    }

    return false;
}

bool SupabaseClientService::fetchRemoteConfigJson(String& outConfigJson) {
    outConfigJson = "";
    _lastError = "";
    _lastHttpCode = 0;

    if (!ensureAuthenticated()) {
        return false;
    }

    auto doGetUser = [&](int& outCode, String& outBody) -> bool {
        WiFiClientSecure client;
        client.setInsecure();

        HTTPClient http;
        String url = _baseUrl + "/auth/v1/user";
        if (!http.begin(client, url)) {
            _lastError = "No se pudo abrir conexión HTTPS para GET /auth/v1/user";
            outCode = -1;
            return false;
        }

        http.setTimeout(8000);
        http.addHeader("apikey", _anonKey);
        http.addHeader("Authorization", "Bearer " + _accessToken);

        outCode = http.GET();
        if (outCode == HTTP_CODE_OK) {
            outBody = http.getString();
        }
        http.end();
        client.stop();
        return (outCode == HTTP_CODE_OK);
    };

    int code = 0;
    String body;
    bool ok = doGetUser(code, body);
    if (!ok && code == 401) {
        _accessToken = "";
        _expiresAt = 0;
        if (_nvs != nullptr) _nvs->clearSupabaseSession();
        if (authenticateWithPassword()) {
            ok = doGetUser(code, body);
        }
    }

    _lastHttpCode = code;
    if (!ok) {
        _lastError = "Error GET /auth/v1/user HTTP " + String(code);
        return false;
    }

    JsonDocument filter;
    filter["user_metadata"]["life_os_esp32_config_v1"] = true;

    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, body, DeserializationOption::Filter(filter));
    if (err) {
        _lastError = "Error filtrando user_metadata: " + String(err.c_str());
        return false;
    }

    JsonVariant cfgVar = doc["user_metadata"]["life_os_esp32_config_v1"];
    if (!cfgVar.isNull() && cfgVar.is<JsonObject>()) {
        serializeJson(cfgVar, outConfigJson);
    }
    return true;
}

bool SupabaseClientService::publishDeviceStatusJson(const String& statusJson) {
    _lastError = "";
    _lastHttpCode = 0;

    if (statusJson.isEmpty() || !ensureAuthenticated()) {
        return false;
    }

    WiFiClientSecure client;
    client.setInsecure();

    HTTPClient http;
    String url = _baseUrl + "/auth/v1/user";
    if (!http.begin(client, url)) {
        _lastError = "No se pudo abrir conexión HTTPS para PUT /auth/v1/user";
        return false;
    }

    http.setTimeout(8000);
    http.addHeader("apikey", _anonKey);
    http.addHeader("Authorization", "Bearer " + _accessToken);
    http.addHeader("Content-Type", "application/json");

    String payload = "{\"data\":{\"life_os_esp32_status_v1\":" + statusJson + "}}";
    _lastHttpCode = http.PUT(payload);
    http.end();
    client.stop();

    if (_lastHttpCode == HTTP_CODE_OK) {
        Serial.println(F("[SUPABASE] Telemetría ACK publicada en user_metadata."));
        return true;
    }

    _lastError = "Error PUT /auth/v1/user HTTP " + String(_lastHttpCode);
    return false;
}
