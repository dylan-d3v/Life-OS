#pragma once

#include <Arduino.h>
#include "crypto_service.h"
#include "entity_resolver.h"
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

struct ResolvedEntityRow {
    String id;
    String matchedTitle;
    String plainRowColumnsJson;
    String decryptedPayloadJson;
    float score;
};

/**
 * =============================================================================
 * Kev Autonomous Service - Paridad 100% (14 Tools CRUD E2EE + Briefings)
 * =============================================================================
 * 1. Envía la transcripción de voz primero a Google Gemini (`gemini-3.6-flash`,
 *    mismo motor primario que la app Life-OS) con las 14 herramientas en Flash
 *    (`PROGMEM`, 0 bytes RAM), y fallback automático bidireccional hacia Groq
 *    (`openai/gpt-oss-20b`).
 * 2. Resuelve localmente nombres cifrados E2EE (`project_name`, `query`) mediante
 *    descarga streaming `< 4 KB RAM` + `CryptoService` + `EntityResolver`.
 *    Si el usuario menciona un proyecto para una tarea/nota:
 *      - Si se parece bastante a uno existente (`score >= 60.0`), lo vincula a ese proyecto.
 *      - Si no existe ninguno parecido, crea automáticamente el nuevo proyecto y lo vincula.
 * 3. Ejecuta las 14 acciones CRUD + `query_summary` contra Supabase PostgREST.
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
     * Actualiza en caliente la política remota de enrutamiento LLM (Gemini vs Groq,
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
     * Indica si el modo 100% autónomo tiene al menos un LLM (Gemini o Groq) + Crypto + Supabase listos.
     */
    bool isReady() const;

    /**
     * Ejecuta el flujo completo: LLM Tool Call (14 tools, con Fallback) -> E2EE -> Supabase REST.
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

    // Buscadores Zero-Knowledge E2EE en streaming (< 4 KB RAM)
    bool findBestEncryptedEntity(const char* table,
                                 const String& selectCols,
                                 const String& query,
                                 const char* titleFieldKey,
                                 ResolvedEntityRow& outMatch,
                                 float minScore = EntityResolver::DEFAULT_MIN_SCORE);

    bool resolveOrCreateProjectByName(const String& requestedProjectName,
                                      String& outProjectId,
                                      String& outProjectName,
                                      bool& outWasAutoCreated,
                                      String& outError);

    // 14 Handlers con paridad total respecto a `KevActionDispatcher` (Flutter)
    bool handleCreateTask(const String& argsJson, AutonomousKevResult& outResult);
    bool handleUpdateTask(const String& argsJson, AutonomousKevResult& outResult);
    bool handleDeleteTask(const String& argsJson, AutonomousKevResult& outResult);

    bool handleCreateNote(const String& argsJson, AutonomousKevResult& outResult);
    bool handleUpdateNote(const String& argsJson, AutonomousKevResult& outResult);
    bool handleDeleteNote(const String& argsJson, AutonomousKevResult& outResult);

    bool handleCreateProject(const String& argsJson, AutonomousKevResult& outResult);
    bool handleUpdateProject(const String& argsJson, AutonomousKevResult& outResult);
    bool handleDeleteProject(const String& argsJson, AutonomousKevResult& outResult);

    bool handleCreateCalendarEvent(const String& argsJson, AutonomousKevResult& outResult);
    bool handleUpdateCalendarEvent(const String& argsJson, AutonomousKevResult& outResult);
    bool handleDeleteCalendarEvent(const String& argsJson, AutonomousKevResult& outResult);

    bool handleLogFinance(const String& argsJson, AutonomousKevResult& outResult);
    bool handleQuerySummary(const String& argsJson, AutonomousKevResult& outResult);

    bool softDeleteEntityByQuery(const char* table,
                                 const char* titleFieldKey,
                                 const char* entityLabelSingular,
                                 bool feminineGender,
                                 const char* actionName,
                                 const String& argsJson,
                                 AutonomousKevResult& outResult);

    static String cleanRequestedProjectDisplayName(const String& rawName);
    static String buildSystemPromptWithClock();
    static String getCurrentWallClockIso();
    static bool parseIsoToEpoch(const String& iso, time_t& outEpoch);
    static String addSecondsToIso(const String& startIso, long deltaSeconds);
    static String addOneHourToIso(const String& startIso);
    static String formatShortDateFromIso(const String& iso, bool includeTime);
    static String escapeJsonString(const String& input);
};
