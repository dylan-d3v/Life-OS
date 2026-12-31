/// Modelos de dominio para el Módulo de Configuración Remota del Satélite ESP32.
///
/// Transporta parámetros físicos seguros y preferencias de IA entre la app
/// multiplataforma (Android / Windows) y el satélite ESP32 a través de
/// `Supabase Auth user_metadata` (`life_os_esp32_config_v1` y `life_os_esp32_status_v1`).
library;

class Esp32ConfigCatalog {
  static const double minSafeSpeakerVolume = 0.10; // 10%
  static const double maxSafeSpeakerVolume = 0.45; // 45% tope físico 8Ω 0.5W @ 3.3V

  static const double minMicGain = 2.5;
  static const double maxMicGain = 15.0;

  static const int minSafeOledBrightnessPct = 15; // 0x26 evita apagado en GME12864
  static const int maxActiveOledBrightnessPct = 100;
  static const int maxSleepOledBrightnessPct = 85;

  static const int minSleepTimeoutSec = 15;
  static const int maxSleepTimeoutSec = 120;

  static const List<String> groqModelPresets = [
    'openai/gpt-oss-20b',
    'openai/gpt-oss-120b',
    'qwen/qwen3.8-27b',
  ];

  static const List<String> geminiModelPresets = [
    'gemini-3.6-flash',
    'gemini-3.8-flash',
    'gemini-3.5-flash-lite',
    'gemini-2.5-flash',
  ];

  static const List<String> geminiTtsVoices = [
    'Kore',
    'Puck',
    'Aoede',
    'Charon',
    'Fenrir',
  ];
}

class Esp32RemoteConfig {
  final int version;
  final double speakerVolume; // 0.10 .. 0.45
  final double micGain; // 2.5 .. 15.0
  final bool ttsEnabled;
  final String ttsVoice;
  final int oledBrightnessPct; // 15 .. 100
  final int oledSleepBrightnessPct; // 15 .. 85
  final bool oledInverted;
  final String defaultLlmProvider; // 'groq' | 'gemini'
  final bool llmFallbackEnabled;
  final String groqModel;
  final String geminiModel;
  final int inactivitySleepSec; // 15 .. 120
  final int updatedAtMs;

  const Esp32RemoteConfig({
    this.version = 0,
    this.speakerVolume = 0.45,
    this.micGain = 7.5,
    this.ttsEnabled = true,
    this.ttsVoice = 'Kore',
    this.oledBrightnessPct = 81,
    this.oledSleepBrightnessPct = 56,
    this.oledInverted = false,
    this.defaultLlmProvider = 'gemini',
    this.llmFallbackEnabled = true,
    this.groqModel = 'openai/gpt-oss-20b',
    this.geminiModel = 'gemini-3.6-flash',
    this.inactivitySleepSec = 30,
    this.updatedAtMs = 0,
  });

  int get speakerVolumePercent => (speakerVolume * 100).round().clamp(10, 45);

  bool get isGroqPrimary => defaultLlmProvider == 'groq';

  String get primaryModelName => isGroqPrimary ? groqModel : geminiModel;
  String get fallbackModelName => isGroqPrimary ? geminiModel : groqModel;

  /// Garantiza que todos los parámetros respeten los límites físicos seguros del hardware.
  Esp32RemoteConfig clamped() {
    final cleanVoice = ttsVoice.trim().isEmpty ? 'Kore' : ttsVoice.trim();
    final cleanGroq =
        groqModel.trim().isEmpty ? 'openai/gpt-oss-20b' : groqModel.trim();
    final cleanGemini =
        geminiModel.trim().isEmpty ? 'gemini-3.6-flash' : geminiModel.trim();
    final cleanProvider =
        defaultLlmProvider.trim().toLowerCase() == 'groq' ? 'groq' : 'gemini';

    return Esp32RemoteConfig(
      version: version < 0 ? 0 : version,
      speakerVolume: speakerVolume.clamp(
        Esp32ConfigCatalog.minSafeSpeakerVolume,
        Esp32ConfigCatalog.maxSafeSpeakerVolume,
      ),
      micGain: micGain.clamp(
        Esp32ConfigCatalog.minMicGain,
        Esp32ConfigCatalog.maxMicGain,
      ),
      ttsEnabled: ttsEnabled,
      ttsVoice: cleanVoice,
      oledBrightnessPct: oledBrightnessPct.clamp(
        Esp32ConfigCatalog.minSafeOledBrightnessPct,
        Esp32ConfigCatalog.maxActiveOledBrightnessPct,
      ),
      oledSleepBrightnessPct: oledSleepBrightnessPct.clamp(
        Esp32ConfigCatalog.minSafeOledBrightnessPct,
        Esp32ConfigCatalog.maxSleepOledBrightnessPct,
      ),
      oledInverted: oledInverted,
      defaultLlmProvider: cleanProvider,
      llmFallbackEnabled: llmFallbackEnabled,
      groqModel: cleanGroq,
      geminiModel: cleanGemini,
      inactivitySleepSec: inactivitySleepSec.clamp(
        Esp32ConfigCatalog.minSleepTimeoutSec,
        Esp32ConfigCatalog.maxSleepTimeoutSec,
      ),
      updatedAtMs: updatedAtMs,
    );
  }

  Esp32RemoteConfig copyWith({
    int? version,
    double? speakerVolume,
    double? micGain,
    bool? ttsEnabled,
    String? ttsVoice,
    int? oledBrightnessPct,
    int? oledSleepBrightnessPct,
    bool? oledInverted,
    String? defaultLlmProvider,
    bool? llmFallbackEnabled,
    String? groqModel,
    String? geminiModel,
    int? inactivitySleepSec,
    int? updatedAtMs,
  }) {
    return Esp32RemoteConfig(
      version: version ?? this.version,
      speakerVolume: speakerVolume ?? this.speakerVolume,
      micGain: micGain ?? this.micGain,
      ttsEnabled: ttsEnabled ?? this.ttsEnabled,
      ttsVoice: ttsVoice ?? this.ttsVoice,
      oledBrightnessPct: oledBrightnessPct ?? this.oledBrightnessPct,
      oledSleepBrightnessPct:
          oledSleepBrightnessPct ?? this.oledSleepBrightnessPct,
      oledInverted: oledInverted ?? this.oledInverted,
      defaultLlmProvider: defaultLlmProvider ?? this.defaultLlmProvider,
      llmFallbackEnabled: llmFallbackEnabled ?? this.llmFallbackEnabled,
      groqModel: groqModel ?? this.groqModel,
      geminiModel: geminiModel ?? this.geminiModel,
      inactivitySleepSec: inactivitySleepSec ?? this.inactivitySleepSec,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    ).clamped();
  }

  bool hasSameParametersAs(Esp32RemoteConfig other) {
    final a = clamped();
    final b = other.clamped();
    return (a.speakerVolume - b.speakerVolume).abs() < 0.005 &&
        (a.micGain - b.micGain).abs() < 0.05 &&
        a.ttsEnabled == b.ttsEnabled &&
        a.ttsVoice == b.ttsVoice &&
        a.oledBrightnessPct == b.oledBrightnessPct &&
        a.oledSleepBrightnessPct == b.oledSleepBrightnessPct &&
        a.oledInverted == b.oledInverted &&
        a.defaultLlmProvider == b.defaultLlmProvider &&
        a.llmFallbackEnabled == b.llmFallbackEnabled &&
        a.groqModel == b.groqModel &&
        a.geminiModel == b.geminiModel &&
        a.inactivitySleepSec == b.inactivitySleepSec;
  }

  Map<String, dynamic> toJson() {
    final c = clamped();
    return {
      'v': c.version,
      'vol': double.parse(c.speakerVolume.toStringAsFixed(2)),
      'mic_gain': double.parse(c.micGain.toStringAsFixed(1)),
      'tts_on': c.ttsEnabled,
      'tts_voice': c.ttsVoice,
      'oled_br': c.oledBrightnessPct,
      'oled_sbr': c.oledSleepBrightnessPct,
      'oled_inv': c.oledInverted,
      'llm_def': c.defaultLlmProvider,
      'llm_fb': c.llmFallbackEnabled,
      'groq_m': c.groqModel,
      'gem_m': c.geminiModel,
      'sleep_s': c.inactivitySleepSec,
      'u_ms': c.updatedAtMs,
    };
  }

  factory Esp32RemoteConfig.fromJson(Map<String, dynamic> json) {
    return Esp32RemoteConfig(
      version: (json['v'] as num?)?.toInt() ?? 0,
      speakerVolume: (json['vol'] as num?)?.toDouble() ?? 0.45,
      micGain: (json['mic_gain'] as num?)?.toDouble() ?? 7.5,
      ttsEnabled: json['tts_on'] as bool? ?? true,
      ttsVoice: json['tts_voice'] as String? ?? 'Kore',
      oledBrightnessPct: (json['oled_br'] as num?)?.toInt() ?? 81,
      oledSleepBrightnessPct: (json['oled_sbr'] as num?)?.toInt() ?? 56,
      oledInverted: json['oled_inv'] as bool? ?? false,
      defaultLlmProvider: json['llm_def'] as String? ?? 'gemini',
      llmFallbackEnabled: json['llm_fb'] as bool? ?? true,
      groqModel: json['groq_m'] as String? ?? 'openai/gpt-oss-20b',
      geminiModel: json['gem_m'] as String? ?? 'gemini-3.6-flash',
      inactivitySleepSec: (json['sleep_s'] as num?)?.toInt() ?? 30,
      updatedAtMs: (json['u_ms'] as num?)?.toInt() ?? 0,
    ).clamped();
  }
}

/// Telemetría y acuse de recibo (`ACK`) publicado por el ESP32 tras aplicar una versión remota.
class Esp32RemoteStatus {
  final int appliedVersion;
  final DateTime? lastSeenAt;
  final String firmwareVersion;
  final int? freeHeapKb;
  final int? wifiRssi;
  final String? activeLlmModel;

  const Esp32RemoteStatus({
    this.appliedVersion = 0,
    this.lastSeenAt,
    this.firmwareVersion = '1.2',
    this.freeHeapKb,
    this.wifiRssi,
    this.activeLlmModel,
  });

  bool get hasReportedOnce => appliedVersion > 0 || lastSeenAt != null;

  factory Esp32RemoteStatus.fromJson(Map<String, dynamic> json) {
    DateTime? seen;
    final seenSec = (json['seen_s'] as num?)?.toInt();
    final seenMs = (json['seen_ms'] as num?)?.toInt();
    if (seenMs != null && seenMs > 1700000000000) {
      seen = DateTime.fromMillisecondsSinceEpoch(seenMs);
    } else if (seenSec != null && seenSec > 1700000000) {
      seen = DateTime.fromMillisecondsSinceEpoch(seenSec * 1000);
    }

    return Esp32RemoteStatus(
      appliedVersion: (json['applied_v'] as num?)?.toInt() ?? 0,
      lastSeenAt: seen,
      firmwareVersion: json['fw'] as String? ?? '1.2',
      freeHeapKb: (json['heap_kb'] as num?)?.toInt(),
      wifiRssi: (json['rssi'] as num?)?.toInt(),
      activeLlmModel: json['llm'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'applied_v': appliedVersion,
        if (lastSeenAt != null)
          'seen_s': (lastSeenAt!.millisecondsSinceEpoch ~/ 1000),
        'fw': firmwareVersion,
        if (freeHeapKb != null) 'heap_kb': freeHeapKb,
        if (wifiRssi != null) 'rssi': wifiRssi,
        if (activeLlmModel != null) 'llm': activeLlmModel,
      };
}
