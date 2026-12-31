#pragma once

#include <Arduino.h>
#include "config.h"
#include "i2s_audio_driver.h"

#pragma pack(push, 1)
struct WavHeader {
    char riffTag[4];         // "RIFF"
    uint32_t riffLength;     // Tamaño total del archivo - 8 bytes
    char waveTag[4];         // "WAVE"
    char fmtTag[4];          // "fmt "
    uint32_t fmtLength;      // 16 para PCM
    uint16_t audioFormat;    // 1 = Linear PCM sin compresión
    uint16_t numChannels;    // 1 = Mono
    uint32_t sampleRate;     // 8000 Hz (compacto) o 16000 Hz (PSRAM)
    uint32_t byteRate;       // sampleRate * numChannels * (bitsPerSample / 8)
    uint16_t blockAlign;     // numChannels * (bitsPerSample / 8)
    uint16_t bitsPerSample;  // 8 bits (compacto) o 16 bits (PSRAM)
    char dataTag[4];         // "data"
    uint32_t dataLength;     // Tamaño en bytes de las muestras de audio
};
#pragma pack(pop)

/**
 * =============================================================================
 * Audio Recorder - Grabador WAV con Buffer Paginado de 15 Segundos (Sin PSRAM)
 * =============================================================================
 * - En ESP32 clásico (sin PSRAM): almacena hasta 15.0 segundos de audio compacto
 *   (8 kHz, 8-bit PCM = 8,000 B/s) usando hasta 15 páginas independientes de
 *   8,000 bytes (1.0 s cada una) asignadas bajo demanda. Evita el límite de
 *   6-7 s por fragmentación de RAM contigua tras sesiones Wi-Fi/TLS.
 * - En ESP32-S3 (con PSRAM): usa un único buffer contiguo de 16 kHz / 16-bit.
 */
class AudioRecorder {
public:
    static constexpr size_t AUDIO_PAGE_SIZE_BYTES = 8000; // 1.000 s exacto @ 8 kHz 8-bit
    static constexpr uint8_t AUDIO_MAX_PAGES = AUDIO_MAX_RECORD_SECS; // 15 páginas = 15.0 s

    AudioRecorder();
    ~AudioRecorder();

    /**
     * Inicializa el grabador y configura la ganancia digital calibrada del INMP441.
     */
    bool begin(I2SAudioDriver* driver, float digitalGain = MIC_DIGITAL_GAIN);

    /**
     * Inicia una nueva sesión de grabación, preparando páginas bajo demanda.
     */
    bool startRecording();

    /**
     * Captura un bloque de audio desde el I2S y lo escribe en la página activa.
     * @return true si pudo grabar el bloque, false si alcanzó el límite de 15 s / RAM.
     */
    bool recordStep();

    /**
     * Detiene la grabación y finaliza la cabecera WAV con el tamaño exacto grabado.
     */
    void stopRecording();

    /**
     * Libera todas las páginas/buffers grabados para devolver ~100% de la RAM libre
     * antes de ejecutar Gemini LLM, Supabase y Gemini TTS.
     */
    void releaseBuffer();

    /**
     * Libera el buffer grabado y resetea las métricas del grabador.
     */
    void clear();

    bool isRecording() const { return _isRecording; }
    bool isPagedMode() const { return _isPagedMode; }
    bool isCompactFormat() const { return _useCompactFormat; }

    const WavHeader& getWavHeader() const { return _wavHeader; }
    const uint8_t* getWavBuffer() const { return _psramWavBuffer; }
    size_t getWavSize() const { return _currentWavSize; }
    size_t getRawAudioBytes() const { return _rawAudioBytes; }
    uint32_t getSampleRate() const { return _recSampleRate; }
    uint16_t getBitsPerSample() const { return _recBitsPerSample; }

    /**
     * Acceso en streaming a las páginas grabadas (0 copias en RAM).
     */
    uint8_t getAllocatedPageCount() const { return _allocatedPages; }
    size_t getPageBytes(uint8_t pageIndex, const uint8_t** outPtr) const;

    uint32_t getDurationMs() const;
    uint32_t getMaxDurationMs() const;
    uint8_t getPeakPercent() const;
    uint8_t getRmsPercent() const;
    float getDigitalGain() const { return _digitalGain; }
    void setDigitalGain(float gain) { _digitalGain = gain; }

private:
    I2SAudioDriver* _driver;
    float _digitalGain;
    bool _isRecording;
    bool _useCompactFormat;
    bool _isPagedMode;
    uint32_t _recSampleRate;
    uint16_t _recBitsPerSample;

    int32_t _peakAmplitude;
    uint64_t _sumSquares;
    uint32_t _recordedSampleCount;
    uint32_t _softLimitedCount;

    // Estado del filtro bloqueador DC (High-Pass IIR entero ~51 Hz @ 16 kHz, 0 bytes de heap)
    bool _dcInitialized;
    int32_t _dcPrevX;
    int32_t _dcPrevYQ8;

    // Modo PSRAM contiguo (solo si psramFound() == true)
    uint8_t* _psramWavBuffer;
    size_t _psramBufferCapacity;

    // Modo Paginado (ESP32 clásico sin PSRAM): 15 páginas × 8,000 B = 120,000 B (15.0 s)
    uint8_t* _pages[AUDIO_MAX_PAGES];
    uint8_t _allocatedPages;
    uint8_t _maxPages;
    size_t _maxRawAudioBytes;

    WavHeader _wavHeader;
    size_t _currentWavSize;
    size_t _rawAudioBytes;
    unsigned long _recordStartTime;

    bool allocatePage(uint8_t pageIndex);
    bool appendCompactBytes(const uint8_t* data, size_t len);
    void applyDcBlocker(int16_t* samples, size_t count);
    static void populateWavHeader(WavHeader& header, uint32_t sampleRate, uint16_t bitsPerSample, uint16_t channels, uint32_t dataBytes);
};
