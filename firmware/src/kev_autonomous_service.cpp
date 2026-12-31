#include "kev_autonomous_service.h"
#include <ArduinoJson.h>
#include <WiFiClientSecure.h>
#include <time.h>
#include "config.h"
#include "oled_display.h"

static const char* GROQ_LLM_HOST = "api.groq.com";
static const uint16_t GROQ_LLM_PORT = 443;
static const char* GROQ_LLM_PATH = "/openai/v1/chat/completions";

static const char* GEMINI_LLM_HOST = "generativelanguage.googleapis.com";
static const uint16_t GEMINI_LLM_PORT = 443;
static const char* GEMINI_LLM_PATH = "/v1beta/openai/chat/completions";

// =============================================================================
// Catálogo completo de las 14 herramientas de Kev (paridad 100% con Flutter)
// Almacenado íntegramente en memoria Flash (PROGMEM = 0 bytes de consumo en RAM)
// =============================================================================
static const char KEV_TOOLS_JSON[] PROGMEM = R"JSON([
  {
    "type": "function",
    "function": {
      "name": "create_task",
      "description": "Crea una nueva tarea o pendiente en Life-OS con prioridad, fecha limite y asignacion opcional a un proyecto.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo conciso y claro de la tarea."},
          "notes": {"type": "string", "description": "Detalles, contexto o pasos adicionales."},
          "priority": {"type": "integer", "enum": [1, 2, 3, 4], "description": "1=Baja, 2=Media (defecto), 3=Alta, 4=Urgente."},
          "due_date": {"type": "string", "description": "Fecha y hora limite ISO 8601 (ej: 2026-12-31T18:00:00Z)."},
          "project_name": {"type": "string", "description": "Nombre del proyecto al que pertenece la tarea si se menciona."}
        },
        "required": ["title"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "update_task",
      "description": "Actualiza una tarea existente (completar/reabrir, prioridad, fecha limite, renombrar, notas o asignar/mover a un proyecto) buscandola por su titulo.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o palabras clave de la tarea existente a modificar."},
          "is_completed": {"type": "boolean", "description": "true para marcar como completada/hecha, false para reabrir."},
          "priority": {"type": "integer", "enum": [1, 2, 3, 4], "description": "Nuevo nivel de prioridad: 1=Baja, 2=Media, 3=Alta, 4=Urgente."},
          "due_date": {"type": "string", "description": "Nueva fecha limite en ISO 8601."},
          "new_title": {"type": "string", "description": "Nuevo titulo si se solicita renombrar la tarea."},
          "notes": {"type": "string", "description": "Nuevos detalles o notas adicionales."},
          "project_name": {"type": "string", "description": "Nombre del proyecto al que se desea asignar o mover la tarea."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "delete_task",
      "description": "Elimina una tarea existente buscandola por su titulo o termino clave.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o palabras clave de la tarea a eliminar."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "create_note",
      "description": "Guarda un apunte, idea o nota personal con etiquetas y proyecto opcional.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo o tema principal de la nota."},
          "content": {"type": "string", "description": "Cuerpo completo de la nota o apunte."},
          "tags": {"type": "array", "items": {"type": "string"}, "description": "Lista de etiquetas tematicas."},
          "is_pinned": {"type": "boolean", "description": "Si la nota debe fijarse al inicio."},
          "project_name": {"type": "string", "description": "Nombre del proyecto al que se asocia la nota si se menciona."}
        },
        "required": ["title"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "update_note",
      "description": "Modifica una nota existente (fijar, archivar, renombrar, anexar contenido o vincular a un proyecto) buscandola por titulo.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o palabras clave de la nota existente a modificar."},
          "is_pinned": {"type": "boolean", "description": "true para fijar al inicio, false para desfijar."},
          "is_archived": {"type": "boolean", "description": "true para archivar la nota."},
          "new_title": {"type": "string", "description": "Nuevo titulo si se solicita renombrar."},
          "append_content": {"type": "string", "description": "Texto a anexar al final del contenido existente."},
          "project_name": {"type": "string", "description": "Nombre del proyecto al que se desea vincular o mover la nota."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "delete_note",
      "description": "Elimina una nota existente buscandola por su titulo o tema.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o palabras clave de la nota a eliminar."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "create_project",
      "description": "Crea un nuevo proyecto o meta que agrupara tareas y notas relacionadas.",
      "parameters": {
        "type": "object",
        "properties": {
          "name": {"type": "string", "description": "Nombre representativo del proyecto."},
          "description": {"type": "string", "description": "Objetivo general o alcance del proyecto."},
          "color_hex": {"type": "string", "description": "Color hexadecimal distintivo (ej: #0284C7, #10B981)."},
          "status": {"type": "string", "enum": ["active", "paused", "completed", "archived"]}
        },
        "required": ["name"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "update_project",
      "description": "Actualiza el estado, color, descripcion o nombre de un proyecto existente buscandolo por su nombre.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Nombre o termino clave del proyecto a modificar."},
          "status": {"type": "string", "enum": ["active", "paused", "completed", "archived"]},
          "color_hex": {"type": "string", "description": "Nuevo color hexadecimal (ej: #10B981)."},
          "description": {"type": "string", "description": "Nueva descripcion u objetivo del proyecto."},
          "new_name": {"type": "string", "description": "Nuevo nombre si se solicita renombrar el proyecto."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "delete_project",
      "description": "Elimina un proyecto existente buscandolo por su nombre.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Nombre del proyecto a eliminar."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "create_calendar_event",
      "description": "Programa una cita, reunion o evento en la agenda con fecha de inicio, fin y ubicacion.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo o motivo del evento."},
          "start_time": {"type": "string", "description": "Fecha y hora de inicio ISO 8601 (ej: 2026-12-30T15:00:00Z)."},
          "end_time": {"type": "string", "description": "Fecha y hora de fin ISO 8601."},
          "is_all_day": {"type": "boolean", "description": "True si dura todo el dia."},
          "location": {"type": "string", "description": "Ubicacion fisica o enlace."},
          "category": {"type": "string", "enum": ["Personal", "Trabajo", "Estudios", "Salud", "Otro"]},
          "description": {"type": "string", "description": "Detalles adicionales del evento."}
        },
        "required": ["title", "start_time"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "update_calendar_event",
      "description": "Reprograma o actualiza un evento de calendario existente (fecha/hora, ubicacion, categoria o titulo) buscandolo por titulo.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o motivo del evento existente a modificar."},
          "new_start_time": {"type": "string", "description": "Nueva fecha y hora de inicio ISO 8601."},
          "new_end_time": {"type": "string", "description": "Nueva fecha y hora de fin ISO 8601."},
          "location": {"type": "string", "description": "Nueva ubicacion o enlace."},
          "category": {"type": "string", "enum": ["Personal", "Trabajo", "Estudios", "Salud", "Otro"]},
          "is_all_day": {"type": "boolean", "description": "Si pasa a ser evento de todo el dia."},
          "new_title": {"type": "string", "description": "Nuevo titulo o motivo del evento."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "delete_calendar_event",
      "description": "Cancela o elimina un evento de calendario buscandolo por su titulo o motivo.",
      "parameters": {
        "type": "object",
        "properties": {
          "query": {"type": "string", "description": "Titulo o motivo del evento a cancelar o eliminar."}
        },
        "required": ["query"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "log_finance",
      "description": "Registra un movimiento financiero privado (gasto, ingreso o transferencia).",
      "parameters": {
        "type": "object",
        "properties": {
          "type": {"type": "string", "enum": ["expense", "income", "transfer"]},
          "amount": {"type": "number", "description": "Monto numerico positivo (ej: 12.50)."},
          "currency": {"type": "string", "description": "Codigo de divisa (por defecto USD)."},
          "category": {"type": "string", "description": "Categoria (Alimentacion, Transporte, Servicios, Salud, Ocio, Educacion, Salario, General)."},
          "notes": {"type": "string", "description": "Concepto o detalle del movimiento."},
          "transaction_date": {"type": "string", "description": "Fecha ISO 8601."}
        },
        "required": ["type", "amount"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "query_summary",
      "description": "Consulta un resumen inteligente del dia, tareas pendientes o balance financiero.",
      "parameters": {
        "type": "object",
        "properties": {
          "query_topic": {"type": "string", "enum": ["daily_briefing", "tasks_summary", "finance_summary"]},
          "target_date": {"type": "string", "description": "Fecha de referencia en ISO 8601."}
        }
      }
    }
  }
])JSON";

static const char* WEEKDAYS_ES[7] = {
    "Domingo", "Lunes", "Martes", "Miercoles", "Jueves", "Viernes", "Sabado"
};

KevAutonomousService::KevAutonomousService()
    : _model("openai/gpt-oss-20b"),
      _geminiModel("gemini-3.6-flash"),
      _preferGeminiDefault(true),
      _fallbackEnabled(true),
      _crypto(nullptr),
      _supabase(nullptr),
      _lastHttpCode(0),
      _lastError("") {
}

KevAutonomousService::~KevAutonomousService() {
}

void KevAutonomousService::configure(const String& groqApiKey,
                                     CryptoService* crypto,
                                     SupabaseClientService* supabase,
                                     const String& model) {
    _groqApiKey = groqApiKey;
    _groqApiKey.trim();
    _crypto = crypto;
    _supabase = supabase;
    if (model.length() > 0) {
        _model = model;
    }
}

void KevAutonomousService::configureFallbackGemini(const String& geminiApiKey,
                                                   const String& model) {
    _geminiApiKey = geminiApiKey;
    _geminiApiKey.trim();
    if (model.length() > 0) {
        _geminiModel = model;
    }
}

void KevAutonomousService::setRoutingPolicy(bool preferGeminiDefault,
                                            bool fallbackEnabled,
                                            const String& groqModel,
                                            const String& geminiModel) {
    _preferGeminiDefault = preferGeminiDefault;
    _fallbackEnabled = fallbackEnabled;
    String gm = groqModel;
    gm.trim();
    if (gm.length() > 0) {
        _model = gm;
    }
    String gmm = geminiModel;
    gmm.trim();
    if (gmm.length() > 0) {
        _geminiModel = gmm;
    }
}

bool KevAutonomousService::isReady() const {
    bool hasAnyLlm = (_groqApiKey.length() > 10) || (_geminiApiKey.length() > 15);
    return hasAnyLlm &&
           _crypto != nullptr && _crypto->isReady() &&
           _supabase != nullptr && _supabase->isConfigured();
}

String KevAutonomousService::escapeJsonString(const String& input) {
    String out;
    out.reserve(input.length() + 16);
    for (size_t i = 0; i < input.length(); i++) {
        char c = input[i];
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if ((uint8_t)c >= 0x20) {
                    out += c;
                }
                break;
        }
    }
    return out;
}

String KevAutonomousService::getCurrentWallClockIso() {
    struct tm t;
    if (OledDisplay::getCurrentTime(t)) {
        char buf[24];
        snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
                 t.tm_year + 1900, t.tm_mon + 1, t.tm_mday,
                 t.tm_hour, t.tm_min, t.tm_sec);
        return String(buf);
    }
    return "2026-12-30T09:00:00Z";
}

bool KevAutonomousService::parseIsoToEpoch(const String& iso, time_t& outEpoch) {
    int y = 0, mo = 0, d = 0, h = 0, mi = 0, s = 0;
    int parsed = sscanf(iso.c_str(), "%d-%d-%dT%d:%d:%d", &y, &mo, &d, &h, &mi, &s);
    if (parsed < 3 || y < 2000 || mo < 1 || mo > 12 || d < 1 || d > 31) {
        return false;
    }
    struct tm t = {};
    t.tm_year = y - 1900;
    t.tm_mon = mo - 1;
    t.tm_mday = d;
    t.tm_hour = (parsed >= 4) ? h : 0;
    t.tm_min = (parsed >= 5) ? mi : 0;
    t.tm_sec = (parsed >= 6) ? s : 0;
    t.tm_isdst = -1;
    time_t ep = mktime(&t);
    if (ep <= 0) {
        return false;
    }
    outEpoch = ep;
    return true;
}

String KevAutonomousService::addSecondsToIso(const String& startIso, long deltaSeconds) {
    time_t ep = 0;
    if (!parseIsoToEpoch(startIso, ep)) {
        return startIso;
    }
    ep += deltaSeconds;
    struct tm t = {};
    localtime_r(&ep, &t);
    char buf[24];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
             t.tm_year + 1900, t.tm_mon + 1, t.tm_mday,
             t.tm_hour, t.tm_min, t.tm_sec);
    return String(buf);
}

String KevAutonomousService::addOneHourToIso(const String& startIso) {
    return addSecondsToIso(startIso, 3600L);
}

String KevAutonomousService::formatShortDateFromIso(const String& iso, bool includeTime) {
    int y = 0, mo = 0, d = 0, h = 0, mi = 0;
    int parsed = sscanf(iso.c_str(), "%d-%d-%dT%d:%d", &y, &mo, &d, &h, &mi);
    if (parsed < 3) {
        return "";
    }
    char buf[20];
    if (includeTime && parsed >= 5) {
        snprintf(buf, sizeof(buf), "%02d/%02d %02d:%02d", d, mo, h, mi);
    } else {
        snprintf(buf, sizeof(buf), "%02d/%02d", d, mo);
    }
    return String(buf);
}

String KevAutonomousService::cleanRequestedProjectDisplayName(const String& rawName) {
    String clean = rawName;
    clean.trim();
    String lower = clean;
    lower.toLowerCase();

    static const char* const PREFIXES[] = {
        "el proyecto ", "proyecto ", "al proyecto ", "del proyecto "
    };
    for (size_t i = 0; i < sizeof(PREFIXES) / sizeof(PREFIXES[0]); i++) {
        size_t len = strlen(PREFIXES[i]);
        if (clean.length() > len && lower.startsWith(PREFIXES[i])) {
            clean = clean.substring(len);
            clean.trim();
            break;
        }
    }

    // Quitar comillas envolventes si el LLM las incluyó
    while (clean.length() >= 2 &&
           ((clean.startsWith("\"") && clean.endsWith("\"")) ||
            (clean.startsWith("'") && clean.endsWith("'")))) {
        clean = clean.substring(1, clean.length() - 1);
        clean.trim();
    }
    return clean;
}

String KevAutonomousService::buildSystemPromptWithClock() {
    struct tm t;
    char dateBuf[16] = "2026-12-30";
    char timeBuf[12] = "12:00:00";
    const char* weekday = "Miercoles";

    if (OledDisplay::getCurrentTime(t)) {
        snprintf(dateBuf, sizeof(dateBuf), "%04d-%02d-%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday);
        snprintf(timeBuf, sizeof(timeBuf), "%02d:%02d:%02d", t.tm_hour, t.tm_min, t.tm_sec);
        if (t.tm_wday >= 0 && t.tm_wday < 7) {
            weekday = WEEKDAYS_ES[t.tm_wday];
        }
    }

    String prompt = "Eres Kev, asistente personal de productividad de Life-OS. Interpreta la orden de voz e invoca de inmediato la herramienta exacta sin pedir confirmacion. ";
    prompt += "FECHA Y HORA LOCAL ACTUAL: ";
    prompt += dateBuf;
    prompt += " (";
    prompt += weekday;
    prompt += ") ";
    prompt += timeBuf;
    prompt += ". REGLAS: ";
    prompt += "1) CREAR: create_task (tareas/pendientes, incluye project_name si el usuario menciona un proyecto), create_note (notas/apuntes, incluye project_name si aplica), create_project (proyectos nuevos), create_calendar_event (citas/reuniones), log_finance (gastos/ingresos con monto positivo). ";
    prompt += "2) EDITAR O VINCULAR A PROYECTO: Si el usuario pide completar, cambiar prioridad/fecha, renombrar o asignar/mover una tarea existente a un proyecto, usa update_task con query y project_name. Igual usa update_note, update_project o update_calendar_event para modificar registros existentes. ";
    prompt += "3) ELIMINAR/CANCELAR: Usa delete_task, delete_note, delete_project o delete_calendar_event con query. ";
    prompt += "4) CONSULTAS Y RESUMENES: Si pregunta que tiene hoy, cuantas tareas pendientes tiene o su resumen/balance financiero, usa query_summary (daily_briefing, tasks_summary o finance_summary). ";
    prompt += "5) FECHAS: Resuelve 'hoy', 'manana' y dias de la semana usando la fecha local actual y emite ISO 8601 con sufijo Z conservando la hora local exacta dicha por el usuario (ej. 3pm -> T15:00:00Z). ";
    prompt += "6) Si es solo conversacion sin accion de base de datos, responde en espanol natural en maximo 18 palabras.";
    return prompt;
}

bool KevAutonomousService::callOpenAiCompatibleLlm(const char* host,
                                                   uint16_t port,
                                                   const char* path,
                                                   const String& apiKey,
                                                   const String& model,
                                                   bool isGeminiEndpoint,
                                                   const String& userText,
                                                   String& outToolName,
                                                   String& outToolArgsJson,
                                                   String& outTextReply) {
    outToolName = "";
    outToolArgsJson = "";
    outTextReply = "";
    _lastHttpCode = 0;
    _lastError = "";

    const char* providerTag = isGeminiEndpoint ? "Gemini" : "Groq";
    Serial.printf("[KEV-LLM] Consultando %s (%s) [14 tools PROGMEM | Heap libre: %u KB]...\n",
                  providerTag, model.c_str(), (unsigned int)(ESP.getFreeHeap() / 1024));

    WiFiClientSecure client;
    client.setInsecure();
    client.setTimeout(HTTP_REQUEST_TIMEOUT_MS / 1000);

    if (!client.connect(host, port)) {
        _lastError = String("Error conectando TLS con ") + host;
        Serial.printf("[KEV-LLM] %s\n", _lastError.c_str());
        return false;
    }

    String sysPrompt = buildSystemPromptWithClock();
    String prefix = "{\"model\":\"" + model + "\",\"messages\":[{\"role\":\"system\",\"content\":\"" +
                    escapeJsonString(sysPrompt) + "\"},{\"role\":\"user\",\"content\":\"" +
                    escapeJsonString(userText) + "\"}],\"tools\":";
    const char* suffix = isGeminiEndpoint
        ? ",\"tool_choice\":\"auto\",\"temperature\":0.0,\"max_tokens\":400,\"extra_body\":{\"google\":{\"thinking_config\":{\"thinking_budget\":0}}}}"
        : ",\"tool_choice\":\"auto\",\"temperature\":0.1,\"max_tokens\":400}";

    size_t toolsLen = strlen_P(KEV_TOOLS_JSON);
    size_t totalLen = prefix.length() + toolsLen + strlen(suffix);

    client.printf("POST %s HTTP/1.1\r\n", path);
    client.printf("Host: %s\r\n", host);
    client.printf("Authorization: Bearer %s\r\n", apiKey.c_str());
    client.println(F("Content-Type: application/json"));
    client.printf("Content-Length: %u\r\n", (unsigned int)totalLen);
    client.println(F("Connection: close"));
    client.println();

    // 1. Enviar prefijo (model + messages)
    client.print(prefix);

    // 2. Transmitir las 14 herramientas desde Flash (PROGMEM) en bloques de 512 bytes (0 RAM extra)
    char chunkBuf[512];
    size_t offset = 0;
    while (offset < toolsLen) {
        size_t n = (toolsLen - offset < sizeof(chunkBuf)) ? (toolsLen - offset) : sizeof(chunkBuf);
        memcpy_P(chunkBuf, KEV_TOOLS_JSON + offset, n);
        size_t written = client.write((const uint8_t*)chunkBuf, n);
        if (written == 0) {
            _lastError = "Error de socket enviando esquema de herramientas";
            client.stop();
            return false;
        }
        offset += written;
    }

    // 3. Enviar cierre del JSON
    client.print(suffix);
    client.flush();

    // 4. Esperar respuesta HTTP
    unsigned long tStart = millis();
    while (client.connected() && !client.available()) {
        if (millis() - tStart > HTTP_REQUEST_TIMEOUT_MS) {
            _lastError = "Timeout esperando respuesta de Kev LLM";
            client.stop();
            return false;
        }
        delay(10);
    }

    String statusLine = client.readStringUntil('\n');
    int sp = statusLine.indexOf(' ');
    if (sp != -1) {
        _lastHttpCode = statusLine.substring(sp + 1, sp + 4).toInt();
    }

    bool isChunked = false;
    while (client.connected()) {
        String line = client.readStringUntil('\n');
        String lowerLine = line;
        lowerLine.toLowerCase();
        if (lowerLine.indexOf("transfer-encoding: chunked") >= 0) {
            isChunked = true;
        }
        line.trim();
        if (line.isEmpty()) {
            break;
        }
    }

    String body = "";
    body.reserve(2048);

    if (isChunked) {
        while (client.connected() || client.available()) {
            String sizeLine = client.readStringUntil('\n');
            sizeLine.trim();
            if (sizeLine.isEmpty()) continue;
            long chunkLen = strtol(sizeLine.c_str(), nullptr, 16);
            if (chunkLen <= 0) break;
            long remaining = chunkLen;
            while (remaining > 0 && (client.connected() || client.available())) {
                if (client.available()) {
                    int c = client.read();
                    if (c >= 0) {
                        body += (char)c;
                        remaining--;
                    }
                } else {
                    delay(1);
                }
            }
            client.readStringUntil('\n');
        }
    } else {
        while (client.connected() || client.available()) {
            while (client.available()) {
                body += (char)client.read();
            }
            if (!client.connected()) break;
            delay(2);
        }
    }
    client.stop();

    if (_lastHttpCode != 200) {
        _lastError = String("Error ") + providerTag + " LLM HTTP " + String(_lastHttpCode) + ": " + body.substring(0, 140);
        Serial.printf("[KEV-LLM] %s\n", _lastError.c_str());
        return false;
    }

    JsonDocument filter;
    filter["choices"][0]["message"]["content"] = true;
    filter["choices"][0]["message"]["tool_calls"][0]["function"]["name"] = true;
    filter["choices"][0]["message"]["tool_calls"][0]["function"]["arguments"] = true;

    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, body, DeserializationOption::Filter(filter));
    if (err) {
        _lastError = "Error deserializando respuesta LLM: " + String(err.c_str());
        Serial.printf("[KEV-LLM] %s\n", _lastError.c_str());
        return false;
    }

    JsonObject msg = doc["choices"][0]["message"];
    if (msg["tool_calls"].is<JsonArray>() && msg["tool_calls"].size() > 0) {
        outToolName = msg["tool_calls"][0]["function"]["name"] | "";
        outToolArgsJson = msg["tool_calls"][0]["function"]["arguments"] | "{}";
        Serial.printf("[KEV-LLM] Tool Call detectado: %s -> %s\n",
                      outToolName.c_str(), outToolArgsJson.c_str());
        return true;
    }

    outTextReply = msg["content"] | "";
    outTextReply.trim();
    Serial.printf("[KEV-LLM] Respuesta conversacional: \"%s\"\n", outTextReply.c_str());
    return true;
}

// =============================================================================
// Resolución Zero-Knowledge E2EE en Streaming (< 4 KB RAM)
// =============================================================================

bool KevAutonomousService::findBestEncryptedEntity(const char* table,
                                                   const String& selectCols,
                                                   const String& query,
                                                   const char* titleFieldKey,
                                                   ResolvedEntityRow& outMatch,
                                                   float minScore) {
    outMatch.id = "";
    outMatch.matchedTitle = "";
    outMatch.plainRowColumnsJson = "";
    outMatch.decryptedPayloadJson = "";
    outMatch.score = -1.0f;

    String cleanQuery = query;
    cleanQuery.trim();
    if (cleanQuery.isEmpty()) {
        return false;
    }

    String queryParams = "deleted_at=is.null&select=" + selectCols + "&order=updated_at.desc&limit=100";
    int scanned = 0;

    bool streamOk = _supabase->streamRows(table, queryParams, [&](JsonObject row) -> bool {
        const char* idStr = row["id"];
        const char* encStr = row["encrypted_data"];
        if (idStr == nullptr || encStr == nullptr || strlen(encStr) < 20) {
            return true;
        }

        String plainJson;
        if (!_crypto->decryptJsonPayload(String(encStr), plainJson)) {
            return true;
        }

        JsonDocument plainDoc;
        if (deserializeJson(plainDoc, plainJson)) {
            return true;
        }

        String candidateTitle = plainDoc[titleFieldKey] | "";
        candidateTitle.trim();
        if (candidateTitle.isEmpty()) {
            return true;
        }

        scanned++;
        float score = EntityResolver::computeScore(cleanQuery, candidateTitle);
        if (score > outMatch.score) {
            outMatch.score = score;
            outMatch.id = String(idStr);
            outMatch.matchedTitle = candidateTitle;
            outMatch.decryptedPayloadJson = plainJson;

            // Copiar solo las columnas no cifradas de la fila ganadora
            JsonDocument metaDoc;
            for (JsonPair kv : row) {
                if (strcmp(kv.key().c_str(), "encrypted_data") != 0) {
                    metaDoc[kv.key()] = kv.value();
                }
            }
            outMatch.plainRowColumnsJson = "";
            serializeJson(metaDoc, outMatch.plainRowColumnsJson);
        }

        // Si ya hallamos coincidencia exacta (100.0), cortar el stream de inmediato
        return (score < 99.5f);
    });

    if (!streamOk) {
        Serial.printf("[KEV-RESOLVER] Error consultando '%s': %s\n",
                      table, _supabase->getLastError().c_str());
        return false;
    }

    Serial.printf("[KEV-RESOLVER] Tabla '%s' (%d filas): query=\"%s\" -> mejor=\"%s\" (score=%.1f, min=%.1f)\n",
                  table, scanned, cleanQuery.c_str(),
                  outMatch.matchedTitle.c_str(), outMatch.score, minScore);

    return (outMatch.score >= minScore && !outMatch.id.isEmpty());
}

bool KevAutonomousService::resolveOrCreateProjectByName(const String& requestedProjectName,
                                                        String& outProjectId,
                                                        String& outProjectName,
                                                        bool& outWasAutoCreated,
                                                        String& outError) {
    outProjectId = "";
    outProjectName = "";
    outWasAutoCreated = false;
    outError = "";

    String cleanName = cleanRequestedProjectDisplayName(requestedProjectName);
    if (cleanName.isEmpty()) {
        return true; // No se solicitó ningún proyecto
    }

    ResolvedEntityRow bestProj;
    bool foundSimilar = findBestEncryptedEntity(
        "projects",
        "id,status,encrypted_data",
        cleanName,
        "name",
        bestProj,
        EntityResolver::PROJECT_HIGH_SIMILARITY_SCORE // >= 60.0f: "se parece bastante"
    );

    if (foundSimilar) {
        outProjectId = bestProj.id;
        outProjectName = bestProj.matchedTitle;
        outWasAutoCreated = false;
        return true;
    }

    // No existe ningún proyecto con nombre parecido: crearlo automáticamente con E2EE
    Serial.printf("[KEV-RESOLVER] Proyecto \"%s\" no existe aún. Creándolo automáticamente...\n",
                  cleanName.c_str());

    JsonDocument sensitive;
    sensitive["name"] = cleanName;
    sensitive["description"] = "";
    sensitive["color_hex"] = "#0284C7";
    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outError = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outError = _supabase->getLastError();
        return false;
    }

    String newId = CryptoService::generateUuidV4();
    JsonDocument row;
    row["id"] = newId;
    row["user_id"] = _supabase->getUserId();
    row["status"] = "active";
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("projects", rowJson)) {
        outError = _supabase->getLastError();
        return false;
    }

    outProjectId = newId;
    outProjectName = cleanName;
    outWasAutoCreated = true;
    return true;
}

bool KevAutonomousService::softDeleteEntityByQuery(const char* table,
                                                   const char* titleFieldKey,
                                                   const char* entityLabelSingular,
                                                   bool feminineGender,
                                                   const char* actionName,
                                                   const String& argsJson,
                                                   AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = String("Argumentos inválidos para ") + actionName;
        return false;
    }

    String query = args["query"] | "";
    query.trim();
    if (query.isEmpty()) {
        outResult.error = String("Falta el nombre de ") + entityLabelSingular + " a eliminar";
        return false;
    }

    ResolvedEntityRow match;
    if (!findBestEncryptedEntity(table, "id,encrypted_data", query, titleFieldKey, match)) {
        outResult.error = String("No encontré ") + (feminineGender ? "ninguna " : "ningún ") +
                          entityLabelSingular + " llamada " + query + ".";
        return false;
    }

    JsonDocument patch;
    patch["deleted_at"] = SupabaseClientService::getCurrentUtcIso();
    String patchJson;
    serializeJson(patch, patchJson);

    if (!_supabase->updateRowById(table, match.id, patchJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    String capLabel = String(entityLabelSingular);
    if (capLabel.length() > 0 && capLabel[0] >= 'a' && capLabel[0] <= 'z') {
        capLabel.setCharAt(0, (char)(capLabel[0] - ('a' - 'A')));
    }
    const char* deletedWord = feminineGender ? "eliminada" : "eliminado";

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = actionName;
    outResult.oledSummary = capLabel + " " + deletedWord + ": " + match.matchedTitle;
    outResult.ttsMessage = capLabel + " " + match.matchedTitle + " " + deletedWord + ".";
    return true;
}

// =============================================================================
// 1..3. TAREAS (create_task, update_task, delete_task)
// =============================================================================

bool KevAutonomousService::handleCreateTask(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para create_task";
        return false;
    }

    String title = args["title"] | "";
    title.trim();
    if (title.isEmpty()) {
        outResult.error = "Título de tarea vacío";
        return false;
    }

    String notes = args["notes"] | "";
    notes.trim();
    int priority = args["priority"] | 2;
    if (priority < 1) priority = 1;
    if (priority > 4) priority = 4;
    String dueDate = args["due_date"] | "";
    dueDate.trim();
    String requestedProject = args["project_name"] | "";
    requestedProject.trim();

    String projectId = "";
    String resolvedProjectName = "";
    bool autoCreatedProject = false;
    if (!requestedProject.isEmpty()) {
        String projErr;
        if (!resolveOrCreateProjectByName(requestedProject, projectId, resolvedProjectName, autoCreatedProject, projErr)) {
            outResult.error = projErr;
            return false;
        }
    }

    JsonDocument sensitive;
    sensitive["title"] = title;
    sensitive["notes"] = notes;
    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outResult.error = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["status"] = "todo";
    row["priority"] = priority;
    if (!projectId.isEmpty()) {
        row["project_id"] = projectId;
    }
    if (dueDate.length() >= 10) {
        row["due_date"] = dueDate;
    }
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("tasks", rowJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    String shortDue = (dueDate.length() >= 10) ? formatShortDateFromIso(dueDate, false) : "";
    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "create_task";

    if (!resolvedProjectName.isEmpty()) {
        String badge = autoCreatedProject ? ("[+" + resolvedProjectName + "]") : ("[" + resolvedProjectName + "]");
        outResult.oledSummary = "Tarea: " + title + " " + badge;
        if (autoCreatedProject) {
            outResult.ttsMessage = "Creé el proyecto " + resolvedProjectName + " y agregué la tarea " + title + ".";
        } else {
            outResult.ttsMessage = "Tarea " + title + " agregada en el proyecto " + resolvedProjectName + ".";
        }
    } else {
        outResult.oledSummary = "Tarea: " + title + (shortDue.length() > 0 ? (" (" + shortDue + ")") : "");
        outResult.ttsMessage = "Tarea registrada: " + title + ".";
    }
    return true;
}

bool KevAutonomousService::handleUpdateTask(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para update_task";
        return false;
    }

    String query = args["query"] | "";
    query.trim();
    if (query.isEmpty()) {
        outResult.error = "Falta indicar qué tarea actualizar";
        return false;
    }

    ResolvedEntityRow match;
    if (!findBestEncryptedEntity("tasks", "id,project_id,status,priority,due_date,encrypted_data", query, "title", match)) {
        outResult.error = "No encontré ninguna tarea que coincida con " + query + ".";
        return false;
    }

    // Preservar todas las claves extra cifradas (rutinas, alarmas, etc.) de TaskItem
    JsonDocument sensitiveDoc;
    deserializeJson(sensitiveDoc, match.decryptedPayloadJson);

    bool encryptedChanged = false;
    String finalTitle = match.matchedTitle;
    if (args["new_title"].is<const char*>()) {
        String nt = args["new_title"].as<String>();
        nt.trim();
        if (!nt.isEmpty()) {
            sensitiveDoc["title"] = nt;
            finalTitle = nt;
            encryptedChanged = true;
        }
    }
    if (args["notes"].is<const char*>()) {
        String nn = args["notes"].as<String>();
        nn.trim();
        sensitiveDoc["notes"] = nn;
        encryptedChanged = true;
    }

    JsonDocument patch;
    bool hasIsCompleted = args["is_completed"].is<bool>();
    bool isCompletedVal = false;
    if (hasIsCompleted) {
        isCompletedVal = args["is_completed"].as<bool>();
        patch["status"] = isCompletedVal ? "done" : "todo";
    }

    bool hasPriority = args["priority"].is<int>();
    int newPriority = 2;
    if (hasPriority) {
        newPriority = args["priority"].as<int>();
        if (newPriority < 1) newPriority = 1;
        if (newPriority > 4) newPriority = 4;
        patch["priority"] = newPriority;
    }

    String newDueDate = "";
    if (args["due_date"].is<const char*>()) {
        newDueDate = args["due_date"].as<String>();
        newDueDate.trim();
        if (newDueDate.length() >= 10) {
            patch["due_date"] = newDueDate;
        }
    }

    String requestedProject = args["project_name"] | "";
    requestedProject.trim();
    String resolvedProjectName = "";
    bool autoCreatedProject = false;
    if (!requestedProject.isEmpty()) {
        String projectId;
        String projErr;
        if (!resolveOrCreateProjectByName(requestedProject, projectId, resolvedProjectName, autoCreatedProject, projErr)) {
            outResult.error = projErr;
            return false;
        }
        if (!projectId.isEmpty()) {
            patch["project_id"] = projectId;
        }
    }

    if (encryptedChanged) {
        String plainSensitiveJson;
        serializeJson(sensitiveDoc, plainSensitiveJson);
        String encPayload;
        if (!_crypto->encryptJsonPayload(plainSensitiveJson, encPayload)) {
            outResult.error = _crypto->getLastError();
            return false;
        }
        patch["encrypted_data"] = encPayload;
    }

    if (patch.size() == 0) {
        // Si no envió campos específicos, re-sellar updated_at sin perder datos
        patch["status"] = "todo";
    }

    String patchJson;
    serializeJson(patch, patchJson);

    if (!_supabase->updateRowById("tasks", match.id, patchJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "update_task";

    if (!resolvedProjectName.isEmpty()) {
        String badge = autoCreatedProject ? ("[+" + resolvedProjectName + "]") : ("[" + resolvedProjectName + "]");
        outResult.oledSummary = "Tarea -> " + badge + ": " + finalTitle;
        if (autoCreatedProject) {
            outResult.ttsMessage = "Creé el proyecto " + resolvedProjectName + " y asigné allí la tarea " + finalTitle + ".";
        } else {
            outResult.ttsMessage = "Tarea " + finalTitle + " asignada al proyecto " + resolvedProjectName + ".";
        }
    } else if (hasIsCompleted) {
        outResult.oledSummary = (isCompletedVal ? "Completada: " : "Reabierta: ") + finalTitle;
        outResult.ttsMessage = "Tarea " + finalTitle + (isCompletedVal ? " marcada como completada." : " reabierta.");
    } else if (hasPriority) {
        outResult.oledSummary = "Prioridad P" + String(newPriority) + ": " + finalTitle;
        outResult.ttsMessage = "Prioridad de la tarea " + finalTitle + " actualizada a nivel " + String(newPriority) + ".";
    } else if (newDueDate.length() >= 10) {
        String shortDue = formatShortDateFromIso(newDueDate, false);
        outResult.oledSummary = "Tarea (" + shortDue + "): " + finalTitle;
        outResult.ttsMessage = "Fecha de la tarea " + finalTitle + " actualizada.";
    } else {
        outResult.oledSummary = "Actualizada: " + finalTitle;
        outResult.ttsMessage = "Tarea " + finalTitle + " actualizada.";
    }
    return true;
}

bool KevAutonomousService::handleDeleteTask(const String& argsJson, AutonomousKevResult& outResult) {
    return softDeleteEntityByQuery("tasks", "title", "tarea", true, "delete_task", argsJson, outResult);
}

// =============================================================================
// 4..6. NOTAS (create_note, update_note, delete_note)
// =============================================================================

bool KevAutonomousService::handleCreateNote(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para create_note";
        return false;
    }

    String title = args["title"] | "";
    String content = args["content"] | "";
    title.trim();
    content.trim();
    if (title.isEmpty() && content.isEmpty()) {
        outResult.error = "Nota vacía";
        return false;
    }
    if (title.isEmpty()) {
        title = "Nota rápida";
    }
    bool isPinned = args["is_pinned"] | false;
    String requestedProject = args["project_name"] | "";
    requestedProject.trim();

    String projectId = "";
    String resolvedProjectName = "";
    bool autoCreatedProject = false;
    if (!requestedProject.isEmpty()) {
        String projErr;
        if (!resolveOrCreateProjectByName(requestedProject, projectId, resolvedProjectName, autoCreatedProject, projErr)) {
            outResult.error = projErr;
            return false;
        }
    }

    JsonDocument sensitive;
    sensitive["title"] = title;
    sensitive["content"] = content;
    JsonArray tagsArr = sensitive["tags"].to<JsonArray>();
    if (args["tags"].is<JsonArray>()) {
        for (JsonVariant v : args["tags"].as<JsonArray>()) {
            String tag = v.as<String>();
            tag.replace("#", "");
            tag.trim();
            if (tag.length() > 0) {
                tagsArr.add(tag);
            }
        }
    }

    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outResult.error = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["is_pinned"] = isPinned;
    if (!projectId.isEmpty()) {
        row["project_id"] = projectId;
    }
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("notes", rowJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "create_note";
    if (!resolvedProjectName.isEmpty()) {
        String badge = autoCreatedProject ? ("[+" + resolvedProjectName + "]") : ("[" + resolvedProjectName + "]");
        outResult.oledSummary = "Nota: " + title + " " + badge;
        if (autoCreatedProject) {
            outResult.ttsMessage = "Creé el proyecto " + resolvedProjectName + " y guardé allí la nota " + title + ".";
        } else {
            outResult.ttsMessage = "Nota " + title + " guardada en el proyecto " + resolvedProjectName + ".";
        }
    } else {
        outResult.oledSummary = "Nota: " + title;
        outResult.ttsMessage = "Nota guardada: " + title + ".";
    }
    return true;
}

bool KevAutonomousService::handleUpdateNote(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para update_note";
        return false;
    }

    String query = args["query"] | "";
    query.trim();
    if (query.isEmpty()) {
        outResult.error = "Falta indicar qué nota modificar";
        return false;
    }

    ResolvedEntityRow match;
    if (!findBestEncryptedEntity("notes", "id,project_id,is_pinned,encrypted_data", query, "title", match)) {
        outResult.error = "No encontré ninguna nota que coincida con " + query + ".";
        return false;
    }

    // Igual que en Flutter: is_archived == true ejecuta soft-delete
    if (args["is_archived"].is<bool>() && args["is_archived"].as<bool>()) {
        JsonDocument archPatch;
        archPatch["deleted_at"] = SupabaseClientService::getCurrentUtcIso();
        String archJson;
        serializeJson(archPatch, archJson);
        if (!_supabase->updateRowById("notes", match.id, archJson)) {
            outResult.error = _supabase->getLastError();
            return false;
        }
        outResult.success = true;
        outResult.persistedToCloud = true;
        outResult.actionName = "update_note";
        outResult.oledSummary = "Nota archivada: " + match.matchedTitle;
        outResult.ttsMessage = "Nota " + match.matchedTitle + " archivada.";
        return true;
    }

    JsonDocument sensitiveDoc;
    deserializeJson(sensitiveDoc, match.decryptedPayloadJson);
    if (!sensitiveDoc["tags"].is<JsonArray>()) {
        sensitiveDoc["tags"].to<JsonArray>();
    }

    bool encryptedChanged = false;
    String finalTitle = match.matchedTitle;
    if (args["new_title"].is<const char*>()) {
        String nt = args["new_title"].as<String>();
        nt.trim();
        if (!nt.isEmpty()) {
            sensitiveDoc["title"] = nt;
            finalTitle = nt;
            encryptedChanged = true;
        }
    }

    bool appendedText = false;
    if (args["append_content"].is<const char*>()) {
        String extra = args["append_content"].as<String>();
        extra.trim();
        if (!extra.isEmpty()) {
            String prev = sensitiveDoc["content"] | "";
            sensitiveDoc["content"] = prev.isEmpty() ? extra : (prev + "\n" + extra);
            encryptedChanged = true;
            appendedText = true;
        }
    }

    JsonDocument patch;
    bool hasPinned = args["is_pinned"].is<bool>();
    bool pinnedVal = false;
    if (hasPinned) {
        pinnedVal = args["is_pinned"].as<bool>();
        patch["is_pinned"] = pinnedVal;
    }

    String requestedProject = args["project_name"] | "";
    requestedProject.trim();
    String resolvedProjectName = "";
    bool autoCreatedProject = false;
    if (!requestedProject.isEmpty()) {
        String projectId;
        String projErr;
        if (!resolveOrCreateProjectByName(requestedProject, projectId, resolvedProjectName, autoCreatedProject, projErr)) {
            outResult.error = projErr;
            return false;
        }
        if (!projectId.isEmpty()) {
            patch["project_id"] = projectId;
        }
    }

    if (encryptedChanged) {
        String plainSensitiveJson;
        serializeJson(sensitiveDoc, plainSensitiveJson);
        String encPayload;
        if (!_crypto->encryptJsonPayload(plainSensitiveJson, encPayload)) {
            outResult.error = _crypto->getLastError();
            return false;
        }
        patch["encrypted_data"] = encPayload;
    }

    if (patch.size() == 0) {
        outResult.error = "No se especificaron cambios para la nota";
        return false;
    }

    String patchJson;
    serializeJson(patch, patchJson);

    if (!_supabase->updateRowById("notes", match.id, patchJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "update_note";

    if (!resolvedProjectName.isEmpty()) {
        outResult.oledSummary = "Nota -> [" + resolvedProjectName + "]: " + finalTitle;
        outResult.ttsMessage = autoCreatedProject
            ? ("Creé el proyecto " + resolvedProjectName + " y vinculé allí la nota " + finalTitle + ".")
            : ("Nota " + finalTitle + " vinculada al proyecto " + resolvedProjectName + ".");
    } else if (hasPinned) {
        outResult.oledSummary = (pinnedVal ? "Nota fijada: " : "Nota desfijada: ") + finalTitle;
        outResult.ttsMessage = "Nota " + finalTitle + (pinnedVal ? " fijada al inicio." : " desfijada.");
    } else if (appendedText) {
        outResult.oledSummary = "Nota ampliada: " + finalTitle;
        outResult.ttsMessage = "Contenido agregado a la nota " + finalTitle + ".";
    } else {
        outResult.oledSummary = "Nota editada: " + finalTitle;
        outResult.ttsMessage = "Nota " + finalTitle + " actualizada.";
    }
    return true;
}

bool KevAutonomousService::handleDeleteNote(const String& argsJson, AutonomousKevResult& outResult) {
    return softDeleteEntityByQuery("notes", "title", "nota", true, "delete_note", argsJson, outResult);
}

// =============================================================================
// 7..9. PROYECTOS (create_project, update_project, delete_project)
// =============================================================================

bool KevAutonomousService::handleCreateProject(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para create_project";
        return false;
    }

    String name = cleanRequestedProjectDisplayName(args["name"] | "");
    if (name.isEmpty()) {
        outResult.error = "Nombre de proyecto vacío";
        return false;
    }

    String description = args["description"] | "";
    description.trim();

    String colorHex = args["color_hex"] | "#0284C7";
    colorHex.trim();
    if (colorHex.isEmpty()) colorHex = "#0284C7";

    String status = args["status"] | "active";
    status.toLowerCase();
    if (status != "active" && status != "paused" && status != "completed" && status != "archived") {
        status = "active";
    }

    JsonDocument sensitive;
    sensitive["name"] = name;
    sensitive["description"] = description;
    sensitive["color_hex"] = colorHex;

    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outResult.error = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["status"] = status;
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("projects", rowJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "create_project";
    outResult.oledSummary = "Proyecto: " + name;
    outResult.ttsMessage = "Proyecto creado: " + name + ".";
    return true;
}

bool KevAutonomousService::handleUpdateProject(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para update_project";
        return false;
    }

    String query = cleanRequestedProjectDisplayName(args["query"] | "");
    if (query.isEmpty()) {
        outResult.error = "Falta indicar qué proyecto modificar";
        return false;
    }

    ResolvedEntityRow match;
    if (!findBestEncryptedEntity("projects", "id,status,encrypted_data", query, "name", match)) {
        outResult.error = "No encontré ningún proyecto que coincida con " + query + ".";
        return false;
    }

    JsonDocument sensitiveDoc;
    deserializeJson(sensitiveDoc, match.decryptedPayloadJson);

    bool encryptedChanged = false;
    String finalName = match.matchedTitle;
    if (args["new_name"].is<const char*>()) {
        String nn = cleanRequestedProjectDisplayName(args["new_name"].as<String>());
        if (!nn.isEmpty()) {
            sensitiveDoc["name"] = nn;
            finalName = nn;
            encryptedChanged = true;
        }
    }
    if (args["description"].is<const char*>()) {
        String nd = args["description"].as<String>();
        nd.trim();
        sensitiveDoc["description"] = nd;
        encryptedChanged = true;
    }
    if (args["color_hex"].is<const char*>()) {
        String ch = args["color_hex"].as<String>();
        ch.trim();
        if (!ch.isEmpty()) {
            sensitiveDoc["color_hex"] = ch;
            encryptedChanged = true;
        }
    }

    JsonDocument patch;
    String newStatus = "";
    if (args["status"].is<const char*>()) {
        newStatus = args["status"].as<String>();
        newStatus.toLowerCase();
        if (newStatus == "active" || newStatus == "paused" || newStatus == "completed" || newStatus == "archived") {
            patch["status"] = newStatus;
        } else {
            newStatus = "";
        }
    }

    if (encryptedChanged) {
        String plainSensitiveJson;
        serializeJson(sensitiveDoc, plainSensitiveJson);
        String encPayload;
        if (!_crypto->encryptJsonPayload(plainSensitiveJson, encPayload)) {
            outResult.error = _crypto->getLastError();
            return false;
        }
        patch["encrypted_data"] = encPayload;
    }

    if (patch.size() == 0) {
        outResult.error = "No se especificaron cambios para el proyecto";
        return false;
    }

    String patchJson;
    serializeJson(patch, patchJson);

    if (!_supabase->updateRowById("projects", match.id, patchJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "update_project";
    if (!newStatus.isEmpty()) {
        const char* stEs = (newStatus == "completed") ? "completado"
                         : (newStatus == "paused") ? "pausado"
                         : (newStatus == "archived") ? "archivado" : "activo";
        outResult.oledSummary = "Proyecto (" + String(stEs) + "): " + finalName;
        outResult.ttsMessage = "Proyecto " + finalName + " marcado como " + String(stEs) + ".";
    } else {
        outResult.oledSummary = "Proyecto editado: " + finalName;
        outResult.ttsMessage = "Proyecto " + finalName + " actualizado.";
    }
    return true;
}

bool KevAutonomousService::handleDeleteProject(const String& argsJson, AutonomousKevResult& outResult) {
    return softDeleteEntityByQuery("projects", "name", "proyecto", false, "delete_project", argsJson, outResult);
}

// =============================================================================
// 10..12. AGENDA / CALENDARIO (create, update, delete)
// =============================================================================

bool KevAutonomousService::handleCreateCalendarEvent(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para create_calendar_event";
        return false;
    }

    String title = args["title"] | "";
    title.trim();
    if (title.isEmpty()) {
        outResult.error = "Título de evento vacío";
        return false;
    }

    String startTime = args["start_time"] | "";
    startTime.trim();
    if (startTime.length() < 10) {
        startTime = getCurrentWallClockIso();
    }

    String endTime = args["end_time"] | "";
    endTime.trim();
    if (endTime.length() < 10 || endTime <= startTime) {
        endTime = addOneHourToIso(startTime);
    }

    bool isAllDay = args["is_all_day"] | false;
    String location = args["location"] | "";
    String description = args["description"] | "";
    String category = args["category"] | "Personal";
    location.trim();
    description.trim();
    category.trim();
    if (category.isEmpty()) category = "Personal";

    JsonDocument sensitive;
    sensitive["title"] = title;
    sensitive["description"] = description;
    sensitive["location"] = location;
    if (category != "Personal") {
        sensitive["category"] = category;
    }

    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outResult.error = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["start_time"] = startTime;
    row["end_time"] = endTime;
    row["is_all_day"] = isAllDay;
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("calendar_events", rowJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    String whenShort = formatShortDateFromIso(startTime, !isAllDay);
    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "create_calendar_event";
    outResult.oledSummary = "Evento: " + title + (whenShort.length() > 0 ? (" " + whenShort) : "");
    outResult.ttsMessage = "Evento agendado: " + title + ".";
    return true;
}

bool KevAutonomousService::handleUpdateCalendarEvent(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para update_calendar_event";
        return false;
    }

    String query = args["query"] | "";
    query.trim();
    if (query.isEmpty()) {
        outResult.error = "Falta indicar qué evento modificar";
        return false;
    }

    ResolvedEntityRow match;
    if (!findBestEncryptedEntity("calendar_events", "id,start_time,end_time,is_all_day,encrypted_data", query, "title", match)) {
        outResult.error = "No encontré ningún evento que coincida con " + query + ".";
        return false;
    }

    JsonDocument metaDoc;
    deserializeJson(metaDoc, match.plainRowColumnsJson);
    String oldStart = metaDoc["start_time"] | "";
    String oldEnd = metaDoc["end_time"] | "";
    bool oldAllDay = metaDoc["is_all_day"] | false;

    JsonDocument sensitiveDoc;
    deserializeJson(sensitiveDoc, match.decryptedPayloadJson);

    bool encryptedChanged = false;
    String finalTitle = match.matchedTitle;
    if (args["new_title"].is<const char*>()) {
        String nt = args["new_title"].as<String>();
        nt.trim();
        if (!nt.isEmpty()) {
            sensitiveDoc["title"] = nt;
            finalTitle = nt;
            encryptedChanged = true;
        }
    }
    if (args["location"].is<const char*>()) {
        String nl = args["location"].as<String>();
        nl.trim();
        sensitiveDoc["location"] = nl;
        encryptedChanged = true;
    }
    if (args["category"].is<const char*>()) {
        String nc = args["category"].as<String>();
        nc.trim();
        if (!nc.isEmpty()) {
            sensitiveDoc["category"] = nc;
            encryptedChanged = true;
        }
    }

    JsonDocument patch;
    String newStart = args["new_start_time"] | "";
    String newEnd = args["new_end_time"] | "";
    newStart.trim();
    newEnd.trim();

    bool rescheduled = false;
    if (newStart.length() >= 10) {
        rescheduled = true;
        patch["start_time"] = newStart;
        if (newEnd.length() >= 10) {
            patch["end_time"] = newEnd;
        } else {
            // Preservar la duración original del evento (igual que KevActionDispatcher en Flutter)
            time_t tOldStart = 0, tOldEnd = 0;
            long durSec = 3600L;
            if (parseIsoToEpoch(oldStart, tOldStart) && parseIsoToEpoch(oldEnd, tOldEnd) && tOldEnd > tOldStart) {
                durSec = (long)(tOldEnd - tOldStart);
            }
            patch["end_time"] = addSecondsToIso(newStart, durSec);
        }
    } else if (newEnd.length() >= 10) {
        patch["end_time"] = newEnd;
    }

    bool finalAllDay = oldAllDay;
    if (args["is_all_day"].is<bool>()) {
        finalAllDay = args["is_all_day"].as<bool>();
        patch["is_all_day"] = finalAllDay;
    }

    if (encryptedChanged) {
        String plainSensitiveJson;
        serializeJson(sensitiveDoc, plainSensitiveJson);
        String encPayload;
        if (!_crypto->encryptJsonPayload(plainSensitiveJson, encPayload)) {
            outResult.error = _crypto->getLastError();
            return false;
        }
        patch["encrypted_data"] = encPayload;
    }

    if (patch.size() == 0) {
        outResult.error = "No se especificaron cambios para el evento";
        return false;
    }

    String patchJson;
    serializeJson(patch, patchJson);

    if (!_supabase->updateRowById("calendar_events", match.id, patchJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "update_calendar_event";
    if (rescheduled) {
        String whenShort = formatShortDateFromIso(newStart, !finalAllDay);
        outResult.oledSummary = "Reprogramado: " + finalTitle + " " + whenShort;
        outResult.ttsMessage = "Evento " + finalTitle + " reprogramado.";
    } else {
        outResult.oledSummary = "Evento editado: " + finalTitle;
        outResult.ttsMessage = "Evento " + finalTitle + " actualizado.";
    }
    return true;
}

bool KevAutonomousService::handleDeleteCalendarEvent(const String& argsJson, AutonomousKevResult& outResult) {
    return softDeleteEntityByQuery("calendar_events", "title", "evento", false, "delete_calendar_event", argsJson, outResult);
}

// =============================================================================
// 13. FINANZAS (log_finance)
// =============================================================================

bool KevAutonomousService::handleLogFinance(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para log_finance";
        return false;
    }

    double amount = args["amount"] | 0.0;
    if (amount <= 0.0) {
        outResult.error = "Monto financiero inválido";
        return false;
    }

    String type = args["type"] | "expense";
    type.toLowerCase();
    if (type != "income" && type != "transfer") {
        type = "expense";
    }

    String currency = args["currency"] | "USD";
    currency.trim();
    currency.toUpperCase();
    if (currency.isEmpty()) currency = "USD";

    String category = args["category"] | "General";
    category.trim();
    if (category.isEmpty()) category = "General";

    String notes = args["notes"] | "";
    notes.trim();

    String txDate = args["transaction_date"] | "";
    txDate.trim();
    if (txDate.length() < 10) {
        txDate = getCurrentWallClockIso();
    }

    JsonDocument sensitive;
    sensitive["amount"] = amount;
    sensitive["currency"] = currency;
    sensitive["category"] = category;
    sensitive["notes"] = notes;
    sensitive["from_account"] = nullptr;
    sensitive["to_account"] = nullptr;

    String plainSensitiveJson;
    serializeJson(sensitive, plainSensitiveJson);

    String encryptedPayload;
    if (!_crypto->encryptJsonPayload(plainSensitiveJson, encryptedPayload)) {
        outResult.error = _crypto->getLastError();
        return false;
    }

    if (!_supabase->ensureAuthenticated()) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["type"] = type;
    row["transaction_date"] = txDate;
    row["encrypted_data"] = encryptedPayload;

    String rowJson;
    serializeJson(row, rowJson);

    if (!_supabase->insertRow("finance_transactions", rowJson)) {
        outResult.error = _supabase->getLastError();
        return false;
    }

    char amtBuf[16];
    snprintf(amtBuf, sizeof(amtBuf), "%.2f", amount);
    String typeLabel = (type == "income") ? "Ingreso" : ((type == "transfer") ? "Transferencia" : "Gasto");

    outResult.success = true;
    outResult.persistedToCloud = true;
    outResult.actionName = "log_finance";
    outResult.oledSummary = typeLabel + " " + currency + " " + String(amtBuf) + " (" + category + ")";
    outResult.ttsMessage = typeLabel + " de " + String(amtBuf) + " " + currency + " registrado en " + category + ".";
    return true;
}

// =============================================================================
// 14. RESÚMENES E2EE EN STREAMING (query_summary)
// =============================================================================

bool KevAutonomousService::handleQuerySummary(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    deserializeJson(args, argsJson);

    String topic = args["query_topic"] | "daily_briefing";
    topic.trim();
    topic.toLowerCase();

    String targetIso = args["target_date"] | "";
    targetIso.trim();
    if (targetIso.length() < 10) {
        targetIso = getCurrentWallClockIso();
    }
    String targetYmd = targetIso.substring(0, 10); // YYYY-MM-DD
    String targetYm = targetIso.substring(0, 7);   // YYYY-MM

    int pendingTasks = 0;
    int urgentTasks = 0;
    String topTaskTitle = "";

    int dayEvents = 0;
    String firstEventTime = "";
    String firstEventTitle = "";

    double dayExpenses = 0.0;
    double monthExpenses = 0.0;
    double monthIncome = 0.0;

    // 1. Tareas pendientes (siempre para daily_briefing y tasks_summary)
    if (topic != "finance_summary") {
        _supabase->streamRows("tasks", "deleted_at=is.null&select=id,status,priority,encrypted_data&order=priority.desc&limit=100",
            [&](JsonObject row) -> bool {
                String st = row["status"] | "todo";
                if (st == "done") return true;
                pendingTasks++;
                int prio = row["priority"] | 2;
                if (prio >= 3) urgentTasks++;

                if (topTaskTitle.isEmpty() && row["encrypted_data"].is<const char*>()) {
                    String plain;
                    if (_crypto->decryptJsonPayload(row["encrypted_data"].as<String>(), plain)) {
                        JsonDocument d;
                        if (!deserializeJson(d, plain)) {
                            topTaskTitle = d["title"] | "";
                        }
                    }
                }
                return true;
            });
    }

    // 2. Eventos del día objetivo (para daily_briefing)
    if (topic == "daily_briefing") {
        _supabase->streamRows("calendar_events", "deleted_at=is.null&select=id,start_time,is_all_day,encrypted_data&order=start_time.asc&limit=100",
            [&](JsonObject row) -> bool {
                String st = row["start_time"] | "";
                if (!st.startsWith(targetYmd)) return true;
                dayEvents++;
                if (firstEventTitle.isEmpty() && row["encrypted_data"].is<const char*>()) {
                    String plain;
                    if (_crypto->decryptJsonPayload(row["encrypted_data"].as<String>(), plain)) {
                        JsonDocument d;
                        if (!deserializeJson(d, plain)) {
                            firstEventTitle = d["title"] | "";
                            if (st.length() >= 16) {
                                firstEventTime = st.substring(11, 16);
                            }
                        }
                    }
                }
                return true;
            });
    }

    // 3. Finanzas del día y del mes (para finance_summary y daily_briefing)
    if (topic == "finance_summary" || topic == "daily_briefing") {
        _supabase->streamRows("finance_transactions", "deleted_at=is.null&select=id,type,transaction_date,encrypted_data&order=transaction_date.desc&limit=100",
            [&](JsonObject row) -> bool {
                String txDate = row["transaction_date"] | "";
                bool isMonth = txDate.startsWith(targetYm);
                bool isDay = txDate.startsWith(targetYmd);
                if (!isMonth && !isDay) return true;

                if (!row["encrypted_data"].is<const char*>()) return true;
                String plain;
                if (!_crypto->decryptJsonPayload(row["encrypted_data"].as<String>(), plain)) return true;
                JsonDocument d;
                if (deserializeJson(d, plain)) return true;

                double amt = d["amount"] | 0.0;
                String tp = row["type"] | "expense";
                if (tp == "expense") {
                    if (isMonth) monthExpenses += amt;
                    if (isDay) dayExpenses += amt;
                } else if (tp == "income") {
                    if (isMonth) monthIncome += amt;
                }
                return true;
            });
    }

    outResult.success = true;
    outResult.persistedToCloud = false;
    outResult.actionName = "query_summary";

    if (topic == "tasks_summary") {
        outResult.oledSummary = "Tareas: " + String(pendingTasks) + " pend. (" + String(urgentTasks) + " urg.)";
        if (pendingTasks == 0) {
            outResult.ttsMessage = "No tienes tareas pendientes en este momento.";
        } else {
            outResult.ttsMessage = "Tienes " + String(pendingTasks) + " tareas pendientes, " +
                                   String(urgentTasks) + " de alta prioridad." +
                                   (topTaskTitle.isEmpty() ? "" : (" Destaca: " + topTaskTitle + "."));
        }
    } else if (topic == "finance_summary") {
        char incBuf[16], expBuf[16], balBuf[16];
        snprintf(incBuf, sizeof(incBuf), "%.2f", monthIncome);
        snprintf(expBuf, sizeof(expBuf), "%.2f", monthExpenses);
        snprintf(balBuf, sizeof(balBuf), "%.2f", monthIncome - monthExpenses);
        outResult.oledSummary = "Mes: +$" + String(incBuf) + " -$" + String(expBuf);
        outResult.ttsMessage = "Este mes llevas " + String(incBuf) + " dólares de ingresos y " +
                               String(expBuf) + " de gastos, con balance de " + String(balBuf) + " dólares.";
    } else {
        outResult.oledSummary = String(pendingTasks) + " tareas | " + String(dayEvents) + " eventos hoy";
        String taskSpeech = (pendingTasks == 0)
            ? "No tienes tareas pendientes"
            : ("Tienes " + String(pendingTasks) + " tareas pendientes, " + String(urgentTasks) + " urgentes");
        String eventSpeech = (dayEvents == 0)
            ? " y ningún evento agendado para hoy"
            : (" y " + String(dayEvents) + " eventos hoy" +
               (firstEventTitle.isEmpty() ? "" : (", empezando con " + firstEventTitle + " a las " + firstEventTime)));
        String finSpeech = "";
        if (dayExpenses > 0.0) {
            char dExpBuf[16];
            snprintf(dExpBuf, sizeof(dExpBuf), "%.2f", dayExpenses);
            finSpeech = ". Hoy registraste gastos por " + String(dExpBuf) + " dólares";
        }
        outResult.ttsMessage = taskSpeech + eventSpeech + finSpeech + ".";
    }

    return true;
}

// =============================================================================
// Enrutador de las 14 herramientas y Pipeline Principal
// =============================================================================

bool KevAutonomousService::dispatchToolCall(const String& toolName,
                                            const String& argsJson,
                                            AutonomousKevResult& outResult) {
    if (toolName == "create_task") {
        return handleCreateTask(argsJson, outResult);
    } else if (toolName == "update_task") {
        return handleUpdateTask(argsJson, outResult);
    } else if (toolName == "delete_task") {
        return handleDeleteTask(argsJson, outResult);
    } else if (toolName == "create_note") {
        return handleCreateNote(argsJson, outResult);
    } else if (toolName == "update_note") {
        return handleUpdateNote(argsJson, outResult);
    } else if (toolName == "delete_note") {
        return handleDeleteNote(argsJson, outResult);
    } else if (toolName == "create_project") {
        return handleCreateProject(argsJson, outResult);
    } else if (toolName == "update_project") {
        return handleUpdateProject(argsJson, outResult);
    } else if (toolName == "delete_project") {
        return handleDeleteProject(argsJson, outResult);
    } else if (toolName == "create_calendar_event") {
        return handleCreateCalendarEvent(argsJson, outResult);
    } else if (toolName == "update_calendar_event") {
        return handleUpdateCalendarEvent(argsJson, outResult);
    } else if (toolName == "delete_calendar_event") {
        return handleDeleteCalendarEvent(argsJson, outResult);
    } else if (toolName == "log_finance") {
        return handleLogFinance(argsJson, outResult);
    } else if (toolName == "query_summary") {
        return handleQuerySummary(argsJson, outResult);
    }

    outResult.error = "Herramienta no soportada: " + toolName;
    return false;
}

bool KevAutonomousService::processVoiceTranscription(const String& userText, AutonomousKevResult& outResult) {
    outResult.success = false;
    outResult.persistedToCloud = false;
    outResult.usedFallbackLlm = false;
    outResult.llmModelUsed = "";
    outResult.actionName = "";
    outResult.oledSummary = "";
    outResult.ttsMessage = "";
    outResult.error = "";

    if (!isReady()) {
        outResult.error = "Modo autónomo incompleto (revisar secrets.h: IA/Supabase/E2EE)";
        _lastError = outResult.error;
        return false;
    }

    String toolName;
    String toolArgsJson;
    String textReply;
    bool llmOk = false;

    const bool hasGroq = (_groqApiKey.length() > 10);
    const bool hasGemini = (_geminiApiKey.length() > 15);
    const bool tryGeminiFirst = (_preferGeminiDefault && hasGemini) || (!hasGroq && hasGemini);

    auto invokeGroq = [&]() -> bool {
        if (!hasGroq) return false;
        bool ok = callOpenAiCompatibleLlm(
            GROQ_LLM_HOST, GROQ_LLM_PORT, GROQ_LLM_PATH,
            _groqApiKey, _model, false, userText,
            toolName, toolArgsJson, textReply
        );
        if (ok) outResult.llmModelUsed = _model;
        return ok;
    };

    auto invokeGemini = [&]() -> bool {
        if (!hasGemini) return false;
        bool ok = callOpenAiCompatibleLlm(
            GEMINI_LLM_HOST, GEMINI_LLM_PORT, GEMINI_LLM_PATH,
            _geminiApiKey, _geminiModel, true, userText,
            toolName, toolArgsJson, textReply
        );
        if (ok) outResult.llmModelUsed = _geminiModel;
        return ok;
    };

    if (tryGeminiFirst) {
        llmOk = invokeGemini();
        if (!llmOk && _fallbackEnabled && hasGroq) {
            Serial.printf("[KEV-LLM] Fallback activado: Gemini falló (%s) -> Reintentando con Groq (%s)...\n",
                          _lastError.c_str(), _model.c_str());
            llmOk = invokeGroq();
            if (llmOk) outResult.usedFallbackLlm = true;
        }
    } else {
        llmOk = invokeGroq();
        if (!llmOk && _fallbackEnabled && hasGemini) {
            Serial.printf("[KEV-LLM] Fallback activado: Groq falló (%s) -> Reintentando con Gemini (%s)...\n",
                          _lastError.c_str(), _geminiModel.c_str());
            llmOk = invokeGemini();
            if (llmOk) outResult.usedFallbackLlm = true;
        }
    }

    if (!llmOk) {
        outResult.error = _lastError;
        return false;
    }

    if (toolName.length() > 0) {
        if (!dispatchToolCall(toolName, toolArgsJson, outResult)) {
            _lastError = outResult.error;
            return false;
        }
        return true;
    }

    if (textReply.length() > 0) {
        outResult.success = true;
        outResult.persistedToCloud = false;
        outResult.actionName = "conversation";
        outResult.oledSummary = textReply;
        outResult.ttsMessage = textReply;
        return true;
    }

    outResult.error = "Kev no devolvió ninguna acción ni respuesta";
    _lastError = outResult.error;
    return false;
}
