#include "oled_display.h"

static const char* DAYS_ES[7] = {"DOM", "LUN", "MAR", "MIE", "JUE", "VIE", "SAB"};
static const char* MONTHS_ES[12] = {"ENE", "FEB", "MAR", "ABR", "MAY", "JUN",
                                    "JUL", "AGO", "SEP", "OCT", "NOV", "DIC"};

OledDisplay::OledDisplay()
    : _display(OLED_SCREEN_WIDTH, OLED_SCREEN_HEIGHT, &Wire, -1),
      _isAvailable(false),
      _wifiConnected(false),
      _wifiRssi(0),
      _batteryPct(100),
      _onUsbPower(true),
      _activeContrast(0xCF),
      _sleepContrast(0x8F),
      _inverted(false) {
}

OledDisplay::~OledDisplay() {
}

void OledDisplay::initTimezone() {
    setenv("TZ", TIMEZONE_POSIX, 1);
    tzset();
}

bool OledDisplay::syncTimeFromNtp(uint32_t maxWaitMs) {
    initTimezone();
    configTzTime(TIMEZONE_POSIX, NTP_SERVER_PRIMARY, NTP_SERVER_SECONDARY);

    struct tm timeinfo;
    unsigned long start = millis();
    while ((millis() - start) < maxWaitMs) {
        if (getLocalTime(&timeinfo, 100)) {
            if (timeinfo.tm_year >= (2024 - 1900)) {
                Serial.printf("[NTP] Hora sincronizada: %02d/%02d/%04d %02d:%02d:%02d\n",
                              timeinfo.tm_mday, timeinfo.tm_mon + 1, timeinfo.tm_year + 1900,
                              timeinfo.tm_hour, timeinfo.tm_min, timeinfo.tm_sec);
                return true;
            }
        }
        delay(100);
    }
    Serial.println(F("[NTP] Aviso: Aún sin hora NTP confirmada."));
    return false;
}

bool OledDisplay::getCurrentTime(struct tm& outTime) {
    time_t now = time(nullptr);
    if (now < 1700000000) { // Antes de Nov 2023 = reloj aún no sincronizado
        return false;
    }
    localtime_r(&now, &outTime);
    return (outTime.tm_year >= (2024 - 1900));
}

uint32_t OledDisplay::getSecondsUntilNextMinute() {
    struct tm t;
    if (getCurrentTime(t)) {
        int rem = 60 - t.tm_sec;
        if (rem <= 1 || rem > 60) {
            return 60;
        }
        return (uint32_t)rem;
    }
    return 60;
}

bool OledDisplay::begin(bool clearOnInit) {
    Wire.begin(OLED_SDA_PIN, OLED_SCL_PIN, 400000UL);

    // Comprobar presencia física de la pantalla en 0x3C para no bloquear si está desconectada
    Wire.beginTransmission(OLED_I2C_ADDRESS);
    uint8_t err = Wire.endTransmission();
    if (err != 0) {
        Serial.printf("[OLED] Pantalla no detectada en 0x%02X (SDA=%d, SCL=%d)\n",
                      OLED_I2C_ADDRESS, OLED_SDA_PIN, OLED_SCL_PIN);
        _isAvailable = false;
        return false;
    }

    // periphBegin=false evita reiniciar Wire por segunda vez
    if (!_display.begin(SSD1306_SWITCHCAPVCC, OLED_I2C_ADDRESS, false, false)) {
        Serial.println(F("[OLED] Error inicializando controlador SSD1306."));
        _isAvailable = false;
        return false;
    }

    _display.ssd1306_command(SSD1306_DISPLAYON);
    _display.invertDisplay(_inverted);
    _display.ssd1306_command(SSD1306_SETCONTRAST);
    _display.ssd1306_command(_activeContrast);
    _display.setTextColor(SSD1306_WHITE);
    _display.cp437(true);

    if (clearOnInit) {
        _display.clearDisplay();
        _display.display();
    }

    _isAvailable = true;
    Serial.printf("[OLED] Pantalla 128x64 lista en 0x%02X (SDA=D%d, SCL=D%d)\n",
                  OLED_I2C_ADDRESS, OLED_SDA_PIN, OLED_SCL_PIN);
    return true;
}

void OledDisplay::setStatusInfo(bool wifiConnected, int rssi, uint8_t batteryPct, bool onUsbPower) {
    _wifiConnected = wifiConnected;
    _wifiRssi = rssi;
    _batteryPct = batteryPct;
    _onUsbPower = onUsbPower;
}

void OledDisplay::setDisplayConfig(uint8_t activeContrast, uint8_t sleepContrast, bool inverted) {
    // Piso seguro 0x26 (~15%) para evitar que el panel GME12864 apague los píxeles
    _activeContrast = (activeContrast < 0x26) ? 0x26 : activeContrast;
    _sleepContrast = (sleepContrast < 0x26) ? 0x26 : ((sleepContrast > 0xD9) ? 0xD9 : sleepContrast);
    _inverted = inverted;

    if (_isAvailable) {
        applyActiveModeSettings();
    }
}

void OledDisplay::applyActiveModeSettings() {
    if (!_isAvailable) return;
    _display.ssd1306_command(SSD1306_DISPLAYON);
    _display.invertDisplay(_inverted);
    _display.ssd1306_command(SSD1306_SETCONTRAST);
    _display.ssd1306_command(_activeContrast);
}

void OledDisplay::prepareAnimationDisplay() {
    applyActiveModeSettings();
}

void OledDisplay::restoreUserDisplayConfig() {
    applyActiveModeSettings();
}

void OledDisplay::drawSmartphoneStatusBar() {
    struct tm t;
    char topLeft[20];
    if (getCurrentTime(t)) {
        // Fecha y hora compacta arriba a la izquierda estilo Smartphone: "05/12 19:35"
        snprintf(topLeft, sizeof(topLeft), "%02d/%02d %02d:%02d",
                 t.tm_mday, t.tm_mon + 1, t.tm_hour, t.tm_min);
    } else {
        snprintf(topLeft, sizeof(topLeft), "--/-- --:--");
    }

    _display.setTextSize(1);
    _display.setTextColor(SSD1306_WHITE);
    _display.setCursor(0, 1);
    _display.print(topLeft);

    // Indicador Wi-Fi arriba a la derecha (barritas de señal en x=92..102)
    int16_t wx = 92;
    if (_wifiConnected) {
        int bars = (_wifiRssi > -65) ? 3 : ((_wifiRssi > -78) ? 2 : 1);
        _display.fillRect(wx, 7, 2, 3, SSD1306_WHITE);
        if (bars >= 2) _display.fillRect(wx + 4, 4, 2, 6, SSD1306_WHITE);
        else _display.drawPixel(wx + 4, 9, SSD1306_WHITE);
        if (bars >= 3) _display.fillRect(wx + 8, 1, 2, 9, SSD1306_WHITE);
        else _display.drawPixel(wx + 8, 9, SSD1306_WHITE);
    } else {
        _display.setCursor(wx, 1);
        _display.print("x");
    }

    // Icono de Batería / USB en la esquina superior derecha (x=107..127)
    _display.drawRect(107, 2, 18, 8, SSD1306_WHITE);
    _display.fillRect(125, 4, 2, 4, SSD1306_WHITE);
    if (_onUsbPower) {
        _display.fillRect(109, 4, 14, 4, SSD1306_WHITE);
    } else {
        int16_t fillW = (int16_t)((_batteryPct * 14) / 100);
        if (fillW < 1 && _batteryPct > 0) fillW = 1;
        _display.fillRect(109, 4, fillW, 4, SSD1306_WHITE);
    }

    // Línea divisoria horizontal bajo la barra de estado
    _display.drawFastHLine(0, 12, OLED_SCREEN_WIDTH, SSD1306_WHITE);
}

void OledDisplay::drawCenteredLine(int16_t y, const String& text, uint8_t textSize) {
    int16_t charW = 6 * textSize;
    int16_t totalW = (int16_t)text.length() * charW;
    int16_t x = (OLED_SCREEN_WIDTH - totalW) / 2;
    if (x < 0) x = 0;
    _display.setTextSize(textSize);
    _display.setCursor(x, y);
    _display.print(text);
}

String OledDisplay::sanitizeAscii(const String& utf8Str) {
    String out = "";
    out.reserve(utf8Str.length());
    for (size_t i = 0; i < utf8Str.length(); i++) {
        uint8_t c = (uint8_t)utf8Str[i];
        if (c == 0xC3 && (i + 1) < utf8Str.length()) {
            uint8_t next = (uint8_t)utf8Str[i + 1];
            i++;
            switch (next) {
                case 0xA1: out += 'a'; break; // á
                case 0xA9: out += 'e'; break; // é
                case 0xAD: out += 'i'; break; // í
                case 0xB3: out += 'o'; break; // ó
                case 0xBA: out += 'u'; break; // ú
                case 0xB1: out += 'n'; break; // ñ
                case 0x81: out += 'A'; break; // Á
                case 0x89: out += 'E'; break; // É
                case 0x8D: out += 'I'; break; // Í
                case 0x93: out += 'O'; break; // Ó
                case 0x9A: out += 'U'; break; // Ú
                case 0x91: out += 'N'; break; // Ñ
                default:   out += '?'; break;
            }
        } else if (c == 0xC2 && (i + 1) < utf8Str.length()) {
            i++; // Saltar símbolos invertidos ¿ ¡
        } else if (c >= 32 && c <= 126) {
            out += (char)c;
        }
    }
    return out;
}

void OledDisplay::drawWrappedBody(int16_t startY, const String& rawText, uint8_t maxLines) {
    String clean = sanitizeAscii(rawText);
    const uint8_t maxCharsPerLine = 21;
    uint8_t lineCount = 0;
    int idx = 0;
    int len = clean.length();

    _display.setTextSize(1);
    while (idx < len && lineCount < maxLines) {
        while (idx < len && clean[idx] == ' ') idx++;
        if (idx >= len) break;

        int endIdx = idx + maxCharsPerLine;
        if (endIdx >= len) {
            endIdx = len;
        } else {
            int lastSpace = clean.lastIndexOf(' ', endIdx);
            if (lastSpace > idx) {
                endIdx = lastSpace;
            }
        }

        String line = clean.substring(idx, endIdx);
        drawCenteredLine(startY + (lineCount * 11), line, 1);
        idx = endIdx;
        lineCount++;
    }
}

void OledDisplay::showBootScreen(const char* stepText) {
    if (!_isAvailable) return;
    applyActiveModeSettings();
    _display.clearDisplay();

    _display.drawRoundRect(0, 0, 128, 64, 5, SSD1306_WHITE);
    drawCenteredLine(10, "LIFE-OS KEV", 1);
    _display.drawFastHLine(16, 22, 96, SSD1306_WHITE);
    drawWrappedBody(32, String(stepText), 2);
    _display.display();
}

void OledDisplay::showReadyScreen() {
    if (!_isAvailable) return;
    applyActiveModeSettings();
    _display.clearDisplay();

    drawSmartphoneStatusBar();

    // Título destacado + instrucción clara de uso
    drawCenteredLine(17, "* LISTO PARA VOZ *", 1);
    drawCenteredLine(31, "Manten presionado el", 1);
    drawCenteredLine(42, "boton PTT mientras", 1);
    drawCenteredLine(53, "dictas tu orden.", 1);

    _display.display();
}

void OledDisplay::showListeningScreen(uint32_t elapsedMs, uint32_t maxDurationMs) {
    if (!_isAvailable) return;
    applyActiveModeSettings();
    _display.clearDisplay();

    drawSmartphoneStatusBar();

    if (maxDurationMs < 1000UL) {
        maxDurationMs = 15000UL;
    }
    const bool reachedLimit = (elapsedMs >= maxDurationMs);
    const uint32_t clampedMs = reachedLimit ? maxDurationMs : elapsedMs;
    const bool nearLimit = (!reachedLimit) && ((maxDurationMs - clampedMs) <= 3000UL);

    // Fila superior (y=16..24): punto parpadeante + "GRABANDO" + "04.2/15s"
    bool blink = ((millis() / 280UL) % 2) == 0;
    if (blink || reachedLimit) {
        _display.fillCircle(7, 19, 3, SSD1306_WHITE);
    } else {
        _display.drawCircle(7, 19, 3, SSD1306_WHITE);
    }
    _display.setTextSize(1);
    _display.setCursor(14, 16);
    _display.print("GRABANDO");

    char counterBuf[14];
    float elapsedSecs = (float)clampedMs / 1000.0f;
    uint32_t maxSecs = (maxDurationMs + 500UL) / 1000UL;
    snprintf(counterBuf, sizeof(counterBuf), "%04.1f/%us", elapsedSecs, (unsigned int)maxSecs);
    int16_t cntW = (int16_t)strlen(counterBuf) * 6;
    _display.setCursor(OLED_SCREEN_WIDTH - cntW - 1, 16);
    _display.print(counterBuf);

    // Barra de progreso animada de 0 a 15 s (x=4, y=28, w=120, h=11)
    constexpr int16_t BAR_X = 4;
    constexpr int16_t BAR_Y = 28;
    constexpr int16_t BAR_W = 120;
    constexpr int16_t BAR_H = 11;
    constexpr int16_t INNER_MAX_W = BAR_W - 4; // 116 px

    // En los últimos 3 segundos, el borde parpadea suavemente como aviso de límite cercano
    if (!nearLimit || blink) {
        _display.drawRoundRect(BAR_X, BAR_Y, BAR_W, BAR_H, 2, SSD1306_WHITE);
    }

    int16_t fillW = (int16_t)(((uint64_t)clampedMs * (uint64_t)INNER_MAX_W) / (uint64_t)maxDurationMs);
    if (fillW < 0) fillW = 0;
    if (fillW > INNER_MAX_W) fillW = INNER_MAX_W;
    if (fillW > 0) {
        _display.fillRect(BAR_X + 2, BAR_Y + 2, fillW, BAR_H - 4, SSD1306_WHITE);
    }

    // Marcas de tercios (5 s y 10 s) justo debajo de la barra para referencia visual rápida
    _display.drawFastVLine(BAR_X + (BAR_W / 3), BAR_Y + BAR_H + 1, 2, SSD1306_WHITE);
    _display.drawFastVLine(BAR_X + ((BAR_W * 2) / 3), BAR_Y + BAR_H + 1, 2, SSD1306_WHITE);

    // Cuenta regresiva clara en segundos restantes (y=44)
    if (reachedLimit) {
        drawCenteredLine(44, "LIMITE ALCANZADO!", 1);
    } else {
        char remBuf[22];
        float remSecs = (float)(maxDurationMs - clampedMs) / 1000.0f;
        snprintf(remBuf, sizeof(remBuf), "Restan %4.1f s", remSecs);
        drawCenteredLine(44, String(remBuf), 1);
    }

    drawCenteredLine(55, "Suelta PTT al terminar", 1);
    _display.display();
}

void OledDisplay::showProcessingScreen(const char* stepTitle) {
    if (!_isAvailable) return;
    applyActiveModeSettings();
    _display.clearDisplay();

    drawSmartphoneStatusBar();
    drawCenteredLine(24, "PROCESANDO...", 1);
    drawWrappedBody(40, String(stepTitle), 2);
    _display.display();
}

void OledDisplay::showResultScreen(bool success, const String& summaryText) {
    if (!_isAvailable) return;
    applyActiveModeSettings();
    _display.clearDisplay();

    drawSmartphoneStatusBar();
    drawCenteredLine(17, success ? "[OK] COMPLETADO" : "[!] AVISO / ERROR", 1);
    drawWrappedBody(31, summaryText, 3);
    _display.display();
}

void OledDisplay::showDeepSleepClockScreen() {
    if (!_isAvailable) return;
    _display.clearDisplay();

    struct tm t;
    if (getCurrentTime(t)) {
        // Fecha arriba centrada: "SAB 05 DIC 2026"
        char dateBuf[22];
        int wday = (t.tm_wday >= 0 && t.tm_wday < 7) ? t.tm_wday : 0;
        int mon = (t.tm_mon >= 0 && t.tm_mon < 12) ? t.tm_mon : 0;
        snprintf(dateBuf, sizeof(dateBuf), "%s %02d %s %04d",
                 DAYS_ES[wday], t.tm_mday, MONTHS_ES[mon], t.tm_year + 1900);
        drawCenteredLine(2, String(dateBuf), 1);

        // Hora EN GRANDE (TextSize 3 = 18x24 px por dígito -> 5 chars = 90px ancho)
        char clockBuf[8];
        snprintf(clockBuf, sizeof(clockBuf), "%02d:%02d", t.tm_hour, t.tm_min);
        drawCenteredLine(20, String(clockBuf), 3);
    } else {
        drawCenteredLine(4, "MODO DESCANSO", 1);
        drawCenteredLine(22, "--:--", 3);
    }

    drawCenteredLine(54, "Pulsa PTT para activar", 1);

    // Nota crítica GME12864 (SSD1315): NO usar _display.dim(true) porque envía contraste=0x00
    // y apaga por completo los píxeles en este modelo de pantalla. Usamos _sleepContrast (>=0x26).
    _display.ssd1306_command(SSD1306_DISPLAYON);
    _display.invertDisplay(_inverted);
    _display.ssd1306_command(SSD1306_SETCONTRAST);
    _display.ssd1306_command(_sleepContrast);
    _display.display();
    delay(25); // Asegura que la trama I2C termine antes de que el ESP32 entre en Deep Sleep
}
