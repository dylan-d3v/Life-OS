#pragma once

#include <Arduino.h>
#include <HTTPClient.h>
#include "config.h"
#include "audio_player.h"

/**
 * =============================================================================
 * TTS Service - Cliente de Síntesis de Voz (Text-to-Speech)
 * =============================================================================
 * Descarga y reproduce la voz sintetizada correspondiente al ttsMessage
 * devuelto por Kev, enviando los datos por streaming directo al altavoz.
 */
class TtsService {
public:
    TtsService();
    ~TtsService();

    /**
     * Configura la URL base del servicio de síntesis de voz legacy (Companion Gateway).
     */
    void configure(const String& ttsEndpointUrl);

    /**
     * Configura el modo TTS 100% autónomo usando Google Gemini TTS en streaming PCM 24 kHz.
     * @param geminiApiKey Clave de Google AI Studio (`GEMINI_API_KEY`).
     * @param model Modelo Gemini TTS (por defecto `gemini-2.5-flash-preview-tts`).
     * @param voice Nombre de voz preconstruida (por defecto `Kore`).
     */
    void configureGemini(const String& geminiApiKey,
                         const String& model = "gemini-2.5-flash-preview-tts",
                         const String& voice = "Kore");

    void setVoice(const String& voice);
    String getVoice() const { return _geminiVoice; }

    bool hasGeminiConfigured() const { return _geminiApiKey.length() > 15; }

    /**
     * Sintetiza y reproduce el texto en español vía streaming SSE PCM crudo (`audio/l16`, 16 kHz)
     * desde Gemini TTS directo hacia el MAX98357A usando <2 KB de RAM.
     */
    bool speakGeminiStream(const String& text, AudioPlayer* player);

    /**
     * Sintetiza y reproduce el texto indicado a través del endpoint legacy de TTS.
     */
    bool speakText(const String& text, AudioPlayer* player);

    int getLastHttpCode() const { return _lastHttpCode; }
    String getLastError() const { return _lastError; }

private:
    String _ttsEndpointUrl;
    String _geminiApiKey;
    String _geminiModel;
    String _geminiVoice;
    int _lastHttpCode;
    String _lastError;

    static String urlEncode(const String& str);
    static String escapeJson(const String& str);
};

