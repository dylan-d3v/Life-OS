import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import '../domain/esp32_remote_config.dart';

/// Interfaz desacoplada para reproducir bytes WAV en memoria (Windows/Android o Fake en tests).
abstract class AudioPreviewBackend {
  Future<void> playWavBytes(Uint8List wavBytes, {required double volume});
  Future<void> stop();
  Future<void> dispose();
}

/// Implementación nativa multiplataforma sobre `MethodChannel("com.example.life_os/native_system")`:
/// - Windows: `winmm.lib` (`PlaySoundA` en memoria, 0 dependencias C++20/WinRT).
/// - Android: `android.media.MediaPlayer` nativo.
class NativeMethodChannelAudioBackend implements AudioPreviewBackend {
  static const MethodChannel _channel =
      MethodChannel('com.example.life_os/native_system');

  static Uint8List _scaleWavPcm16(Uint8List wavBytes, double volume) {
    final vol = volume.clamp(0.0, 1.0);
    if (wavBytes.length <= 44 || (vol - 1.0).abs() < 0.005) {
      return wavBytes;
    }
    final out = Uint8List.fromList(wavBytes);
    final bd = ByteData.sublistView(out);
    for (int offset = 44; offset + 1 < out.length; offset += 2) {
      final sample = bd.getInt16(offset, Endian.little);
      final scaled = (sample * vol).round().clamp(-32767, 32767);
      bd.setInt16(offset, scaled, Endian.little);
    }
    return out;
  }

  @override
  Future<void> playWavBytes(Uint8List wavBytes, {required double volume}) async {
    final scaledWav = _scaleWavPcm16(wavBytes, volume);
    await _channel.invokeMethod<bool>('playWavPreview', {'bytes': scaledWav});
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<bool>('stopWavPreview');
  }

  @override
  Future<void> dispose() async {
    try {
      await _channel.invokeMethod<bool>('stopWavPreview');
    } catch (_) {}
  }
}

/// Implementación silenciosa segura para entornos `flutter test` sin dispositivo de audio.
class NoopAudioPreviewBackend implements AudioPreviewBackend {
  @override
  Future<void> playWavBytes(Uint8List wavBytes, {required double volume}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class VoicePreviewResult {
  final bool success;
  final bool fromCache;
  final String message;

  const VoicePreviewResult({
    required this.success,
    required this.fromCache,
    required this.message,
  });
}

/// Servicio de vista previa de audio para el Módulo de Configuración Remota del ESP32.
///
/// Permite:
/// 1. Probar el nivel de volumen (`10%..45%`) reproduciendo localmente (0 ms, $0)
///    el mismo arpegio de confirmación `Do5 -> Mi5 -> Sol5` del firmware del ESP32.
/// 2. Escuchar cada timbre de voz de Kev (`Kore`, `Puck`, `Aoede`, `Charon`, `Fenrir`)
///    usando `gemini-2.5-flash-preview-tts` (24 kHz PCM) con caché en memoria.
class Esp32AudioPreviewService {
  static const String ttsModel = 'gemini-2.5-flash-preview-tts';

  final AudioPreviewBackend _backend;
  final http.Client _httpClient;
  final String? Function() _apiKeyProvider;

  final Map<String, Uint8List> _voiceWavCache = <String, Uint8List>{};
  Uint8List? _cachedSuccessToneWav;

  Esp32AudioPreviewService({
    AudioPreviewBackend? backend,
    http.Client? httpClient,
    String? Function()? apiKeyProvider,
  })  : _backend = backend ?? _defaultBackend(),
        _httpClient = httpClient ?? http.Client(),
        _apiKeyProvider = apiKeyProvider ?? _readGeminiApiKeyFromEnv;

  static AudioPreviewBackend _defaultBackend() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return NoopAudioPreviewBackend();
    }
    return NativeMethodChannelAudioBackend();
  }

  static String? _readGeminiApiKeyFromEnv() {
    try {
      final k = dotenv.env['GEMINI_API_KEY']?.trim();
      if (k != null && k.isNotEmpty && k != 'your-gemini-api-key-here') {
        return k;
      }
    } catch (_) {}
    return null;
  }

  bool isVoiceCached(String voiceName) => _voiceWavCache.containsKey(voiceName);

  /// Mapea el rango físico seguro del ESP32 (`0.10 .. 0.45`) a un rango audible
  /// claro en los parlantes de Windows/Android (`0.22 .. 1.00`) para comparar niveles.
  static double mapEsp32VolumeToPreviewVolume(double esp32SpeakerVolume) {
    final clamped = esp32SpeakerVolume.clamp(
      Esp32ConfigCatalog.minSafeSpeakerVolume,
      Esp32ConfigCatalog.maxSafeSpeakerVolume,
    );
    final ratio = (clamped - Esp32ConfigCatalog.minSafeSpeakerVolume) /
        (Esp32ConfigCatalog.maxSafeSpeakerVolume -
            Esp32ConfigCatalog.minSafeSpeakerVolume);
    return (0.22 + (ratio * 0.78)).clamp(0.22, 1.0);
  }

  /// Construye un archivo WAV RIFF estándar de 44 bytes alrededor de muestras PCM 16-bit mono.
  static Uint8List buildWavFromPcm16(
    Uint8List pcmBytes, {
    int sampleRate = 24000,
    int channels = 1,
    int bitsPerSample = 16,
  }) {
    final dataLength = pcmBytes.length;
    final byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    final blockAlign = channels * (bitsPerSample ~/ 8);
    final wav = Uint8List(44 + dataLength);
    final bd = ByteData.sublistView(wav);

    // RIFF header
    wav.setRange(0, 4, ascii.encode('RIFF'));
    bd.setUint32(4, 36 + dataLength, Endian.little);
    wav.setRange(8, 12, ascii.encode('WAVE'));

    // fmt subchunk
    wav.setRange(12, 16, ascii.encode('fmt '));
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // PCM
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, byteRate, Endian.little);
    bd.setUint16(32, blockAlign, Endian.little);
    bd.setUint16(34, bitsPerSample, Endian.little);

    // data subchunk
    wav.setRange(36, 40, ascii.encode('data'));
    bd.setUint32(40, dataLength, Endian.little);
    wav.setRange(44, 44 + dataLength, pcmBytes);

    return wav;
  }

  /// Sintetiza en Dart puro el arpegio `SystemTone::SUCCESS` del ESP32 (`Do5 -> Mi5 -> Sol5`)
  /// a 16 kHz / 16-bit PCM mono sin requerir internet ni archivos externos.
  static Uint8List synthesizeEsp32SuccessToneWav() {
    const int sampleRate = 16000;
    const notes = <(double hz, int durMs, double amp)>[
      (523.25, 85, 0.55), // Do5
      (0.0, 20, 0.0),
      (659.25, 85, 0.62), // Mi5
      (0.0, 20, 0.0),
      (783.99, 190, 0.72), // Sol5
    ];

    int totalSamples = 0;
    for (final n in notes) {
      totalSamples += (sampleRate * n.$2) ~/ 1000;
    }

    final pcmBytes = Uint8List(totalSamples * 2);
    final bd = ByteData.sublistView(pcmBytes);
    int sampleOffset = 0;

    for (final note in notes) {
      final count = (sampleRate * note.$2) ~/ 1000;
      final freq = note.$1;
      final amp = note.$3;
      const fadeSamples = 80; // ~5 ms anti-clic

      for (int i = 0; i < count; i++) {
        int s16 = 0;
        if (freq > 0.0) {
          double env = 1.0;
          if (i < fadeSamples) {
            env = i / fadeSamples;
          } else if (i > count - fadeSamples) {
            env = (count - i) / fadeSamples;
          }
          final t = i / sampleRate;
          final wave = 0.85 * math.sin(2.0 * math.pi * freq * t) +
              0.15 * math.sin(4.0 * math.pi * freq * t);
          s16 = (wave * 30000.0 * amp * env).round().clamp(-32767, 32767);
        }
        bd.setInt16(sampleOffset * 2, s16, Endian.little);
        sampleOffset++;
      }
    }

    return buildWavFromPcm16(pcmBytes, sampleRate: sampleRate);
  }

  /// Reproduce el tono de referencia del ESP32 con el nivel actual del slider de volumen.
  Future<void> previewSpeakerVolume(double esp32SpeakerVolume) async {
    _cachedSuccessToneWav ??= synthesizeEsp32SuccessToneWav();
    final previewVol = mapEsp32VolumeToPreviewVolume(esp32SpeakerVolume);
    await _backend.playWavBytes(_cachedSuccessToneWav!, volume: previewVol);
  }

  /// Sintetiza (o recupera de caché RAM) y reproduce una muestra real de voz de Kev
  /// usando `gemini-2.5-flash-preview-tts` con el volumen escalado del slider.
  Future<VoicePreviewResult> previewTtsVoice({
    required String voiceName,
    required double esp32SpeakerVolume,
  }) async {
    final cleanVoice = voiceName.trim().isEmpty ? 'Kore' : voiceName.trim();
    final previewVol = mapEsp32VolumeToPreviewVolume(esp32SpeakerVolume);

    final cached = _voiceWavCache[cleanVoice];
    if (cached != null) {
      await _backend.playWavBytes(cached, volume: previewVol);
      return VoicePreviewResult(
        success: true,
        fromCache: true,
        message: 'Reproduciendo timbre "$cleanVoice" (desde caché local).',
      );
    }

    final apiKey = _apiKeyProvider();
    if (apiKey == null || apiKey.isEmpty) {
      return const VoicePreviewResult(
        success: false,
        fromCache: false,
        message:
            'Configura GEMINI_API_KEY en .env para escuchar la muestra real de voz TTS.',
      );
    }

    try {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$ttsModel:generateContent?key=$apiKey',
      );

      final body = jsonEncode({
        'contents': [
          {
            'parts': [
              {
                'text':
                    'Di en español natural y claro: Hola, soy Kev con la voz $cleanVoice. Así sonarán mis confirmaciones en tu satélite.',
              }
            ],
          }
        ],
        'generationConfig': {
          'responseModalities': ['AUDIO'],
          'speechConfig': {
            'voiceConfig': {
              'prebuiltVoiceConfig': {'voiceName': cleanVoice},
            },
          },
        },
      });

      final response = await _httpClient
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: body,
          )
          .timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        return VoicePreviewResult(
          success: false,
          fromCache: false,
          message:
              'No se pudo sintetizar la voz "$cleanVoice" (HTTP ${response.statusCode}).',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final candidates = decoded['candidates'] as List<dynamic>?;
      final parts = candidates?.firstOrNull?['content']?['parts'] as List<dynamic>?;
      Map<String, dynamic>? inlineData;
      if (parts != null) {
        for (final p in parts) {
          if (p is Map<String, dynamic> && p['inlineData'] is Map<String, dynamic>) {
            inlineData = p['inlineData'] as Map<String, dynamic>;
            break;
          }
        }
      }

      final b64Audio = inlineData?['data'] as String?;
      if (b64Audio == null || b64Audio.isEmpty) {
        return VoicePreviewResult(
          success: false,
          fromCache: false,
          message: 'Gemini TTS no devolvió audio para la voz "$cleanVoice".',
        );
      }

      final pcmBytes = base64Decode(b64Audio);
      final mime = (inlineData?['mimeType'] as String?) ?? '';
      int sampleRate = 24000;
      final rateMatch = RegExp(r'rate=(\d+)').firstMatch(mime);
      if (rateMatch != null) {
        sampleRate = int.tryParse(rateMatch.group(1) ?? '') ?? 24000;
      }

      final wavBytes = buildWavFromPcm16(pcmBytes, sampleRate: sampleRate);
      _voiceWavCache[cleanVoice] = wavBytes;

      await _backend.playWavBytes(wavBytes, volume: previewVol);
      return VoicePreviewResult(
        success: true,
        fromCache: false,
        message: 'Reproduciendo timbre "$cleanVoice" (Gemini 2.5 Flash TTS).',
      );
    } catch (e) {
      return VoicePreviewResult(
        success: false,
        fromCache: false,
        message: 'Error al probar la voz "$cleanVoice": $e',
      );
    }
  }

  Future<void> stop() => _backend.stop();

  Future<void> dispose() async {
    await _backend.dispose();
  }
}
