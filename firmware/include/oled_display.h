#pragma once

#include <Arduino.h>
#include <Wire.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#include <time.h>
#include "config.h"

/**
 * =============================================================================
 * OledDisplay - Interfaz Gráfica para Pantalla OLED 0.96" I2C (128x64 SSD1306)
 * =============================================================================
 * Modos visuales:
 *   1. Barra superior estilo Smartphone: Fecha y Hora arriba a la izquierda +
 *      indicadores de Wi-Fi y energía arriba a la derecha.
 *   2. Modo Activo (Espera): Mensaje claro indicando mantener presionado PTT.
 *   3. Modo Escuchando: Indicador animado y cronómetro en vivo mientras hablas.
 *   4. Modo Procesando / Resultado: Muestra estado de Kev y confirmación.
 *   5. Modo Descanso Profundo (Deep Sleep): Reloj y fecha EN GRANDE centrados.
 */
class OledDisplay {
public:
    OledDisplay();
    ~OledDisplay();

    /**
     * Inicializa el bus I2C (SDA=D21, SCL=D19) y la pantalla SSD1306 (0x3C).
     * @param clearOnInit Si es false (despertar silencioso de reloj), no borra la pantalla al iniciar.
     * @return true si la pantalla respondió en el bus I2C.
     */
    bool begin(bool clearOnInit = true);

    bool isAvailable() const { return _isAvailable; }

    /**
     * Configura la zona horaria de Ecuador (UTC-5) y lanza sincronización NTP si hay Wi-Fi.
     */
    static void initTimezone();
    static bool syncTimeFromNtp(uint32_t maxWaitMs = 3500);
    static bool getCurrentTime(struct tm& outTime);
    static uint32_t getSecondsUntilNextMinute();

    /**
     * Actualiza metadatos de estado para la barra superior tipo smartphone.
     */
    void setStatusInfo(bool wifiConnected, int rssi, uint8_t batteryPct, bool onUsbPower = true);

    /**
     * Configura brillo activo, brillo en reloj Deep Sleep e inversión de píxeles
     * (con piso físico 0x26 para paneles GME12864 / SSD1315).
     */
    void setDisplayConfig(uint8_t activeContrast, uint8_t sleepContrast, bool inverted);

    // Pantallas del ciclo de vida del asistente
    void showBootScreen(const char* stepText);
    void showReadyScreen();
    void showListeningScreen(uint32_t elapsedMs, uint32_t maxDurationMs = 15000);
    void showProcessingScreen(const char* stepTitle);
    void showResultScreen(bool success, const String& summaryText);

    /**
     * Modo Descanso Profundo: Muestra la Hora y la Fecha en GRANDE y atenúa brillo.
     */
    void showDeepSleepClockScreen();

    /**
     * Acceso controlado al lienzo Adafruit_SSD1306 para animaciones fluidas (~25 FPS)
     * como celebraciones y festividades en CelebrationService.
     */
    Adafruit_SSD1306& getCanvas() { return _display; }
    void prepareAnimationDisplay();
    void restoreUserDisplayConfig();

private:
    Adafruit_SSD1306 _display;
    bool _isAvailable;
    bool _wifiConnected;
    int _wifiRssi;
    uint8_t _batteryPct;
    bool _onUsbPower;
    uint8_t _activeContrast;
    uint8_t _sleepContrast;
    bool _inverted;

    void applyActiveModeSettings();
    void drawSmartphoneStatusBar();
    void drawCenteredLine(int16_t y, const String& text, uint8_t textSize = 1);
    void drawWrappedBody(int16_t startY, const String& text, uint8_t maxLines = 3);
    static String sanitizeAscii(const String& utf8Str);
};
