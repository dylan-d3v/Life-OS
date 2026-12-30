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

// Definiciones de las 5 herramientas de creación de Kev almacenadas en Flash (PROGMEM = 0 bytes RAM)
static const char KEV_TOOLS_JSON[] PROGMEM = R"JSON([
  {
    "type": "function",
    "function": {
      "name": "create_task",
      "description": "Crea una nueva tarea o pendiente en Life-OS con prioridad y fecha limite opcional.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo conciso y claro de la tarea."},
          "notes": {"type": "string", "description": "Detalles o contexto adicional."},
          "priority": {"type": "integer", "enum": [1, 2, 3, 4], "description": "1=Baja, 2=Media, 3=Alta, 4=Urgente."},
          "due_date": {"type": "string", "description": "Fecha y hora limite ISO 8601 (ej: 2026-12-26T18:00:00Z)."}
        },
        "required": ["title"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "create_note",
      "description": "Guarda una nota, apunte, idea o recordatorio de texto con etiquetas opcionales.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo o tema principal de la nota."},
          "content": {"type": "string", "description": "Cuerpo completo de la nota o apunte."},
          "tags": {"type": "array", "items": {"type": "string"}, "description": "Etiquetas tematicas."},
          "is_pinned": {"type": "boolean", "description": "Si la nota debe fijarse al inicio."}
        },
        "required": ["title"]
      }
    }
  },
  {
    "type": "function",
    "function": {
      "name": "create_calendar_event",
      "description": "Programa una cita, reunion o evento en el calendario con fecha de inicio, fin y ubicacion.",
      "parameters": {
        "type": "object",
        "properties": {
          "title": {"type": "string", "description": "Titulo o motivo del evento."},
          "start_time": {"type": "string", "description": "Fecha y hora de inicio ISO 8601 (ej: 2026-12-26T15:00:00Z)."},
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
      "name": "log_finance",
      "description": "Registra un gasto, ingreso o transferencia financiera.",
      "parameters": {
        "type": "object",
        "properties": {
          "type": {"type": "string", "enum": ["expense", "income", "transfer"]},
          "amount": {"type": "number", "description": "Monto numerico positivo (ej: 12.50)."},
          "currency": {"type": "string", "description": "Codigo de divisa (por defecto USD)."},
          "category": {"type": "string", "description": "Categoria (Alimentacion, Transporte, Servicios, Salud, Ocio, Salario, General)."},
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
      "name": "create_project",
      "description": "Crea un nuevo proyecto o meta personal.",
      "parameters": {
        "type": "object",
        "properties": {
          "name": {"type": "string", "description": "Nombre del proyecto."},
          "description": {"type": "string", "description": "Objetivo o alcance."},
          "color_hex": {"type": "string", "description": "Color hex (ej: #0284C7)."},
          "status": {"type": "string", "enum": ["active", "paused", "completed", "archived"]}
        },
        "required": ["name"]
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
      _preferGeminiDefault(false),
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
    return "2026-01-01T09:00:00Z";
}

String KevAutonomousService::addOneHourToIso(const String& startIso) {
    int y = 2026, mo = 1, d = 1, h = 9, mi = 0, s = 0;
    if (sscanf(startIso.c_str(), "%d-%d-%dT%d:%d:%d", &y, &mo, &d, &h, &mi, &s) >= 3) {
        struct tm t = {};
        t.tm_year = y - 1900;
        t.tm_mon = mo - 1;
        t.tm_mday = d;
        t.tm_hour = h + 1;
        t.tm_min = mi;
        t.tm_sec = s;
        t.tm_isdst = -1;
        mktime(&t);
        char buf[24];
        snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
                 t.tm_year + 1900, t.tm_mon + 1, t.tm_mday,
                 t.tm_hour, t.tm_min, t.tm_sec);
        return String(buf);
    }
    return startIso;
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

String KevAutonomousService::buildSystemPromptWithClock() {
    struct tm t;
    char dateBuf[16] = "2026-12-25";
    char timeBuf[12] = "12:00:00";
    const char* weekday = "Viernes";

    if (OledDisplay::getCurrentTime(t)) {
        snprintf(dateBuf, sizeof(dateBuf), "%04d-%02d-%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday);
        snprintf(timeBuf, sizeof(timeBuf), "%02d:%02d:%02d", t.tm_hour, t.tm_min, t.tm_sec);
        if (t.tm_wday >= 0 && t.tm_wday < 7) {
            weekday = WEEKDAYS_ES[t.tm_wday];
        }
    }

    String prompt = "Eres Kev, asistente de productividad de Life-OS. Interpreta la orden de voz del usuario e invoca de inmediato la herramienta adecuada sin preambulos. ";
    prompt += "FECHA Y HORA LOCAL ACTUAL: ";
    prompt += dateBuf;
    prompt += " (";
    prompt += weekday;
    prompt += ") ";
    prompt += timeBuf;
    prompt += ". REGLAS: ";
    prompt += "1) Usa create_task para tareas/pendientes/recordatorios; create_note para apuntes/ideas/notas; create_calendar_event para citas/reuniones con fecha u hora; log_finance para gastos/ingresos/compras con monto positivo; create_project para proyectos o metas. ";
    prompt += "2) Resuelve 'hoy', 'manana' y dias de la semana usando la fecha local actual y emite ISO 8601 con sufijo Z manteniendo exactamente la hora local dicha por el usuario (ej. si dice 3pm emite T15:00:00Z). ";
    prompt += "3) En eventos sin hora usa T09:00:00Z o is_all_day=true. ";
    prompt += "4) En finanzas clasifica en Alimentacion, Transporte, Servicios, Salud, Ocio, Educacion, Salario o General. ";
    prompt += "5) Si es solo un saludo sin accion, responde en maximo 15 palabras en espanol.";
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
    Serial.printf("[KEV-LLM] Consultando %s (%s) [Heap libre: %u KB]...\n",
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
        ? ",\"tool_choice\":\"auto\",\"temperature\":0.0,\"max_tokens\":250,\"extra_body\":{\"google\":{\"thinking_config\":{\"thinking_budget\":0}}}}"
        : ",\"tool_choice\":\"auto\",\"temperature\":0.1,\"max_tokens\":300}";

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

    // 2. Transmitir herramientas desde Flash (PROGMEM) en bloques de 512 bytes (0 RAM extra)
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

    // Código de estado HTTP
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

    // Leer cuerpo completo (manejando Transfer-Encoding: chunked si Groq lo envía)
    String body = "";
    body.reserve(1536);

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
            client.readStringUntil('\n'); // CRLF tras cada chunk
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

    // Filtro de ArduinoJson para extraer solo tool_calls y content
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

    // 1. Campos sensibles cifrados exactos de TaskItem.toEncryptedFieldsMap()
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

    // 2. Fila exacta para tabla `tasks`
    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["status"] = "todo";
    row["priority"] = priority;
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
    outResult.oledSummary = "Tarea: " + title + (shortDue.length() > 0 ? (" (" + shortDue + ")") : "");
    outResult.ttsMessage = "Tarea registrada: " + title + ".";
    return true;
}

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

    // 1. Campos sensibles cifrados exactos de NoteItem.toEncryptedFieldsMap()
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

    // 2. Fila exacta para tabla `notes`
    JsonDocument row;
    row["id"] = CryptoService::generateUuidV4();
    row["user_id"] = _supabase->getUserId();
    row["is_pinned"] = isPinned;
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
    outResult.oledSummary = "Nota: " + title;
    outResult.ttsMessage = "Nota guardada: " + title + ".";
    return true;
}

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

    // 1. Campos sensibles cifrados exactos de CalendarEventItem.toEncryptedFieldsMap()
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

    // 2. Fila exacta para tabla `calendar_events`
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

    // 1. Campos sensibles cifrados exactos de FinanceTransactionItem.toEncryptedFieldsMap()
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

    // 2. Fila exacta para tabla `finance_transactions`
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

bool KevAutonomousService::handleCreateProject(const String& argsJson, AutonomousKevResult& outResult) {
    JsonDocument args;
    if (deserializeJson(args, argsJson)) {
        outResult.error = "Argumentos inválidos para create_project";
        return false;
    }

    String name = args["name"] | "";
    name.trim();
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

    // 1. Campos sensibles cifrados exactos de ProjectItem.toEncryptedFieldsMap()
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

    // 2. Fila exacta para tabla `projects`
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

bool KevAutonomousService::dispatchToolCall(const String& toolName,
                                            const String& argsJson,
                                            AutonomousKevResult& outResult) {
    if (toolName == "create_task") {
        return handleCreateTask(argsJson, outResult);
    } else if (toolName == "create_note") {
        return handleCreateNote(argsJson, outResult);
    } else if (toolName == "create_calendar_event") {
        return handleCreateCalendarEvent(argsJson, outResult);
    } else if (toolName == "log_finance") {
        return handleLogFinance(argsJson, outResult);
    } else if (toolName == "create_project") {
        return handleCreateProject(argsJson, outResult);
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

    // Sin tool call: respuesta conversacional corta de Kev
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
