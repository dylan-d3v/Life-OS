#include "i2s_audio_driver.h"

I2SAudioDriver::I2SAudioDriver()
    : _isInitialized(false), _i2sPort(I2S_MIC_PORT) {
}

I2SAudioDriver::~I2SAudioDriver() {
    uninstallMicrophone();
}

bool I2SAudioDriver::initMicrophone() {
    if (_isInitialized) {
        return true;
    }

    Serial.println(F("[I2S-MIC] Inicializando controlador I2S (32-bit) para INMP441..."));

    // El INMP441 emite audio de 24 bits dentro de palabras de 32 bits.
    // Leer en 32-bit Estéreo (RIGHT_LEFT) evita el bug de inversión L/R del ESP32
    // y garantiza captura real tanto con L/R en GND como en 3.3V.
    i2s_config_t i2s_config = {
        .mode = (i2s_mode_t)(I2S_MODE_MASTER | I2S_MODE_RX),
        .sample_rate = AUDIO_SAMPLE_RATE,
        .bits_per_sample = I2S_BITS_PER_SAMPLE_32BIT,
        .channel_format = I2S_CHANNEL_FMT_RIGHT_LEFT,
        .communication_format = (i2s_comm_format_t)(I2S_COMM_FORMAT_STAND_I2S),
        .intr_alloc_flags = ESP_INTR_FLAG_LEVEL1,
        .dma_buf_count = 4,
        .dma_buf_len = 256,
        .use_apll = false,
        .tx_desc_auto_clear = false,
        .fixed_mclk = 0
    };

    i2s_pin_config_t pin_config = {
        .bck_io_num = I2S_MIC_SCK_PIN,
        .ws_io_num = I2S_MIC_WS_PIN,
        .data_out_num = I2S_PIN_NO_CHANGE,
        .data_in_num = I2S_MIC_SD_PIN
    };

    esp_err_t err = i2s_driver_install(_i2sPort, &i2s_config, 0, NULL);
    if (err != ESP_OK) {
        Serial.printf("[I2S-MIC] Error instalando driver I2S: 0x%x\n", err);
        return false;
    }

    err = i2s_set_pin(_i2sPort, &pin_config);
    if (err != ESP_OK) {
        Serial.printf("[I2S-MIC] Error configurando pines I2S: 0x%x\n", err);
        i2s_driver_uninstall(_i2sPort);
        return false;
    }

    i2s_zero_dma_buffer(_i2sPort);

    _isInitialized = true;
    Serial.printf("[I2S-MIC] Micrófono listo a %d Hz, 32-bit->16-bit (SCK=%d, WS=%d, SD=%d)\n",
                  AUDIO_SAMPLE_RATE, I2S_MIC_SCK_PIN, I2S_MIC_WS_PIN, I2S_MIC_SD_PIN);
    return true;
}

void I2SAudioDriver::uninstallMicrophone() {
    if (_isInitialized) {
        i2s_driver_uninstall(_i2sPort);
        _isInitialized = false;
        Serial.println(F("[I2S-MIC] Driver desinstalado y recursos DMA liberados."));
    }
}

bool I2SAudioDriver::readSamples(int16_t* buffer, size_t bytesToRead, size_t* bytesRead, TickType_t timeoutTicks) {
    if (!_isInitialized || buffer == nullptr || bytesRead == nullptr) {
        return false;
    }

    size_t samplesWanted = bytesToRead / sizeof(int16_t);
    size_t samplesFilled = 0;

    // Leer en lotes pequeños de 128 frames estéreo de 32 bits (1024 bytes en stack)
    const size_t batchFrames = 128;
    int32_t rawStereo[batchFrames * 2];

    while (samplesFilled < samplesWanted) {
        size_t framesThisBatch = samplesWanted - samplesFilled;
        if (framesThisBatch > batchFrames) {
            framesThisBatch = batchFrames;
        }

        size_t rawBytesRead = 0;
        esp_err_t err = i2s_read(_i2sPort, (void*)rawStereo, framesThisBatch * 2 * sizeof(int32_t), &rawBytesRead, timeoutTicks);
        if (err != ESP_OK || rawBytesRead == 0) {
            break;
        }

        size_t framesGot = rawBytesRead / (2 * sizeof(int32_t));
        for (size_t i = 0; i < framesGot; i++) {
            // El INMP441 coloca 24 bits útiles en la parte alta del entero de 32 bits.
            // Un canal tiene la señal y el otro es 0: tomamos el de mayor magnitud.
            // Desplazar >> 12 (en vez de >> 14) conserva 2 bits reales extra del ADC de 24 bits
            // (+12 dB limpios tras eliminar el offset DC), ubicando voz suave en 20%-35% con 7.5x.
            int32_t sL = rawStereo[i * 2] >> 12;
            int32_t sR = rawStereo[i * 2 + 1] >> 12;
            int32_t val = (abs(sL) >= abs(sR)) ? sL : sR;
            if (val > 32767) val = 32767;
            else if (val < -32768) val = -32768;
            buffer[samplesFilled++] = (int16_t)val;
        }
    }

    *bytesRead = samplesFilled * sizeof(int16_t);
    return (*bytesRead > 0);
}

void I2SAudioDriver::clearDmaBuffer() {
    if (_isInitialized) {
        i2s_zero_dma_buffer(_i2sPort);
    }
}

void I2SAudioDriver::applyDigitalGain(int16_t* buffer, size_t sampleCount, float gainFactor, uint32_t* outLimitedCount) {
    if (buffer == nullptr || gainFactor == 1.0f) {
        return;
    }

    // Soft-knee limiter C1-continuo por encima del 80% de escala completa (26214 / 32767)
    // Preserva linealidad 100% exacta en el rango de voz suave/normal (0% - 80%)
    // y comprime suavemente picos fuertes sin generar recorte cuadrado (hard clipping).
    const float kneeThreshold = 26214.0f;
    const float headroom = 32767.0f - kneeThreshold; // 6553.0f
    uint32_t limitedSamples = 0;

    for (size_t i = 0; i < sampleCount; i++) {
        float amplified = (float)buffer[i] * gainFactor;
        float absVal = (amplified >= 0.0f) ? amplified : -amplified;

        if (absVal > kneeThreshold) {
            float excess = absVal - kneeThreshold;
            float compressed = kneeThreshold + (headroom * (excess / (excess + headroom)));
            amplified = (amplified >= 0.0f) ? compressed : -compressed;
            limitedSamples++;
        }

        int32_t val = (int32_t)amplified;
        if (val > 32767) {
            val = 32767;
        } else if (val < -32768) {
            val = -32768;
        }
        buffer[i] = (int16_t)val;
    }

    if (outLimitedCount != nullptr) {
        *outLimitedCount += limitedSamples;
    }
}
