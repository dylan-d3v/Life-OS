#include "celebration_service.h"
#include <math.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include "entity_resolver.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846f
#endif

// =============================================================================
// Notas musicales en Hz (escala temperada) para el sintetizador de 2 voces
// =============================================================================
enum : uint16_t {
    N_REST = 0,
    // Bajo (octava 2 - 3)
    N_G2 = 98,  N_A2 = 110, N_B2 = 123,
    N_C3 = 131, N_D3 = 147, N_E3 = 165, N_F3 = 175, N_G3 = 196, N_A3 = 220, N_B3 = 247,
    // Melodía (octava 4 - 6)
    N_C4 = 262, N_D4 = 294, N_E4 = 330, N_F4 = 349, N_G4 = 392, N_A4 = 440, N_B4 = 494,
    N_C5 = 523, N_D5 = 587, N_E5 = 659, N_F5 = 698, N_G5 = 784, N_A5 = 880, N_B5 = 988,
    N_C6 = 1047
};

struct MusicStep {
    uint16_t melodyHz;
    uint16_t bassHz;
    uint16_t durationMs;
    uint8_t staccato; // 1 = nota picada/rítmica cumbia, 0 = nota sostenida
};

// =============================================================================
// Partitura completa (~30.2 s) almacenada en Flash (PROGMEM = 0 bytes RAM):
//   1. Cuenta regresiva 3 - 2 - 1 - ¡BOOM! (3.0 s)
//   2. Intro festiva de trompetas de "El Año Viejo" (4.2 s)
//   3. Estrofa x2: "Yo no olvido al año viejo, porque me ha dejado cosas muy buenas" (10.8 s)
//   4. Coro x2:    "Me dejó una chiva, una burra negra, una yegua blanca y una buena suegra" (10.8 s)
//   5. Gran Final de fanfarria cumbia (1.4 s)
// =============================================================================
static const MusicStep EL_ANO_VIEJO_SCORE[] PROGMEM = {
    // --- 1. CUENTA REGRESIVA (3, 2, 1, ¡BOOM! = 3000 ms) ---
    {N_C5,   N_C3,  260, 0}, {N_REST, N_REST, 540, 0}, // 3...
    {N_D5,   N_G2,  260, 0}, {N_REST, N_REST, 540, 0}, // 2...
    {N_E5,   N_G2,  260, 0}, {N_REST, N_REST, 540, 0}, // 1...
    {N_C5,   N_C3,   90, 1}, {N_E5,   N_C3,    90, 1}, // ¡BOOM! fanfarria
    {N_G5,   N_G3,   90, 1}, {N_C6,   N_C3,   330, 0},

    // --- 2. INTRO FESTIVA DE TROMPETAS ("El Año Viejo" ~4200 ms) ---
    {N_G4,   N_C3,  160, 1}, {N_C5,   N_C3,  160, 1}, {N_E5,   N_G2,  200, 1}, {N_G5,   N_G2,  240, 1},
    {N_E5,   N_C3,  180, 1}, {N_C5,   N_C3,  180, 1}, {N_D5,   N_G2,  340, 0}, {N_REST, N_G2,  140, 0},
    {N_G4,   N_G2,  160, 1}, {N_B4,   N_G2,  160, 1}, {N_D5,   N_D3,  200, 1}, {N_F5,   N_D3,  240, 1},
    {N_E5,   N_G2,  180, 1}, {N_D5,   N_G2,  180, 1}, {N_C5,   N_C3,  380, 0}, {N_G4,   N_G2,  160, 1},
    {N_C5,   N_C3,  180, 1}, {N_E5,   N_G2,  180, 1}, {N_G5,   N_C3,  240, 1}, {N_E5,   N_G2,  180, 1},
    {N_C5,   N_C3,  360, 0},

    // --- 3A. ESTROFA 1: "Yo no olvido al año viejo, porque me ha dejado cosas muy buenas" (~5400 ms) ---
    {N_E5,   N_C3,  180, 1}, {N_E5,   N_C3,  180, 1}, {N_G5,   N_G2,  240, 1}, {N_G5,   N_G2,  240, 1},
    {N_F5,   N_C3,  180, 1}, {N_E5,   N_C3,  180, 1}, {N_D5,   N_G2,  340, 0}, {N_D5,   N_D3,  220, 1},
    {N_REST, N_G2,  140, 0},
    {N_D5,   N_G2,  180, 1}, {N_D5,   N_G2,  180, 1}, {N_F5,   N_D3,  240, 1}, {N_F5,   N_D3,  240, 1},
    {N_E5,   N_G2,  180, 1}, {N_D5,   N_G2,  180, 1}, {N_C5,   N_C3,  420, 0}, {N_REST, N_G2,  180, 0},
    // Relleno alegre de metales
    {N_E5,   N_C3,  160, 1}, {N_G5,   N_G2,  180, 1}, {N_A5,   N_C3,  200, 1}, {N_G5,   N_G2,  220, 1},
    {N_E5,   N_C3,  200, 1}, {N_D5,   N_G2,  220, 1}, {N_C5,   N_C3,  280, 0}, {N_REST, N_G2,  240, 0},

    // --- 3B. ESTROFA 2 (repetición con energía ~5400 ms) ---
    {N_E5,   N_C3,  180, 1}, {N_E5,   N_C3,  180, 1}, {N_G5,   N_G2,  240, 1}, {N_G5,   N_G2,  240, 1},
    {N_F5,   N_C3,  180, 1}, {N_E5,   N_C3,  180, 1}, {N_D5,   N_G2,  340, 0}, {N_D5,   N_D3,  220, 1},
    {N_REST, N_G2,  140, 0},
    {N_D5,   N_G2,  180, 1}, {N_D5,   N_G2,  180, 1}, {N_F5,   N_D3,  240, 1}, {N_F5,   N_D3,  240, 1},
    {N_E5,   N_G2,  180, 1}, {N_D5,   N_G2,  180, 1}, {N_C5,   N_C3,  420, 0}, {N_REST, N_G2,  180, 0},
    // Llamada al coro
    {N_G4,   N_C3,  160, 1}, {N_C5,   N_C3,  180, 1}, {N_E5,   N_G2,  200, 1}, {N_G5,   N_G2,  220, 1},
    {N_G5,   N_C3,  220, 1}, {N_F5,   N_G2,  200, 1}, {N_E5,   N_C3,  280, 0}, {N_REST, N_G2,  240, 0},

    // --- 4A. CORO 1: "Me dejó una chiva, una burra negra, una yegua blanca y una buena suegra" (~5400 ms) ---
    {N_C5,   N_C3,  170, 1}, {N_E5,   N_C3,  170, 1}, {N_G5,   N_G2,  220, 1}, {N_G5,   N_G2,  220, 1},
    {N_A5,   N_F3,  260, 1}, {N_G5,   N_C3,  260, 0}, {N_REST, N_G2,  100, 0},
    {N_F5,   N_G2,  170, 1}, {N_F5,   N_G2,  170, 1}, {N_F5,   N_D3,  220, 1}, {N_G5,   N_D3,  220, 1},
    {N_F5,   N_G2,  240, 1}, {N_D5,   N_G2,  260, 0}, {N_REST, N_D3,  100, 0},
    {N_D5,   N_G2,  170, 1}, {N_D5,   N_G2,  170, 1}, {N_F5,   N_D3,  220, 1}, {N_F5,   N_D3,  220, 1},
    {N_G5,   N_G2,  240, 1}, {N_F5,   N_D3,  240, 0}, {N_REST, N_G2,  100, 0},
    {N_E5,   N_C3,  170, 1}, {N_E5,   N_C3,  170, 1}, {N_D5,   N_G2,  220, 1}, {N_D5,   N_G2,  220, 1},
    {N_C5,   N_C3,  420, 0}, {N_REST, N_G2,  160, 0},

    // --- 4B. CORO 2 (repetición festiva ~5400 ms) ---
    {N_C5,   N_C3,  170, 1}, {N_E5,   N_C3,  170, 1}, {N_G5,   N_G2,  220, 1}, {N_G5,   N_G2,  220, 1},
    {N_A5,   N_F3,  260, 1}, {N_G5,   N_C3,  260, 0}, {N_REST, N_G2,  100, 0},
    {N_F5,   N_G2,  170, 1}, {N_F5,   N_G2,  170, 1}, {N_F5,   N_D3,  220, 1}, {N_G5,   N_D3,  220, 1},
    {N_F5,   N_G2,  240, 1}, {N_D5,   N_G2,  260, 0}, {N_REST, N_D3,  100, 0},
    {N_D5,   N_G2,  170, 1}, {N_D5,   N_G2,  170, 1}, {N_F5,   N_D3,  220, 1}, {N_F5,   N_D3,  220, 1},
    {N_G5,   N_G2,  240, 1}, {N_F5,   N_D3,  240, 0}, {N_REST, N_G2,  100, 0},
    {N_E5,   N_C3,  170, 1}, {N_E5,   N_C3,  170, 1}, {N_D5,   N_G2,  220, 1}, {N_D5,   N_G2,  220, 1},
    {N_C5,   N_C3,  380, 0}, {N_G4,   N_G2,  200, 1},

    // --- 5. GRAN FINAL FESTIVO (~1400 ms) ---
    {N_C5,   N_C3,  140, 1}, {N_E5,   N_C3,  140, 1}, {N_G5,   N_G3,  160, 1},
    {N_A5,   N_F3,  160, 1}, {N_G5,   N_G3,  180, 1}, {N_C6,   N_C3,  620, 0}
};

static constexpr size_t EL_ANO_VIEJO_STEPS =
    sizeof(EL_ANO_VIEJO_SCORE) / sizeof(EL_ANO_VIEJO_SCORE[0]);

struct AudioTaskContext {
    AudioPlayer* player;
    volatile bool cancelRequested;
    volatile bool finished;
};

static void celebrationAudioTask(void* param) {
    AudioTaskContext* ctx = static_cast<AudioTaskContext*>(param);
    constexpr uint32_t SAMPLE_RATE = 16000;
    constexpr size_t CHUNK_SAMPLES = 128; // 8 ms por bloque -> respuesta inmediata a cancelación
    int16_t monoBuf[CHUNK_SAMPLES];

    float phaseMel = 0.0f;
    float phaseBass = 0.0f;

    for (size_t s = 0; s < EL_ANO_VIEJO_STEPS && !ctx->cancelRequested; s++) {
        MusicStep step;
        memcpy_P(&step, &EL_ANO_VIEJO_SCORE[s], sizeof(MusicStep));

        const size_t totalSamples = ((uint32_t)step.durationMs * SAMPLE_RATE) / 1000UL;
        const size_t activeSamples = step.staccato ? ((totalSamples * 80UL) / 100UL) : totalSamples;
        const size_t attackSamples = 80;  // 5 ms
        const size_t releaseSamples = 110; // ~7 ms fade-out suave sin clics

        const float incMel = (step.melodyHz > 0)
            ? (2.0f * M_PI * (float)step.melodyHz / (float)SAMPLE_RATE)
            : 0.0f;
        const float incBass = (step.bassHz > 0)
            ? (2.0f * M_PI * (float)step.bassHz / (float)SAMPLE_RATE)
            : 0.0f;

        size_t pos = 0;
        while (pos < totalSamples && !ctx->cancelRequested) {
            size_t n = (totalSamples - pos < CHUNK_SAMPLES) ? (totalSamples - pos) : CHUNK_SAMPLES;

            for (size_t i = 0; i < n; i++) {
                size_t idx = pos + i;
                float sampleF = 0.0f;

                if (idx < activeSamples) {
                    float env = 1.0f;
                    if (idx < attackSamples) {
                        env = (float)idx / (float)attackSamples;
                    } else if (idx + releaseSamples > activeSamples) {
                        env = (float)(activeSamples - idx) / (float)releaseSamples;
                    } else if (activeSamples > attackSamples) {
                        // Decaimiento musical sutil estilo marimba/trompeta brillante
                        float normT = (float)(idx - attackSamples) / (float)activeSamples;
                        env = 1.0f - (0.28f * normT);
                    }

                    if (incMel > 0.0f) {
                        // Timbre festivo cálido (fundamental + 2do y 3er armónico suave)
                        float mel = 0.72f * sinf(phaseMel)
                                  + 0.20f * sinf(2.0f * phaseMel)
                                  + 0.08f * sinf(3.0f * phaseMel);
                        sampleF += 0.65f * mel * env;
                        phaseMel += incMel;
                        if (phaseMel >= 2.0f * M_PI) phaseMel -= 2.0f * M_PI;
                    }

                    if (incBass > 0.0f) {
                        float bass = sinf(phaseBass);
                        sampleF += 0.30f * bass * env;
                        phaseBass += incBass;
                        if (phaseBass >= 2.0f * M_PI) phaseBass -= 2.0f * M_PI;
                    }
                }

                if (sampleF > 0.98f) sampleF = 0.98f;
                if (sampleF < -0.98f) sampleF = -0.98f;
                monoBuf[i] = (int16_t)(sampleF * 28500.0f);
            }

            ctx->player->playMonoPcm16Chunk(monoBuf, n);
            pos += n;
        }
    }

    ctx->player->finishStream();
    ctx->finished = true;
    vTaskDelete(NULL);
}

// =============================================================================
// Estructuras de física ligera en pila para Fuegos Artificiales y Confeti
// =============================================================================
struct SparkParticle {
    float x;
    float y;
    float vx;
    float vy;
    uint8_t life;
};

struct FireworkBurst {
    static constexpr uint8_t SPARK_COUNT = 12;
    SparkParticle sparks[SPARK_COUNT];
    bool active;

    void spawn(int16_t cx, int16_t cy) {
        active = true;
        for (uint8_t i = 0; i < SPARK_COUNT; i++) {
            float angle = ((float)i * (2.0f * M_PI / (float)SPARK_COUNT)) + (((float)(random(0, 20) - 10)) * 0.02f);
            float speed = 0.9f + ((float)random(4, 15) * 0.14f);
            sparks[i].x = (float)cx;
            sparks[i].y = (float)cy;
            sparks[i].vx = cosf(angle) * speed;
            sparks[i].vy = sinf(angle) * speed;
            sparks[i].life = (uint8_t)random(16, 28);
        }
    }

    void updateAndDraw(Adafruit_SSD1306& d) {
        if (!active) return;
        bool anyAlive = false;
        for (uint8_t i = 0; i < SPARK_COUNT; i++) {
            if (sparks[i].life == 0) continue;
            anyAlive = true;
            sparks[i].x += sparks[i].vx;
            sparks[i].y += sparks[i].vy;
            sparks[i].vy += 0.07f; // Gravedad suave
            sparks[i].vx *= 0.96f;
            sparks[i].life--;

            int16_t px = (int16_t)sparks[i].x;
            int16_t py = (int16_t)sparks[i].y;
            if (px >= 0 && px < OLED_SCREEN_WIDTH && py >= 0 && py < OLED_SCREEN_HEIGHT) {
                d.drawPixel(px, py, SSD1306_WHITE);
                if (sparks[i].life > 14 && (px + 1) < OLED_SCREEN_WIDTH) {
                    d.drawPixel(px + 1, py, SSD1306_WHITE);
                }
            }
        }
        if (!anyAlive) active = false;
    }
};

struct ConfettiDot {
    int16_t x;
    int16_t y;
    int8_t vy;
    uint8_t kind; // 0 = punto, 1 = estrellita '+'
};

// =============================================================================
// Implementación de CelebrationService
// =============================================================================

CelebrationService::CelebrationService() {
}

CelebrationService::~CelebrationService() {
}

int CelebrationService::resolveSmartNewYearTarget(const String& normalizedText) {
    // 1. Buscar un año explícito de 4 dígitos (2025..2099) en la frase dictada
    const int len = (int)normalizedText.length();
    for (int i = 0; i <= len - 4; i++) {
        if (normalizedText[i] == '2' && normalizedText[i + 1] == '0' &&
            isDigit(normalizedText[i + 2]) && isDigit(normalizedText[i + 3])) {
            int parsedYear = normalizedText.substring(i, i + 4).toInt();
            if (parsedYear >= 2025 && parsedYear <= 2099) {
                return parsedYear;
            }
        }
    }

    // 2. Si estamos en diciembre (mes 11 en tm_mon), mostrar el año entrante (año + 1)
    struct tm t;
    if (OledDisplay::getCurrentTime(t)) {
        int currYear = t.tm_year + 1900;
        if (t.tm_mon == 11) {
            return currYear + 1;
        }
        return currYear;
    }

    return 2027;
}

bool CelebrationService::detectNewYearVoiceCommand(const String& transcription, int& outTargetYear) {
    String norm = EntityResolver::normalize(transcription);
    if (norm.isEmpty()) {
        return false;
    }

    // Evitar falsos positivos cuando el usuario está pidiendo una acción de productividad de Kev
    static const char* const PRODUCTIVITY_GUARD_WORDS[] = {
        "tarea", "nota", "apunte", "evento", "agenda", "agendar", "reunion", "cita",
        "proyecto", "gaste", "gasto", "ingreso", "pague", "elimina", "borra", "cancela",
        "crea ", "crear ", "agrega ", "agregar ", "anota ", "anotar ", "recuerdame",
        "resumen", "pendiente", "completa", "marca "
    };
    for (size_t i = 0; i < sizeof(PRODUCTIVITY_GUARD_WORDS) / sizeof(PRODUCTIVITY_GUARD_WORDS[0]); i++) {
        if (norm.indexOf(PRODUCTIVITY_GUARD_WORDS[i]) >= 0) {
            return false;
        }
    }

    bool matched = (norm.indexOf("feliz ano nuevo") >= 0) ||
                   (norm.indexOf("prospero ano nuevo") >= 0) ||
                   (norm.indexOf("feliz 202") >= 0) ||
                   (norm.indexOf("feliz 203") >= 0);

    if (!matched) {
        return false;
    }

    outTargetYear = resolveSmartNewYearTarget(norm);
    return true;
}

bool CelebrationService::shouldTriggerMidnightNewYear(NvsManager& nvs, int& outTargetYear) {
    struct tm t;
    if (!OledDisplay::getCurrentTime(t)) {
        return false;
    }

    // 1 de enero entre 00:00 y 00:02 (ventana de tolerancia para despertar RTC)
    if (t.tm_mon == 0 && t.tm_mday == 1 && t.tm_hour == 0 && t.tm_min <= 2) {
        int currentYear = t.tm_year + 1900;
        if (currentYear > nvs.getLastCelebratedNewYear()) {
            outTargetYear = currentYear;
            return true;
        }
    }
    return false;
}

void CelebrationService::playNewYearShow(int targetYear,
                                         OledDisplay& oled,
                                         AudioPlayer& player,
                                         uint8_t pttPin) {
    Serial.printf("[CELEBRATION] Iniciando show de Feliz Año Nuevo %d (~30 s, El Año Viejo)...\n",
                  targetYear);

    if (oled.isAvailable()) {
        oled.prepareAnimationDisplay();
    }

    // Lanzar sintetizador polifónico en Core 0 mientras Core 1 anima la pantalla OLED a ~25 FPS
    AudioTaskContext audioCtx = { &player, false, false };
    TaskHandle_t audioTaskHandle = nullptr;
    if (player.isInitialized()) {
        player.setSampleRate(16000);
        BaseType_t created = xTaskCreatePinnedToCore(
            celebrationAudioTask,
            "ny_audio",
            3072,
            &audioCtx,
            2,
            &audioTaskHandle,
            0
        );
        if (created != pdPASS) {
            audioCtx.finished = true;
            Serial.println(F("[CELEBRATION] Aviso: No se pudo crear tarea de audio en Core 0."));
        }
    } else {
        audioCtx.finished = true;
    }

    // Inicializar fuegos artificiales y confeti en pila (0 heap)
    constexpr uint8_t FW_COUNT = 2;
    FireworkBurst fireworks[FW_COUNT];
    fireworks[0].active = false;
    fireworks[1].active = false;

    constexpr uint8_t CONFETTI_COUNT = 14;
    ConfettiDot confetti[CONFETTI_COUNT];
    for (uint8_t i = 0; i < CONFETTI_COUNT; i++) {
        confetti[i].x = (int16_t)random(2, OLED_SCREEN_WIDTH - 2);
        confetti[i].y = (int16_t)random(0, OLED_SCREEN_HEIGHT);
        confetti[i].vy = (int8_t)random(1, 3);
        confetti[i].kind = (i % 3 == 0) ? 1 : 0;
    }

    char yearStr[8];
    snprintf(yearStr, sizeof(yearStr), "%04d", targetYear);

    // En CP437 (activo en OledDisplay), 0xA5 es la letra mayúscula 'Ñ'
    const char* titleLine = "FELIZ A\xA5O NUEVO";

    const unsigned long startMs = millis();
    const unsigned long totalShowMs = 30200UL;
    unsigned long pttHoldStartMs = 0;
    uint32_t frameIdx = 0;
    unsigned long lastFwSpawnMs = 0;

    while (!audioCtx.cancelRequested) {
        unsigned long elapsed = millis() - startMs;
        if (elapsed >= totalShowMs && audioCtx.finished) {
            break;
        }
        if (elapsed >= (totalShowMs + 1500UL)) {
            break;
        }

        // Permitir cancelar anticipadamente manteniendo pulsado PTT > 500 ms (tras 1.2 s iniciales)
        if (elapsed > 1200UL && digitalRead(pttPin) == LOW) {
            if (pttHoldStartMs == 0) {
                pttHoldStartMs = millis();
            } else if ((millis() - pttHoldStartMs) >= 500UL) {
                Serial.println(F("[CELEBRATION] Animación detenida manualmente por el usuario (PTT)."));
                audioCtx.cancelRequested = true;
                break;
            }
        } else {
            pttHoldStartMs = 0;
        }

        if (oled.isAvailable()) {
            Adafruit_SSD1306& d = oled.getCanvas();
            d.clearDisplay();
            d.setTextColor(SSD1306_WHITE);

            if (elapsed < 2400UL) {
                // === ESCENA 1: CUENTA REGRESIVA ANIMADA 3 -> 2 -> 1 ===
                int countNum = 3 - (int)(elapsed / 800UL);
                if (countNum < 1) countNum = 1;
                unsigned long phaseMs = elapsed % 800UL;

                // Anillo expansivo rítmico alrededor del número
                int16_t radius = 12 + (int16_t)((phaseMs * 24UL) / 800UL);
                if (radius < 31) {
                    d.drawCircle(64, 32, radius, SSD1306_WHITE);
                }

                // Estrellitas parpadeantes en las esquinas
                for (uint8_t k = 0; k < 6; k++) {
                    if (((frameIdx + k) % 4) != 0) {
                        int16_t sx = (k % 2 == 0) ? (8 + k * 4) : (120 - k * 4);
                        int16_t sy = 8 + ((k * 17) % 48);
                        d.drawPixel(sx, sy, SSD1306_WHITE);
                    }
                }

                char numStr[4];
                snprintf(numStr, sizeof(numStr), "%d", countNum);
                d.setTextSize(4); // 24x32 px
                d.setCursor((OLED_SCREEN_WIDTH - 24) / 2, 16);
                d.print(numStr);

            } else if (elapsed < 3000UL) {
                // === ESCENA 2: EXPLOSIÓN "¡BOOM!" DE MEDIANOCHE ===
                unsigned long boomMs = elapsed - 2400UL;
                int16_t r1 = 6 + (int16_t)((boomMs * 56UL) / 600UL);
                int16_t r2 = (r1 > 10) ? (r1 - 10) : 2;
                d.drawCircle(64, 32, r1, SSD1306_WHITE);
                d.drawCircle(64, 32, r2, SSD1306_WHITE);

                // Rayos radiales de explosión
                for (int a = 0; a < 12; a++) {
                    float ang = (float)a * (2.0f * M_PI / 12.0f);
                    int16_t x1 = 64 + (int16_t)(cosf(ang) * (float)(r2));
                    int16_t y1 = 32 + (int16_t)(sinf(ang) * (float)(r2));
                    int16_t x2 = 64 + (int16_t)(cosf(ang) * (float)(r1 + 4));
                    int16_t y2 = 32 + (int16_t)(sinf(ang) * (float)(r1 + 4));
                    d.drawLine(x1, y1, x2, y2, SSD1306_WHITE);
                }

            } else {
                // === ESCENA 3: FUEGOS ARTIFICIALES + CONFETI + "FELIZ AÑO NUEVO <AÑO>" ===
                const bool isGrandFinale = (elapsed >= 26500UL);
                const unsigned long spawnInterval = isGrandFinale ? 420UL : 780UL;

                // Actualizar y dibujar confeti cayendo
                for (uint8_t i = 0; i < CONFETTI_COUNT; i++) {
                    confetti[i].y += confetti[i].vy;
                    if (confetti[i].y >= OLED_SCREEN_HEIGHT) {
                        confetti[i].y = 0;
                        confetti[i].x = (int16_t)random(2, OLED_SCREEN_WIDTH - 2);
                    }
                    if (confetti[i].kind == 1) {
                        d.drawPixel(confetti[i].x, confetti[i].y, SSD1306_WHITE);
                        d.drawPixel(confetti[i].x - 1, confetti[i].y, SSD1306_WHITE);
                        d.drawPixel(confetti[i].x + 1, confetti[i].y, SSD1306_WHITE);
                        d.drawPixel(confetti[i].x, confetti[i].y - 1, SSD1306_WHITE);
                        d.drawPixel(confetti[i].x, confetti[i].y + 1, SSD1306_WHITE);
                    } else {
                        d.drawPixel(confetti[i].x, confetti[i].y, SSD1306_WHITE);
                    }
                }

                // Lanzar nuevos fuegos artificiales en los bordes y esquinas visibles
                if ((millis() - lastFwSpawnMs) >= spawnInterval) {
                    lastFwSpawnMs = millis();
                    for (uint8_t f = 0; f < FW_COUNT; f++) {
                        if (!fireworks[f].active) {
                            static const int16_t FW_POS[6][2] = {
                                {14, 12}, {114, 12}, {12, 52}, {116, 52}, {32, 8}, {96, 8}
                            };
                            int slot = random(0, 6);
                            fireworks[f].spawn(FW_POS[slot][0], FW_POS[slot][1]);
                            break;
                        }
                    }
                }

                for (uint8_t f = 0; f < FW_COUNT; f++) {
                    fireworks[f].updateAndDraw(d);
                }

                // Caja central limpia para legibilidad 100% del mensaje sobre las partículas
                d.fillRoundRect(12, 10, 104, 44, 5, SSD1306_BLACK);
                d.drawRoundRect(12, 10, 104, 44, 5, SSD1306_WHITE);

                // Destellos alternados en las 4 esquinas del marco festivo
                bool sparkleToggle = ((frameIdx / 4) % 2) == 0;
                if (sparkleToggle || isGrandFinale) {
                    d.drawPixel(14, 12, SSD1306_WHITE);
                    d.drawPixel(113, 12, SSD1306_WHITE);
                    d.drawPixel(14, 51, SSD1306_WHITE);
                    d.drawPixel(113, 51, SSD1306_WHITE);
                }

                // Título "FELIZ AÑO NUEVO" (15 chars * 6 px = 90 px -> x = 19)
                d.setTextSize(1);
                d.setCursor((OLED_SCREEN_WIDTH - (15 * 6)) / 2, 15);
                d.print(titleLine);

                // Número del año nuevo en tamaño grande (TextSize 3: 4 chars * 18 px = 72 px -> x = 28)
                // Con sutil pulso vertical rítmico al compás de la cumbia (~125 BPM)
                int16_t bounceY = (((elapsed / 240UL) % 2) == 0) ? 27 : 28;
                d.setTextSize(3);
                d.setCursor((OLED_SCREEN_WIDTH - (4 * 18)) / 2, bounceY);
                d.print(yearStr);
            }

            d.display();
        }

        frameIdx++;
        delay(22); // ~25 FPS combinados con los ~18 ms de transferencia I2C a 400 kHz
    }

    // Esperar cierre limpio de la tarea de audio en Core 0 (máximo 1.2 s)
    audioCtx.cancelRequested = true;
    unsigned long waitStart = millis();
    while (!audioCtx.finished && (millis() - waitStart) < 1200UL) {
        delay(10);
    }

    if (oled.isAvailable()) {
        oled.restoreUserDisplayConfig();
    }

    Serial.printf("[CELEBRATION] Show de Año Nuevo %d finalizado (duración real: %lu ms).\n",
                  targetYear, millis() - startMs);
}
