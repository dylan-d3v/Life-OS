#pragma once

#include <Arduino.h>
#include "audio_player.h"
#include "nvs_manager.h"
#include "oled_display.h"

/**
 * =============================================================================
 * Celebration Service - Motor Modular de Festividades y Cumpleaños (ESP32)
 * =============================================================================
 * Arquitectura extensible para celebrar fechas especiales y comandos festivos
 * con animaciones fluidas (~25 FPS en Core 1) en la pantalla OLED 128x64 y
 * sintetizador polifónico de 2 voces (Core 0, partituras en PROGMEM = 0 RAM).
 *
 * Fase 1 (activa): Año Nuevo ("FELIZ AÑO NUEVO <AÑO>" + "El Año Viejo" ~30 s).
 * Fase 2 (reservada): Navidad, Carnaval y Cumpleaños ("Cumpleaños de <Nombre>").
 */
enum class CelebrationType {
    NONE = 0,
    NEW_YEAR = 1,
    CHRISTMAS = 2,
    CARNIVAL = 3,
    BIRTHDAY = 4
};

class CelebrationService {
public:
    CelebrationService();
    ~CelebrationService();

    /**
     * Detecta si la transcripción de voz corresponde al saludo "Feliz año nuevo"
     * sin interferir con comandos productivos de Kev (tareas, notas, eventos, etc.).
     * Calcula automáticamente el año destino (en diciembre devuelve año+1, p. ej. 2027).
     */
    static bool detectNewYearVoiceCommand(const String& transcription, int& outTargetYear);

    /**
     * Verifica si el reloj RTC acaba de marcar el cambio al 1 de enero (00:00..00:02)
     * y ese año todavía no ha sido celebrado automáticamente según NVS (`ny_year`).
     */
    static bool shouldTriggerMidnightNewYear(NvsManager& nvs, int& outTargetYear);

    /**
     * Ejecuta la animación completa de 30 segundos de Año Nuevo:
     *  - Cuenta regresiva animada 3 -> 2 -> 1 -> ¡BOOM!
     *  - Fuegos artificiales + confeti + banner "FELIZ AÑO NUEVO <targetYear>"
     *  - Melodía alegre polifónica de "El Año Viejo" (Tony Camargo) en paralelo (<= 45% vol).
     *  - Cancelación opcional manteniendo pulsado el botón PTT > 500 ms.
     */
    void playNewYearShow(int targetYear,
                         OledDisplay& oled,
                         AudioPlayer& player,
                         uint8_t pttPin);

private:
    static int resolveSmartNewYearTarget(const String& normalizedText);
};
