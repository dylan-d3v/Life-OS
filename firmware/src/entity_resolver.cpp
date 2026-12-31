#include "entity_resolver.h"
#include <string.h>

static const char* const SPANISH_STOP_WORDS[] = {
    "el", "la", "los", "las", "un", "una", "unos", "unas",
    "de", "del", "a", "al", "en", "para", "por", "con",
    "mi", "mis", "tu", "tus", "su", "sus", "que", "y", "o"
};
static constexpr size_t SPANISH_STOP_WORDS_COUNT =
    sizeof(SPANISH_STOP_WORDS) / sizeof(SPANISH_STOP_WORDS[0]);

bool EntityResolver::isSpanishStopWord(const String& token) {
    for (size_t i = 0; i < SPANISH_STOP_WORDS_COUNT; i++) {
        if (token.equals(SPANISH_STOP_WORDS[i])) {
            return true;
        }
    }
    return false;
}

String EntityResolver::normalize(const String& text) {
    if (text.isEmpty()) {
        return "";
    }

    String out;
    out.reserve(text.length());

    bool lastWasSpace = true;
    const size_t n = text.length();

    for (size_t i = 0; i < n; i++) {
        uint8_t c = (uint8_t)text[i];
        char mapped = 0;

        // Secuencias UTF-8 de 2 bytes para caracteres latinos en español (0xC3 0x80..0xBF)
        if (c == 0xC3 && (i + 1) < n) {
            uint8_t next = (uint8_t)text[i + 1];
            i++; // Consumir segundo byte
            switch (next) {
                case 0xA1: case 0x81: case 0xA0: case 0x80: case 0xA4: case 0x84:
                    mapped = 'a'; break; // á Á à À ä Ä
                case 0xA9: case 0x89: case 0xA8: case 0x88: case 0xAB: case 0x8B:
                    mapped = 'e'; break; // é É è È ë Ë
                case 0xAD: case 0x8D: case 0xAC: case 0x8C: case 0xAF: case 0x8F:
                    mapped = 'i'; break; // í Í ì Ì ï Ï
                case 0xB3: case 0x93: case 0xB2: case 0x92: case 0xB6: case 0x96:
                    mapped = 'o'; break; // ó Ó ò Ò ö Ö
                case 0xBA: case 0x9A: case 0xB9: case 0x99: case 0xBC: case 0x9C:
                    mapped = 'u'; break; // ú Ú ù Ù ü Ü
                case 0xB1: case 0x91:
                    mapped = 'n'; break; // ñ Ñ
                default:
                    mapped = ' '; break;
            }
        } else if (c >= 'A' && c <= 'Z') {
            mapped = (char)(c + ('a' - 'A'));
        } else if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            mapped = (char)c;
        } else {
            mapped = ' ';
        }

        if (mapped == ' ') {
            if (!lastWasSpace) {
                out += ' ';
                lastWasSpace = true;
            }
        } else {
            out += mapped;
            lastWasSpace = false;
        }
    }

    out.trim();
    return out;
}

String EntityResolver::stripGenericEntityPrefix(const String& normalizedText) {
    static const char* const PREFIXES[] = {
        "el proyecto ", "proyecto ",
        "la tarea ", "tarea ",
        "la nota ", "nota ",
        "el evento ", "evento ",
        "la reunion ", "reunion ",
        "la cita ", "cita "
    };

    for (size_t i = 0; i < sizeof(PREFIXES) / sizeof(PREFIXES[0]); i++) {
        size_t pLen = strlen(PREFIXES[i]);
        if (normalizedText.length() > pLen && normalizedText.startsWith(PREFIXES[i])) {
            String stripped = normalizedText.substring(pLen);
            stripped.trim();
            if (!stripped.isEmpty()) {
                return stripped;
            }
        }
    }
    return normalizedText;
}

int EntityResolver::levenshteinDistance(const char* s1, size_t len1, const char* s2, size_t len2) {
    constexpr size_t MAX_LEN = 96;
    if (len1 > MAX_LEN) len1 = MAX_LEN;
    if (len2 > MAX_LEN) len2 = MAX_LEN;

    if (len1 == 0) return (int)len2;
    if (len2 == 0) return (int)len1;
    if (len1 == len2 && strncmp(s1, s2, len1) == 0) return 0;

    uint8_t v0[MAX_LEN + 1];
    uint8_t v1[MAX_LEN + 1];

    for (size_t j = 0; j <= len2; j++) {
        v0[j] = (uint8_t)j;
    }

    for (size_t i = 0; i < len1; i++) {
        v1[0] = (uint8_t)(i + 1);
        for (size_t j = 0; j < len2; j++) {
            uint8_t cost = (s1[i] == s2[j]) ? 0 : 1;
            uint8_t delCost = (uint8_t)(v0[j + 1] + 1);
            uint8_t insCost = (uint8_t)(v1[j] + 1);
            uint8_t subCost = (uint8_t)(v0[j] + cost);

            uint8_t best = (delCost < insCost) ? delCost : insCost;
            if (subCost < best) best = subCost;
            v1[j + 1] = best;
        }
        memcpy(v0, v1, len2 + 1);
    }

    return (int)v0[len2];
}

int EntityResolver::extractTokens(const String& normalized, String outTokens[], int maxTokens) {
    if (normalized.isEmpty() || maxTokens <= 0) {
        return 0;
    }

    int count = 0;
    int start = 0;
    const int len = (int)normalized.length();

    while (start < len && count < maxTokens) {
        int spaceIdx = normalized.indexOf(' ', start);
        if (spaceIdx < 0) {
            spaceIdx = len;
        }
        String tok = normalized.substring(start, spaceIdx);
        tok.trim();
        if (!tok.isEmpty() && !isSpanishStopWord(tok)) {
            outTokens[count++] = tok;
        }
        start = spaceIdx + 1;
    }

    // Si todos los tokens eran stop-words cortas, usar tokens sin filtrar
    if (count == 0) {
        start = 0;
        while (start < len && count < maxTokens) {
            int spaceIdx = normalized.indexOf(' ', start);
            if (spaceIdx < 0) spaceIdx = len;
            String tok = normalized.substring(start, spaceIdx);
            tok.trim();
            if (!tok.isEmpty()) {
                outTokens[count++] = tok;
            }
            start = spaceIdx + 1;
        }
    }

    return count;
}

float EntityResolver::computeScore(const String& query, const String& candidateTitle) {
    String normQuery = stripGenericEntityPrefix(normalize(query));
    String normTitle = stripGenericEntityPrefix(normalize(candidateTitle));

    if (normQuery.isEmpty() || normTitle.isEmpty()) {
        return 0.0f;
    }

    // 1. Coincidencia exacta (100.0)
    if (normQuery.equals(normTitle)) {
        return 100.0f;
    }

    // 2. Coincidencia por prefijo (85.0 / 82.0)
    if (normTitle.startsWith(normQuery) && normQuery.length() >= 3) {
        return 85.0f;
    }
    if (normQuery.startsWith(normTitle) && normTitle.length() >= 3) {
        return 82.0f;
    }

    // 3. Contención de subcadena (70.0 / 68.0)
    if (normQuery.length() >= 4 && normTitle.indexOf(normQuery) >= 0) {
        return 70.0f;
    }
    if (normTitle.length() >= 4 && normQuery.indexOf(normTitle) >= 0) {
        return 68.0f;
    }

    // 4. Similitud global de Levenshtein (para variaciones ortográficas/plurales ej. "Finanza" vs "Finanzas")
    size_t maxLen = (normQuery.length() > normTitle.length()) ? normQuery.length() : normTitle.length();
    int globalDist = levenshteinDistance(
        normQuery.c_str(), normQuery.length(),
        normTitle.c_str(), normTitle.length()
    );
    float globalSimilarity = 1.0f - ((float)globalDist / (float)maxLen);
    float bestFuzzyGlobal = 0.0f;
    if (globalSimilarity >= 0.74f) {
        // Escala 0.74..1.00 -> 60.0..86.0 puntos (alta confianza de parecido)
        bestFuzzyGlobal = 60.0f + ((globalSimilarity - 0.74f) * 100.0f);
        if (bestFuzzyGlobal > 86.0f) bestFuzzyGlobal = 86.0f;
    }

    // 5. Intersección de palabras clave con tolerancia a error tipográfico leve por token (40.0 .. 68.0)
    constexpr int MAX_TOKENS = 12;
    String qTokens[MAX_TOKENS];
    String tTokens[MAX_TOKENS];
    int qCount = extractTokens(normQuery, qTokens, MAX_TOKENS);
    int tCount = extractTokens(normTitle, tTokens, MAX_TOKENS);

    float tokenScore = 0.0f;
    if (qCount > 0 && tCount > 0) {
        int matches = 0;
        for (int qi = 0; qi < qCount; qi++) {
            bool matched = false;
            for (int ti = 0; ti < tCount; ti++) {
                if (qTokens[qi].equals(tTokens[ti])) {
                    matched = true;
                    break;
                }
                if (qTokens[qi].length() >= 4 && tTokens[ti].length() >= 4) {
                    int d = levenshteinDistance(
                        qTokens[qi].c_str(), qTokens[qi].length(),
                        tTokens[ti].c_str(), tTokens[ti].length()
                    );
                    if (d <= 1) {
                        matched = true;
                        break;
                    }
                }
            }
            if (matched) {
                matches++;
            }
        }

        if (matches > 0) {
            float qCov = (float)matches / (float)qCount;
            float tCov = (float)matches / (float)tCount;
            float harmonic = (2.0f * qCov * tCov) / (qCov + tCov);
            tokenScore = 40.0f + (harmonic * 28.0f);
            if (tokenScore > 68.0f) tokenScore = 68.0f;
        }
    }

    return (bestFuzzyGlobal > tokenScore) ? bestFuzzyGlobal : tokenScore;
}
