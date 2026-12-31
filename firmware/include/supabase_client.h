#pragma once

#include <Arduino.h>
#include <ArduinoJson.h>
#include <functional>
#include "nvs_manager.h"

/**
 * =============================================================================
 * Supabase Client Service - Auth JWT (GoTrue) + Inserción PostgREST HTTPS
 * =============================================================================
 * Permite al ESP32 autenticarse directamente como el usuario de Life-OS
 * (cumpliendo Row Level Security `auth.uid() = user_id`), cachear el JWT
 * en NVS para sobrevivir a Deep Sleep, e insertar filas cifradas E2EE en
 * las 5 tablas core de Supabase (`tasks`, `notes`, `calendar_events`,
 * `finance_transactions`, `projects`).
 */
class SupabaseClientService {
public:
    SupabaseClientService();
    ~SupabaseClientService();

    /**
     * Configura las credenciales de conexión a Supabase y el gestor NVS para caché de sesión.
     */
    void configure(const String& supabaseUrl,
                   const String& anonKey,
                   const String& userEmail,
                   const String& userPassword,
                   NvsManager* nvsManager = nullptr);

    /**
     * Indica si las 4 credenciales obligatorias de Supabase están presentes.
     */
    bool isConfigured() const;

    /**
     * Asegura que exista un JWT vigente y un `user_id` válido.
     * Reutiliza el token cacheado en RAM/NVS mientras no esté por expirar;
     * de lo contrario renueva con refresh_token o inicia sesión con email/password.
     */
    bool ensureAuthenticated();

    /**
     * Inserta una fila JSON directamente en `POST <url>/rest/v1/<table>`
     * con `Prefer: return=minimal` y reintento automático ante HTTP 401.
     */
    bool insertRow(const char* table, const String& jsonBody);

    /**
     * Actualiza columnas de una fila existente mediante `PATCH <url>/rest/v1/<table>?id=eq.<id>`
     * con `Prefer: return=minimal` y reintento automático ante HTTP 401.
     * Sirve tanto para modificaciones cifradas E2EE como para soft-delete (`deleted_at`).
     */
    bool updateRowById(const char* table, const String& id, const String& patchJson);

    /**
     * Consulta filas activas en streaming (`GET <url>/rest/v1/<table>?<queryParams>`)
     * usando HTTP/1.0 sin chunked framing, parseando un solo objeto `{...}` a la vez
     * (< 3 KB de RAM pico) e invocando `onRowCallback(row)`.
     * Si `onRowCallback` retorna `false`, detiene la descarga anticipadamente.
     */
    bool streamRows(const char* table,
                    const String& queryParams,
                    std::function<bool(JsonObject)> onRowCallback);

    /**
     * Retorna la marca de tiempo UTC real en formato ISO 8601 (`YYYY-MM-DDTHH:MM:SSZ`)
     * ideal para columnas de sincronización incremental (`deleted_at` / `updated_at`).
     */
    static String getCurrentUtcIso();

    /**
     * Descarga el objeto `user_metadata.life_os_esp32_config_v1` desde `GET /auth/v1/user`
     * filtrando el resto del documento para minimizar consumo de RAM.
     * Si aún no existe configuración remota en la nube, deja `outConfigJson = ""` y retorna true.
     */
    bool fetchRemoteConfigJson(String& outConfigJson);

    /**
     * Publica telemetría y acuse de recibo (`life_os_esp32_status_v1`) mediante `PUT /auth/v1/user`.
     */
    bool publishDeviceStatusJson(const String& statusJson);

    String getUserId() const { return _userId; }
    int getLastHttpCode() const { return _lastHttpCode; }
    String getLastError() const { return _lastError; }

private:
    String _baseUrl;
    String _anonKey;
    String _userEmail;
    String _userPassword;
    NvsManager* _nvs;

    String _accessToken;
    String _refreshToken;
    String _userId;
    uint32_t _expiresAt;

    int _lastHttpCode;
    String _lastError;

    bool isTokenValidNow() const;
    bool authenticateWithPassword();
    bool authenticateWithRefreshToken();
    bool parseAuthResponse(const String& responseBody);
    bool postInsertInternal(const char* table, const String& jsonBody, int& outHttpCode);
    bool patchUpdateInternal(const char* table, const String& id, const String& patchJson, int& outHttpCode);
    bool streamGetInternal(const char* table,
                           const String& queryParams,
                           std::function<bool(JsonObject)>& onRowCallback,
                           int& outHttpCode);
};
