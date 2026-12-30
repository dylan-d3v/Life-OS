#pragma once

#include <Arduino.h>
#include "crypto_service.h"
#include "supabase_client.h"

struct AutonomousKevResult {
    bool success;
    bool persistedToCloud;
    bool usedFallbackLlm;
    String llmModelUsed;
    String actionName;
    String oledSummary;
    String ttsMessage;
    String error;
};

/**
 * =============================================================================
 * Kev Autonomous Service - Motor de Inferencia Directa + Despacho E2EE (Camino A)
 * =============================================================================
 * 1. Envía la transcripción de voz primero a Groq Cloud (`openai/gpt-oss-20b`, $0)
 *    y, ante cualquier error HTTP (429/404/5xx), timeout o fallo de red, activa
 *    fallback automático hacia Google Gemini (`gemini-3.6-flash`).
 * 2. Interpreta la herramienta invocada (`create_task`, `create_note`,
 *    `create_calendar_event`, `log_finance`, `create_project`).
 * 3. Cifra los campos sensibles en formato `EncryptedPayload` v1 (AES-256-GCM)
 *    con `CryptoService` e inserta directamente en Supabase con `SupabaseClientService`.
 * 4. Devuelve `oledSummary` (optimizado para 128x64) y `ttsMessage` (español natural).
 */
class KevAutonomousService {
public:
    KevAutonomousService();
    ~KevAutonomousService();

    void configure(const String& groqApiKey,
                   CryptoService* crypto,
                   SupabaseClientService* supabase,
                   const String& model = "openai/gpt-oss-20b");

    void configureFallbackGemini(const String& geminiApiKey,
                                 const String& model = "gemini-3.6-flash");

    /**
     * Actualiza en caliente la política remota de enrutamiento LLM (Groq vs Gemini,
     * fallback ON/OFF y nombres de modelo personalizados).
     */
    void setRoutingPolicy(bool preferGeminiDefault,
                          bool fallbackEnabled,
                          const String& groqModel,
                          const String& geminiModel);

    String getActivePrimaryModel() const {
        return _preferGeminiDefault ? _geminiModel : _model;
    }

    bool hasGeminiFallback() const { return _geminiApiKey.length() > 15; }

    /**
     * Indica si el modo 100% autónomo tiene al menos un LLM (Groq o Gemini) + Crypto + Supabase listos.
     */
    bool isReady() const;

    /**
     * Ejecuta el flujo completo: LLM Tool Call (con Fallback) -> Cifrado AES-256-GCM -> INSERT Supabase.
     */
    bool processVoiceTranscription(const String& userText, AutonomousKevResult& outResult);

    int getLastHttpCode() const { return _lastHttpCode; }
    String getLastError() const { return _lastError; }

private:
    String _groqApiKey;
    String _model;
    String _geminiApiKey;
    String _geminiModel;
    bool _preferGeminiDefault;
    bool _fallbackEnabled;
    CryptoService* _crypto;
    SupabaseClientService* _supabase;
    int _lastHttpCode;
    String _lastError;

    bool callOpenAiCompatibleLlm(const char* host,
                                 uint16_t port,
                                 const char* path,
                                 const String& apiKey,
                                 const String& model,
                                 bool isGeminiEndpoint,
                                 const String& userText,
                                 String& outToolName,
                                 String& outToolArgsJson,
                                 String& outTextReply);

    bool dispatchToolCall(const String& toolName,
                          const String& argsJson,
                          AutonomousKevResult& outResult);

    bool handleCreateTask(const String& argsJson, AutonomousKevResult& outResult);
    bool handleCreateNote(const String& argsJson, AutonomousKevResult& outResult);
    bool handleCreateCalendarEvent(const String& argsJson, AutonomousKevResult& outResult);
    bool handleLogFinance(const String& argsJson, AutonomousKevResult& outResult);
    bool handleCreateProject(const String& argsJson, AutonomousKevResult& outResult);

    static String buildSystemPromptWithClock();
    static String getCurrentWallClockIso();
    static String addOneHourToIso(const String& startIso);
    static String formatShortDateFromIso(const String& iso, bool includeTime);
    static String escapeJsonString(const String& input);
};
