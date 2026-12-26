#include "audio_recorder.h"
#include <math.h>

AudioRecorder::AudioRecorder()
    : _driver(nullptr),
      _digitalGain(MIC_DIGITAL_GAIN),
      _isRecording(false),
      _useCompactFormat(false),
      _recSampleRate(AUDIO_SAMPLE_RATE),
      _recBitsPerSample(AUDIO_BITS_PER_SAMPLE),
      _peakAmplitude(0),
      _sumSquares(0),
      _recordedSampleCount(0),
      _softLimitedCount(0),
      _dcInitialized(false),
      _dcPrevX(0),
      _dcPrevYQ8(0),
      _wavBuffer(nullptr),
      _maxBufferSize(0),
      _currentWavSize(0),
      _rawAudioBytes(0),
      _recordStartTime(0) {
}

AudioRecorder::~AudioRecorder() {
    clear();
}

bool AudioRecorder::begin(I2SAudioDriver* driver, float digitalGain) {
    _driver = driver;
    _digitalGain = digitalGain;

    if (_wavBuffer != nullptr) {
        releaseBuffer();
    }

    return ensureBufferAllocated();
}

bool AudioRecorder::ensureBufferAllocated() {
    if (_wavBuffer != nullptr) {
        return true;
    }

    size_t targetFullBytes = AUDIO_BUFFER_SIZE_BYTES + sizeof(WavHeader);

    if (psramFound()) {
        _wavBuffer = (uint8_t*)ps_malloc(targetFullBytes);
        if (_wavBuffer != nullptr) {
            _useCompactFormat = false;
            _recSampleRate = AUDIO_SAMPLE_RATE;
            _recBitsPerSample = AUDIO_BITS_PER_SAMPLE;
            _maxBufferSize = targetFullBytes;
            Serial.printf("[RECORDER] Buffer de audio asignado en PSRAM: %u KB (hasta %d segs)\n",
                          (unsigned int)(_maxBufferSize / 1024), AUDIO_MAX_RECORD_SECS);
            return true;
        }
    }

    // Sin PSRAM (ESP32 clásico): usar formato compacto 8 kHz / 8-bit PCM (8 KB/s)
    // Groq Whisper acepta WAV 8 kHz 8-bit de forma nativa -> 4x más segundos de grabación en la misma RAM!
    _useCompactFormat = true;
    _recSampleRate = AUDIO_COMPACT_SAMPLE_RATE;
    _recBitsPerSample = AUDIO_COMPACT_BITS_PER_SAMPLE;

    size_t targetCompactBytes = (_recSampleRate * (_recBitsPerSample / 8) * AUDIO_MAX_RECORD_SECS) + sizeof(WavHeader);
    size_t maxHeapAlloc = ESP.getMaxAllocHeap();
    const size_t contiguousMargin = 28000; // Deja margen contiguo amplio para TLS/Wi-Fi

    if (maxHeapAlloc > contiguousMargin + 32000) {
        _maxBufferSize = maxHeapAlloc - contiguousMargin;
        if (_maxBufferSize > targetCompactBytes) {
            _maxBufferSize = targetCompactBytes;
        }
        // Tope seguro en 96 KB (~12 segs) para mantener >160 KB de heap libre total para HTTPS/TLS
        if (_maxBufferSize > (96000 + sizeof(WavHeader))) {
            _maxBufferSize = 96000 + sizeof(WavHeader);
        }
    } else {
        _maxBufferSize = 48000 + sizeof(WavHeader); // Fallback ~6 segundos
    }

    _wavBuffer = (uint8_t*)malloc(_maxBufferSize);
    if (_wavBuffer == nullptr) {
        Serial.printf("[RECORDER] Error: No se pudo asignar buffer de audio (%u bytes libres)\n", (unsigned int)maxHeapAlloc);
        return false;
    }

    uint32_t bytesPerSec = _recSampleRate * AUDIO_CHANNELS * (_recBitsPerSample / 8);
    uint32_t capacitySecs = (_maxBufferSize - sizeof(WavHeader)) / bytesPerSec;
    Serial.printf("[RECORDER] Buffer compacto en RAM: %u KB (%u Hz %u-bit -> hasta ~%u segs | Ganancia=%.1fx)\n",
                  (unsigned int)(_maxBufferSize / 1024),
                  (unsigned int)_recSampleRate,
                  (unsigned int)_recBitsPerSample,
                  (unsigned int)capacitySecs,
                  _digitalGain);

    return true;
}

void AudioRecorder::applyDcBlocker(int16_t* samples, size_t count) {
    if (samples == nullptr || count == 0) {
        return;
    }

    // Filtro pasa-altos IIR de 1er orden en punto fijo Q8:
    // y[n] = x[n] - x[n-1] + (251/256) * y[n-1]  (alpha = 0.98047 -> fc ~51 Hz @ 16 kHz)
    // Elimina offset DC del MEMS INMP441 y vibraciones mecánicas de baja frecuencia (<50 Hz)
    // antes de aplicar la ganancia digital 7.5x, manteniendo el silencio centrado en 128 (8-bit).
    for (size_t i = 0; i < count; i++) {
        int32_t x = (int32_t)samples[i];
        if (!_dcInitialized) {
            _dcPrevX = x;
            _dcPrevYQ8 = 0;
            _dcInitialized = true;
            samples[i] = 0;
            continue;
        }

        int32_t diffQ8 = (x - _dcPrevX) * 256;
        int32_t yQ8 = diffQ8 + (int32_t)(((int64_t)_dcPrevYQ8 * 251) >> 8);
        _dcPrevX = x;
        _dcPrevYQ8 = yQ8;

        int32_t clean = yQ8 >> 8;
        if (clean > 32767) clean = 32767;
        else if (clean < -32768) clean = -32768;
        samples[i] = (int16_t)clean;
    }
}

void AudioRecorder::populateWavHeader(WavHeader& header, uint32_t sampleRate, uint16_t bitsPerSample, uint16_t channels, uint32_t dataBytes) {
    memcpy(header.riffTag, "RIFF", 4);
    header.riffLength = 36 + dataBytes;
    memcpy(header.waveTag, "WAVE", 4);

    memcpy(header.fmtTag, "fmt ", 4);
    header.fmtLength = 16;
    header.audioFormat = 1; // PCM
    header.numChannels = channels;
    header.sampleRate = sampleRate;
    header.byteRate = sampleRate * channels * (bitsPerSample / 8);
    header.blockAlign = channels * (bitsPerSample / 8);
    header.bitsPerSample = bitsPerSample;

    memcpy(header.dataTag, "data", 4);
    header.dataLength = dataBytes;
}

bool AudioRecorder::startRecording() {
    if (_driver == nullptr || !_driver->isInitialized()) {
        Serial.println(F("[RECORDER] Error: Driver I2S no inicializado"));
        return false;
    }

    if (_wavBuffer == nullptr && !ensureBufferAllocated()) {
        Serial.println(F("[RECORDER] Error: No se pudo reasignar buffer de audio"));
        return false;
    }

    _driver->clearDmaBuffer();
    _rawAudioBytes = 0;
    _currentWavSize = sizeof(WavHeader);
    _peakAmplitude = 0;
    _sumSquares = 0;
    _recordedSampleCount = 0;
    _softLimitedCount = 0;
    _dcInitialized = false;
    _dcPrevX = 0;
    _dcPrevYQ8 = 0;
    _recordStartTime = millis();
    _isRecording = true;

    // Inicializa la cabecera WAV provisional
    WavHeader header;
    populateWavHeader(header, _recSampleRate, _recBitsPerSample, AUDIO_CHANNELS, 0);
    memcpy(_wavBuffer, &header, sizeof(WavHeader));

    Serial.println(F("[RECORDER] Grabación iniciada..."));
    return true;
}

bool AudioRecorder::recordStep() {
    if (!_isRecording || _driver == nullptr) {
        return false;
    }

    // Bloque de lectura de 512 muestras desde I2S (16 kHz, 16-bit)
    const size_t chunkSizeSamples = 512;
    const size_t chunkSizeBytes = chunkSizeSamples * sizeof(int16_t);
    const size_t outputBytesNeeded = _useCompactFormat ? (chunkSizeSamples / 2) : chunkSizeBytes;

    // Verificar si queda espacio suficiente en el buffer
    if ((sizeof(WavHeader) + _rawAudioBytes + outputBytesNeeded) > _maxBufferSize) {
        Serial.println(F("[RECORDER] Advertencia: Buffer de audio lleno, finalizando grabación."));
        stopRecording();
        return false;
    }

    int16_t sampleChunk[chunkSizeSamples];
    size_t bytesRead = 0;

    bool ok = _driver->readSamples(sampleChunk, chunkSizeBytes, &bytesRead, pdMS_TO_TICKS(100));
    if (ok && bytesRead > 0) {
        size_t samplesRead = bytesRead / sizeof(int16_t);
        // 1. Limpiar offset DC y retumbo sub-grave (<51 Hz) antes de amplificar
        applyDcBlocker(sampleChunk, samplesRead);
        // 2. Amplificación por software con soft-knee limiter (>80%)
        I2SAudioDriver::applyDigitalGain(sampleChunk, samplesRead, _digitalGain, &_softLimitedCount);

        uint8_t* dst = _wavBuffer + sizeof(WavHeader) + _rawAudioBytes;

        if (_useCompactFormat) {
            // Diezmado 2:1 (16 kHz -> 8 kHz) con promediado anti-aliasing + conversión a PCM 8-bit sin signo
            size_t outCount = 0;
            for (size_t i = 0; i + 1 < samplesRead; i += 2) {
                int32_t avg = ((int32_t)sampleChunk[i] + (int32_t)sampleChunk[i + 1]) / 2;
                int32_t mag = (avg < 0) ? -avg : avg;
                if (mag > _peakAmplitude) {
                    _peakAmplitude = mag;
                }
                _sumSquares += (uint64_t)((int64_t)avg * (int64_t)avg);
                _recordedSampleCount++;

                int32_t scaled = (avg >> 8) + 128;
                if (scaled < 0) scaled = 0;
                if (scaled > 255) scaled = 255;
                dst[outCount++] = (uint8_t)scaled;
            }
            _rawAudioBytes += outCount;
        } else {
            for (size_t i = 0; i < samplesRead; i++) {
                int32_t s = (int32_t)sampleChunk[i];
                int32_t mag = (s < 0) ? -s : s;
                if (mag > _peakAmplitude) {
                    _peakAmplitude = mag;
                }
                _sumSquares += (uint64_t)((int64_t)s * (int64_t)s);
                _recordedSampleCount++;
            }
            memcpy(dst, sampleChunk, bytesRead);
            _rawAudioBytes += bytesRead;
        }
        return true;
    }

    return false;
}

void AudioRecorder::stopRecording() {
    if (!_isRecording) {
        return;
    }

    _isRecording = false;

    // Actualiza los tamaños reales en la cabecera WAV definitiva
    WavHeader* header = (WavHeader*)_wavBuffer;
    header->riffLength = 36 + _rawAudioBytes;
    header->dataLength = _rawAudioBytes;
    _currentWavSize = sizeof(WavHeader) + _rawAudioBytes;

    uint32_t durationMs = getDurationMs();
    uint8_t peakPct = getPeakPercent();
    uint8_t rmsPct = getRmsPercent();

    const char* levelTag = " [OPTIMO 20%-35%]";
    if (peakPct == 0) {
        levelTag = " [ALERTA: señal en 0!]";
    } else if (peakPct < 12) {
        levelTag = " [BAJO <12%]";
    } else if (peakPct < 20) {
        levelTag = " [ACEPTABLE 12%-19%]";
    } else if (peakPct > 85) {
        levelTag = " [FUERTE - SOFT LIMITER ACTIVO]";
    } else if (peakPct > 45) {
        levelTag = " [CLARO Y FUERTE - SIN SATURAR]";
    }

    Serial.printf("[RECORDER] Grabación finalizada: %u bytes (%u ms) | Gain=%.1fx | Pico=%u%% | RMS=%u%% | SoftLim=%u%s\n",
                  (unsigned int)_currentWavSize,
                  (unsigned int)durationMs,
                  _digitalGain,
                  (unsigned int)peakPct,
                  (unsigned int)rmsPct,
                  (unsigned int)_softLimitedCount,
                  levelTag);
}

uint32_t AudioRecorder::getDurationMs() const {
    if (_rawAudioBytes == 0) {
        return 0;
    }
    uint32_t bytesPerSec = _recSampleRate * AUDIO_CHANNELS * (_recBitsPerSample / 8);
    return (uint32_t)(((uint64_t)_rawAudioBytes * 1000) / bytesPerSec);
}

uint8_t AudioRecorder::getPeakPercent() const {
    if (_peakAmplitude <= 0) return 0;
    int32_t pct = (_peakAmplitude * 100) / 32767;
    return (pct > 100) ? 100 : (uint8_t)pct;
}

uint8_t AudioRecorder::getRmsPercent() const {
    if (_recordedSampleCount == 0 || _sumSquares == 0) return 0;
    double meanSquare = (double)_sumSquares / (double)_recordedSampleCount;
    double rms = sqrt(meanSquare);
    int32_t pct = (int32_t)((rms * 100.0) / 32767.0);
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;
    return (uint8_t)pct;
}

void AudioRecorder::releaseBuffer() {
    _isRecording = false;
    if (_wavBuffer != nullptr) {
        free(_wavBuffer);
        _wavBuffer = nullptr;
        Serial.printf("[RECORDER] Buffer WAV liberado (Heap libre ahora: %u KB)\n",
                      (unsigned int)(ESP.getFreeHeap() / 1024));
    }
    _maxBufferSize = 0;
    _currentWavSize = 0;
    _rawAudioBytes = 0;
}

void AudioRecorder::clear() {
    releaseBuffer();
    _peakAmplitude = 0;
    _sumSquares = 0;
    _recordedSampleCount = 0;
    _softLimitedCount = 0;
    _dcInitialized = false;
    _dcPrevX = 0;
    _dcPrevYQ8 = 0;
}
