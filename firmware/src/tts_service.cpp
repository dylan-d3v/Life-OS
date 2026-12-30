#include "tts_service.h"
#include <WiFiClientSecure.h>
#include <mbedtls/base64.h>

static const char* GEMINI_TTS_HOST = "generativelanguage.googleapis.com";
static const uint16_t GEMINI_TTS_PORT = 443;

TtsService::TtsService()
    : _ttsEndpointUrl(""),
      _geminiApiKey(""),
      _geminiModel("gemini-2.5-flash-preview-tts"),
      _geminiVoice("Kore"),
      _lastHttpCode(0),
      _lastError("") {
}

TtsService::~TtsService() {
}

void TtsService::configure(const String& ttsEndpointUrl) {
    _ttsEndpointUrl = ttsEndpointUrl;
}

void TtsService::configureGemini(const String& geminiApiKey, const String& model, const String& voice) {
    _geminiApiKey = geminiApiKey;
    _geminiApiKey.trim();
    if (model.length() > 0) {
        _geminiModel = model;
    }
    if (voice.length() > 0) {
        _geminiVoice = voice;
    }
}

void TtsService::setVoice(const String& voice) {
    String clean = voice;
    clean.trim();
    if (clean.length() > 0) {
        _geminiVoice = clean;
    }
}

String TtsService::escapeJson(const String& str) {
    String out;
    out.reserve(str.length() + 8);
    for (size_t i = 0; i < str.length(); i++) {
        char c = str[i];
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += " "; break;
            case '\r': break;
            case '\t': out += " "; break;
            default:
                if ((uint8_t)c >= 0x20) out += c;
                break;
        }
    }
    return out;
}

// Lector auxiliar que deshace HTTP Transfer-Encoding: chunked al vuelo con 0 bytes de heap
struct StreamReaderState {
    WiFiClientSecure* client;
    bool chunked;
    long chunkRemaining;
    bool eof;
    unsigned long deadlineMs;

    int readRawByte() {
        while (millis() < deadlineMs) {
            if (client->available()) {
                return client->read();
            }
            if (!client->connected()) {
                eof = true;
                return -1;
            }
            delay(1);
        }
        eof = true;
        return -1;
    }

    int readByte() {
        if (eof) return -1;
        if (!chunked) {
            return readRawByte();
        }

        while (chunkRemaining == 0) {
            // Leer tamaño hexadecimal del próximo chunk
            String hexLine = "";
            while (millis() < deadlineMs) {
                int c = readRawByte();
                if (c < 0) return -1;
                if (c == '\n') break;
                if (c != '\r') hexLine += (char)c;
            }
            hexLine.trim();
            if (hexLine.isEmpty()) continue;
            int semi = hexLine.indexOf(';');
            if (semi >= 0) hexLine = hexLine.substring(0, semi);
            chunkRemaining = strtol(hexLine.c_str(), nullptr, 16);
            if (chunkRemaining <= 0) {
                eof = true;
                return -1;
            }
        }

        int b = readRawByte();
        if (b < 0) return -1;
        chunkRemaining--;
        if (chunkRemaining == 0) {
            // Consumir CRLF final del chunk
            int r1 = readRawByte();
            if (r1 == '\r') readRawByte();
        }
        return b;
    }
};

bool TtsService::speakGeminiStream(const String& text, AudioPlayer* player) {
    _lastHttpCode = 0;
    _lastError = "";

    if (text.isEmpty() || player == nullptr || !player->isInitialized()) {
        _lastError = "Texto vacío o reproductor no inicializado";
        return false;
    }

    if (!hasGeminiConfigured()) {
        _lastError = "GEMINI_DEFAULT_API_KEY no configurada";
        return false;
    }

    Serial.printf("[TTS-GEMINI] Sintetizando en streaming (%s, 24kHz PCM): \"%s\" (Heap: %u KB)\n",
                  _geminiModel.c_str(), text.c_str(), (unsigned int)(ESP.getFreeHeap() / 1024));

    WiFiClientSecure client;
    client.setInsecure();
    client.setTimeout(10);

    if (!client.connect(GEMINI_TTS_HOST, GEMINI_TTS_PORT)) {
        _lastError = "Error conectando TLS con generativelanguage.googleapis.com";
        Serial.printf("[TTS-GEMINI] %s\n", _lastError.c_str());
        return false;
    }

    String path = "/v1beta/models/" + _geminiModel + ":streamGenerateContent?alt=sse";
    String payload = "{\"contents\":[{\"parts\":[{\"text\":\"Di en español de forma breve y natural: " +
                     escapeJson(text) +
                     "\"}]}],\"generationConfig\":{\"responseModalities\":[\"AUDIO\"],\"speechConfig\":{\"voiceConfig\":{\"prebuiltVoiceConfig\":{\"voiceName\":\"" +
                     _geminiVoice + "\"}}}}}";

    client.printf("POST %s HTTP/1.1\r\n", path.c_str());
    client.printf("Host: %s\r\n", GEMINI_TTS_HOST);
    client.printf("x-goog-api-key: %s\r\n", _geminiApiKey.c_str());
    client.println(F("Content-Type: application/json"));
    client.println(F("Accept: text/event-stream"));
    client.printf("Content-Length: %u\r\n", (unsigned int)payload.length());
    client.println(F("Connection: close"));
    client.println();
    client.print(payload);
    client.flush();

    // Esperar cabeceras HTTP
    unsigned long waitStart = millis();
    while (client.connected() && !client.available()) {
        if (millis() - waitStart > 10000) {
            _lastError = "Timeout esperando inicio de Gemini TTS";
            Serial.printf("[TTS-GEMINI] %s\n", _lastError.c_str());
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
        String lower = line;
        lower.toLowerCase();
        if (lower.indexOf("transfer-encoding: chunked") >= 0) {
            isChunked = true;
        }
        line.trim();
        if (line.isEmpty()) break;
    }

    if (_lastHttpCode != 200) {
        String errBody = "";
        while (client.available() && errBody.length() < 200) {
            errBody += (char)client.read();
        }
        client.stop();
        _lastError = "Error Gemini TTS HTTP " + String(_lastHttpCode) + ": " + errBody;
        Serial.printf("[TTS-GEMINI] %s\n", _lastError.c_str());
        return false;
    }

    // Configurar reloj I2S a 24 kHz exactos para el audio/L16 PCM de Gemini TTS
    player->setSampleRate(24000);

    StreamReaderState reader;
    reader.client = &client;
    reader.chunked = isChunked;
    reader.chunkRemaining = 0;
    reader.eof = false;
    reader.deadlineMs = millis() + 20000; // Máx 20 s para toda la locución

    // Parser SSE zero-copy: busca `"inlineData"` / `"audio/L16"` y luego `"data": "`
    // y decodifica Base64 en lotes de 256 chars -> 192 bytes PCM (96 muestras) directo al I2S.
    char b64Batch[256];
    size_t b64Len = 0;
    uint8_t decodedBuf[200]; // 192 bytes + margen para 1 byte impar arrastrado
    bool hasCarryByte = false;
    uint8_t carryByte = 0;
    size_t totalPcmBytesPlayed = 0;

    char window[33];
    memset(window, 0, sizeof(window));
    bool sawAudioInEvent = false;
    bool inBase64Data = false;

    auto flushBase64Batch = [&]() {
        if (b64Len == 0) return;
        size_t outLen = 0;
        uint8_t* dst = hasCarryByte ? (decodedBuf + 1) : decodedBuf;
        int ret = mbedtls_base64_decode(dst, sizeof(decodedBuf) - 1, &outLen,
                                        (const unsigned char*)b64Batch, b64Len);
        b64Len = 0;
        if (ret != 0 || outLen == 0) return;

        size_t totalBytes = outLen + (hasCarryByte ? 1 : 0);
        if (hasCarryByte) {
            decodedBuf[0] = carryByte;
            hasCarryByte = false;
        }

        if (totalBytes % 2 != 0) {
            carryByte = decodedBuf[totalBytes - 1];
            hasCarryByte = true;
            totalBytes--;
        }

        if (totalBytes >= 2) {
            player->playMonoPcm16Chunk((const int16_t*)decodedBuf, totalBytes / 2);
            totalPcmBytesPlayed += totalBytes;
        }
    };

    while (!reader.eof) {
        int ch = reader.readByte();
        if (ch < 0) break;
        char c = (char)ch;

        if (inBase64Data) {
            if (c == '\"') {
                flushBase64Batch();
                inBase64Data = false;
                sawAudioInEvent = false;
                continue;
            }
            if (c != '\r' && c != '\n' && c != ' ') {
                b64Batch[b64Len++] = c;
                if (b64Len == sizeof(b64Batch)) {
                    flushBase64Batch();
                }
            }
            continue;
        }

        if (c == '\n') {
            sawAudioInEvent = false;
            memset(window, 0, sizeof(window));
            continue;
        }

        memmove(window, window + 1, 31);
        window[31] = c;
        window[32] = '\0';

        if (!sawAudioInEvent && (strstr(window, "audio/L16") != nullptr ||
                                 strstr(window, "audio/l16") != nullptr ||
                                 strstr(window, "\"inlineData\"") != nullptr)) {
            sawAudioInEvent = true;
        }

        if (sawAudioInEvent && (strstr(window, "\"data\":\"") != nullptr ||
                                strstr(window, "\"data\": \"") != nullptr)) {
            inBase64Data = true;
            b64Len = 0;
        }
    }

    if (b64Len > 0) {
        flushBase64Batch();
    }

    client.stop();
    player->finishStream();

    if (totalPcmBytesPlayed == 0) {
        _lastError = "Gemini TTS no devolvió fragmentos de audio PCM";
        Serial.printf("[TTS-GEMINI] %s\n", _lastError.c_str());
        return false;
    }

    Serial.printf("[TTS-GEMINI] Locución completada (%u bytes PCM reproducidos).\n",
                  (unsigned int)totalPcmBytesPlayed);
    return true;
}

String TtsService::urlEncode(const String& str) {
    String encoded = "";
    char c;
    char code0;
    char code1;
    for (size_t i = 0; i < str.length(); i++) {
        c = str.charAt(i);
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
            encoded += c;
        } else if (c == ' ') {
            encoded += "%20";
        } else {
            code0 = (c >> 4) & 0xF;
            code1 = c & 0xF;
            encoded += '%';
            encoded += (char)(code0 > 9 ? code0 - 10 + 'A' : code0 + '0');
            encoded += (char)(code1 > 9 ? code1 - 10 + 'A' : code1 + '0');
        }
    }
    return encoded;
}

bool TtsService::speakText(const String& text, AudioPlayer* player) {
    _lastHttpCode = 0;
    _lastError = "";

    if (text.isEmpty() || player == nullptr) {
        _lastError = "Texto vacío o reproductor nulo";
        return false;
    }

    if (_ttsEndpointUrl.isEmpty()) {
        _lastError = "URL de TTS no configurada";
        return false;
    }

    String fullUrl = _ttsEndpointUrl;
    if (fullUrl.indexOf('?') == -1) {
        fullUrl += "?text=" + urlEncode(text);
    } else {
        fullUrl += "&text=" + urlEncode(text);
    }

    Serial.printf("[TTS] Solicitando síntesis de voz a: %s\n", fullUrl.c_str());

    HTTPClient http;
    http.begin(fullUrl);
    http.setTimeout(HTTP_REQUEST_TIMEOUT_MS);

    _lastHttpCode = http.GET();
    if (_lastHttpCode != HTTP_CODE_OK) {
        _lastError = "Error HTTP " + String(_lastHttpCode) + ": " + http.errorToString(_lastHttpCode);
        Serial.printf("[TTS] %s\n", _lastError.c_str());
        http.end();
        return false;
    }

    int contentLength = http.getSize();
    Serial.printf("[TTS] Audio recibido (%d bytes). Reproduciendo...\n", contentLength);

    if (contentLength > 44 && contentLength < 350000) {
        uint8_t* buffer = nullptr;
        if (psramFound()) {
            buffer = (uint8_t*)ps_malloc(contentLength);
        } else {
            buffer = (uint8_t*)malloc(contentLength);
        }

        if (buffer != nullptr) {
            WiFiClient* stream = http.getStreamPtr();
            int bytesRead = 0;
            unsigned long startTime = millis();

            while (http.connected() && bytesRead < contentLength && (millis() - startTime < HTTP_REQUEST_TIMEOUT_MS)) {
                size_t avail = stream->available();
                if (avail > 0) {
                    size_t toRead = (contentLength - bytesRead < (int)avail) ? (contentLength - bytesRead) : avail;
                    int readNow = stream->readBytes(buffer + bytesRead, toRead);
                    bytesRead += readNow;
                }
                delay(1);
            }

            http.end();
            bool playOk = player->playWav(buffer, bytesRead);
            free(buffer);
            return playOk;
        }
    }

    // Fallback: Si no hay suficiente RAM continua, streaming por chunks
    WiFiClient* stream = http.getStreamPtr();
    const size_t chunkSize = 512;
    uint8_t chunkBuffer[chunkSize];

    // Saltar cabecera WAV básica (primeros 44 bytes)
    if (stream->available() >= 44) {
        stream->readBytes(chunkBuffer, 44);
    }

    while (http.connected() && (stream->available() > 0 || http.getSize() > 0)) {
        size_t avail = stream->available();
        if (avail > 0) {
            size_t toRead = (avail < chunkSize) ? avail : chunkSize;
            int readBytes = stream->readBytes(chunkBuffer, toRead);
            if (readBytes > 0) {
                player->playChunk(chunkBuffer, readBytes);
            }
        }
        delay(1);
    }

    http.end();
    return true;
}

