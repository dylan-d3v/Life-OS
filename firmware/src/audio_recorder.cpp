#include "audio_recorder.h"
#include <math.h>
#include <string.h>

AudioRecorder::AudioRecorder()
    : _driver(nullptr),
      _digitalGain(MIC_DIGITAL_GAIN),
      _isRecording(false),
      _useCompactFormat(true),
      _isPagedMode(true),
      _recSampleRate(AUDIO_COMPACT_SAMPLE_RATE),
      _recBitsPerSample(AUDIO_COMPACT_BITS_PER_SAMPLE),
      _peakAmplitude(0),
      _sumSquares(0),
      _recordedSampleCount(0),
      _softLimitedCount(0),
      _dcInitialized(false),
      _dcPrevX(0),
      _dcPrevYQ8(0),
      _psramWavBuffer(nullptr),
      _psramBufferCapacity(0),
      _allocatedPages(0),
      _maxPages(AUDIO_MAX_PAGES),
      _maxRawAudioBytes((size_t)AUDIO_MAX_PAGES * AUDIO_PAGE_SIZE_BYTES),
      _currentWavSize(0),
      _rawAudioBytes(0),
      _recordStartTime(0) {
    memset(_pages, 0, sizeof(_pages));
    populateWavHeader(_wavHeader, _recSampleRate, _recBitsPerSample, AUDIO_CHANNELS, 0);
}

AudioRecorder::~AudioRecorder() {
    clear();
}

bool AudioRecorder::begin(I2SAudioDriver* driver, float digitalGain) {
    _driver = driver;
    _digitalGain = digitalGain;
    releaseBuffer();

    if (psramFound()) {
        size_t targetFullBytes = AUDIO_BUFFER_SIZE_BYTES + sizeof(WavHeader);
        _psramWavBuffer = (uint8_t*)ps_malloc(targetFullBytes);
        if (_psramWavBuffer != nullptr) {
            _isPagedMode = false;
            _useCompactFormat = false;
            _recSampleRate = AUDIO_SAMPLE_RATE;
            _recBitsPerSample = AUDIO_BITS_PER_SAMPLE;
            _psramBufferCapacity = targetFullBytes;
            _maxRawAudioBytes = AUDIO_BUFFER_SIZE_BYTES;
            Serial.printf("[RECORDER] Buffer contiguo en PSRAM: %u KB (hasta %d segs)\n",
                          (unsigned int)(_psramBufferCapacity / 1024), AUDIO_MAX_RECORD_SECS);
            return true;
        }
    }

    // ESP32 clásico sin PSRAM: modo paginado bajo demanda (hasta 15 páginas × 8 KB = 15.0 s)
    _isPagedMode = true;
    _useCompactFormat = true;
    _recSampleRate = AUDIO_COMPACT_SAMPLE_RATE;
    _recBitsPerSample = AUDIO_COMPACT_BITS_PER_SAMPLE;
    _maxPages = AUDIO_MAX_PAGES;
    _maxRawAudioBytes = (size_t)_maxPages * AUDIO_PAGE_SIZE_BYTES;

    Serial.printf("[RECORDER] Modo paginado listo: hasta %u x %u B (%u Hz %u-bit -> %u segs | Ganancia=%.1fx)\n",
                  (unsigned int)_maxPages,
                  (unsigned int)AUDIO_PAGE_SIZE_BYTES,
                  (unsigned int)_recSampleRate,
                  (unsigned int)_recBitsPerSample,
                  (unsigned int)AUDIO_MAX_RECORD_SECS,
                  _digitalGain);
    return true;
}

bool AudioRecorder::allocatePage(uint8_t pageIndex) {
    if (pageIndex >= _maxPages) {
        return false;
    }
    if (_pages[pageIndex] != nullptr) {
        return true;
    }

    // Garantizar al menos ~56 KB libres para el handshake TLS de Groq Whisper tras asignar la página
    const size_t minHeapReserveForTls = 56000UL;
    if (ESP.getFreeHeap() < (AUDIO_PAGE_SIZE_BYTES + minHeapReserveForTls)) {
        Serial.printf("[RECORDER] Reserva de seguridad TLS alcanzada en página %u (Heap libre: %u KB)\n",
                      (unsigned int)pageIndex, (unsigned int)(ESP.getFreeHeap() / 1024));
        return false;
    }

    uint8_t* blk = (uint8_t*)malloc(AUDIO_PAGE_SIZE_BYTES);
    if (blk == nullptr) {
        Serial.printf("[RECORDER] Error asignando página %u (%u B, MaxAlloc=%u B)\n",
                      (unsigned int)pageIndex,
                      (unsigned int)AUDIO_PAGE_SIZE_BYTES,
                      (unsigned int)ESP.getMaxAllocHeap());
        return false;
    }

    _pages[pageIndex] = blk;
    if (pageIndex + 1 > _allocatedPages) {
        _allocatedPages = pageIndex + 1;
    }
    return true;
}

bool AudioRecorder::appendCompactBytes(const uint8_t* data, size_t len) {
    size_t offset = 0;
    while (offset < len) {
        if (_rawAudioBytes >= _maxRawAudioBytes) {
            return false;
        }
        uint8_t pageIdx = (uint8_t)(_rawAudioBytes / AUDIO_PAGE_SIZE_BYTES);
        size_t pageOffset = _rawAudioBytes % AUDIO_PAGE_SIZE_BYTES;
        if (pageIdx >= _maxPages) {
            return false;
        }
        if (_pages[pageIdx] == nullptr && !allocatePage(pageIdx)) {
            return false;
        }

        size_t spaceInPage = AUDIO_PAGE_SIZE_BYTES - pageOffset;
        size_t remaining = len - offset;
        size_t toCopy = (remaining < spaceInPage) ? remaining : spaceInPage;
        memcpy(_pages[pageIdx] + pageOffset, data + offset, toCopy);
        _rawAudioBytes += toCopy;
        offset += toCopy;
    }
    return true;
}

void AudioRecorder::applyDcBlocker(int16_t* samples, size_t count) {
    if (samples == nullptr || count == 0) {
        return;
    }

    // Filtro pasa-altos IIR de 1er orden en punto fijo Q8 (fc ~51 Hz @ 16 kHz)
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
    header.audioFormat = 1; // Linear PCM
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

    if (_isPagedMode) {
        // Liberar cualquier resto de grabación anterior y calcular páginas disponibles con holgura TLS
        releaseBuffer();
        size_t freeHeap = ESP.getFreeHeap();
        const size_t tlsMargin = 56000UL;
        uint8_t possiblePages = (freeHeap > tlsMargin)
            ? (uint8_t)((freeHeap - tlsMargin) / AUDIO_PAGE_SIZE_BYTES)
            : 6;
        if (possiblePages > AUDIO_MAX_PAGES) possiblePages = AUDIO_MAX_PAGES;
        if (possiblePages < 6) possiblePages = 6;

        _maxPages = possiblePages;
        _maxRawAudioBytes = (size_t)_maxPages * AUDIO_PAGE_SIZE_BYTES;

        if (!allocatePage(0)) {
            Serial.println(F("[RECORDER] Error: No se pudo asignar la primera página de audio"));
            return false;
        }
    } else if (_psramWavBuffer == nullptr) {
        Serial.println(F("[RECORDER] Error: Buffer PSRAM no disponible"));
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

    populateWavHeader(_wavHeader, _recSampleRate, _recBitsPerSample, AUDIO_CHANNELS, 0);
    if (!_isPagedMode && _psramWavBuffer != nullptr) {
        memcpy(_psramWavBuffer, &_wavHeader, sizeof(WavHeader));
    }

    Serial.printf("[RECORDER] Grabación iniciada (capacidad: %u.0 s | Heap libre: %u KB)...\n",
                  (unsigned int)(getMaxDurationMs() / 1000UL),
                  (unsigned int)(ESP.getFreeHeap() / 1024));
    return true;
}

bool AudioRecorder::recordStep() {
    if (!_isRecording || _driver == nullptr) {
        return false;
    }

    const size_t chunkSizeSamples = 512;
    const size_t chunkSizeBytes = chunkSizeSamples * sizeof(int16_t);
    const size_t outputBytesNeeded = _useCompactFormat ? (chunkSizeSamples / 2) : chunkSizeBytes;

    if ((_rawAudioBytes + outputBytesNeeded) > _maxRawAudioBytes) {
        Serial.println(F("[RECORDER] Límite de 15 s alcanzado, finalizando grabación."));
        stopRecording();
        return false;
    }

    int16_t sampleChunk[chunkSizeSamples];
    size_t bytesRead = 0;

    bool ok = _driver->readSamples(sampleChunk, chunkSizeBytes, &bytesRead, pdMS_TO_TICKS(100));
    if (ok && bytesRead > 0) {
        size_t samplesRead = bytesRead / sizeof(int16_t);
        applyDcBlocker(sampleChunk, samplesRead);
        I2SAudioDriver::applyDigitalGain(sampleChunk, samplesRead, _digitalGain, &_softLimitedCount);

        if (_useCompactFormat) {
            uint8_t compactOut[chunkSizeSamples / 2];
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
                compactOut[outCount++] = (uint8_t)scaled;
            }

            if (!appendCompactBytes(compactOut, outCount)) {
                Serial.println(F("[RECORDER] Buffer paginado lleno, finalizando grabación."));
                stopRecording();
                return false;
            }
        } else if (_psramWavBuffer != nullptr) {
            for (size_t i = 0; i < samplesRead; i++) {
                int32_t s = (int32_t)sampleChunk[i];
                int32_t mag = (s < 0) ? -s : s;
                if (mag > _peakAmplitude) {
                    _peakAmplitude = mag;
                }
                _sumSquares += (uint64_t)((int64_t)s * (int64_t)s);
                _recordedSampleCount++;
            }
            memcpy(_psramWavBuffer + sizeof(WavHeader) + _rawAudioBytes, sampleChunk, bytesRead);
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
    populateWavHeader(_wavHeader, _recSampleRate, _recBitsPerSample, AUDIO_CHANNELS, _rawAudioBytes);
    _currentWavSize = sizeof(WavHeader) + _rawAudioBytes;

    if (!_isPagedMode && _psramWavBuffer != nullptr) {
        memcpy(_psramWavBuffer, &_wavHeader, sizeof(WavHeader));
    }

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

    Serial.printf("[RECORDER] Grabación finalizada: %u bytes (%u ms, %u págs) | Gain=%.1fx | Pico=%u%% | RMS=%u%% | SoftLim=%u%s\n",
                  (unsigned int)_currentWavSize,
                  (unsigned int)durationMs,
                  (unsigned int)_allocatedPages,
                  _digitalGain,
                  (unsigned int)peakPct,
                  (unsigned int)rmsPct,
                  (unsigned int)_softLimitedCount,
                  levelTag);
}

size_t AudioRecorder::getPageBytes(uint8_t pageIndex, const uint8_t** outPtr) const {
    if (outPtr != nullptr) {
        *outPtr = nullptr;
    }
    if (!_isPagedMode || pageIndex >= _allocatedPages || _pages[pageIndex] == nullptr) {
        return 0;
    }
    size_t pageStart = (size_t)pageIndex * AUDIO_PAGE_SIZE_BYTES;
    if (pageStart >= _rawAudioBytes) {
        return 0;
    }
    size_t validBytes = _rawAudioBytes - pageStart;
    if (validBytes > AUDIO_PAGE_SIZE_BYTES) {
        validBytes = AUDIO_PAGE_SIZE_BYTES;
    }
    if (outPtr != nullptr) {
        *outPtr = _pages[pageIndex];
    }
    return validBytes;
}

uint32_t AudioRecorder::getDurationMs() const {
    if (_rawAudioBytes == 0) {
        return 0;
    }
    uint32_t bytesPerSec = _recSampleRate * AUDIO_CHANNELS * (_recBitsPerSample / 8);
    return (uint32_t)(((uint64_t)_rawAudioBytes * 1000ULL) / bytesPerSec);
}

uint32_t AudioRecorder::getMaxDurationMs() const {
    uint32_t bytesPerSec = _recSampleRate * AUDIO_CHANNELS * (_recBitsPerSample / 8);
    if (bytesPerSec == 0) {
        return AUDIO_MAX_RECORD_SECS * 1000UL;
    }
    return (uint32_t)(((uint64_t)_maxRawAudioBytes * 1000ULL) / bytesPerSec);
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
    bool releasedAny = false;

    for (uint8_t i = 0; i < AUDIO_MAX_PAGES; i++) {
        if (_pages[i] != nullptr) {
            free(_pages[i]);
            _pages[i] = nullptr;
            releasedAny = true;
        }
    }
    _allocatedPages = 0;

    if (!_isPagedMode && _psramWavBuffer != nullptr) {
        // En PSRAM conservamos el buffer contiguo; solo limpiamos tamaño lógico
    }

    _currentWavSize = 0;
    _rawAudioBytes = 0;

    if (releasedAny) {
        Serial.printf("[RECORDER] Páginas WAV liberadas (Heap libre ahora: %u KB)\n",
                      (unsigned int)(ESP.getFreeHeap() / 1024));
    }
}

void AudioRecorder::clear() {
    releaseBuffer();
    if (_psramWavBuffer != nullptr) {
        free(_psramWavBuffer);
        _psramWavBuffer = nullptr;
        _psramBufferCapacity = 0;
    }
    _peakAmplitude = 0;
    _sumSquares = 0;
    _recordedSampleCount = 0;
    _softLimitedCount = 0;
    _dcInitialized = false;
    _dcPrevX = 0;
    _dcPrevYQ8 = 0;
}
