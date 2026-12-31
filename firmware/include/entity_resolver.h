#pragma once

#include <Arduino.h>

/**
 * =============================================================================
 * Entity Resolver - Motor Local Zero-Knowledge de Coincidencia Difusa (C++)
 * =============================================================================
 * Port exacto a C++ de `life_os/lib/features/ai/data/local_entity_resolver.dart`
 * optimizado para ESP32 clásico sin PSRAM:
 *  - Normaliza UTF-8 en español (áéíóúüñÁÉÍÓÚÜÑ -> aeiouun), minúsculas y signos.
 *  - Filtra stop-words comunes en español y prefijos redundantes ("proyecto ", etc.).
 *  - Evalúa coincidencia exacta, prefijo, subcadena, intersección de tokens y
 *    distancia de Levenshtein con memoria estática en pila (< 256 bytes stack).
 */
class EntityResolver {
public:
    static constexpr float DEFAULT_MIN_SCORE = 40.0f;
    static constexpr float PROJECT_HIGH_SIMILARITY_SCORE = 60.0f;

    /**
     * Normaliza texto UTF-8 en español a minúsculas ASCII alfanuméricas
     * separadas por un solo espacio.
     */
    static String normalize(const String& text);

    /**
     * Limpia prefijos genéricos de categoría ("proyecto ", "tarea ", "nota ", "evento ")
     * cuando el usuario o el LLM los incluye junto al nombre propio.
     */
    static String stripGenericEntityPrefix(const String& normalizedText);

    /**
     * Distancia de edición de Levenshtein acotada a 96 caracteres (0 heap allocs).
     */
    static int levenshteinDistance(const char* s1, size_t len1, const char* s2, size_t len2);

    /**
     * Puntaje de similitud [0.0 .. 100.0] entre `query` y `candidateTitle`.
     * - >= 60.0f: Alta similitud (ideal para vincular a un proyecto existente muy parecido).
     * - >= 40.0f: Coincidencia válida general para búsqueda de tareas/notas/eventos.
     */
    static float computeScore(const String& query, const String& candidateTitle);

private:
    static bool isSpanishStopWord(const String& token);
    static int extractTokens(const String& normalized, String outTokens[], int maxTokens);
};
