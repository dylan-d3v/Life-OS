/// Modelos de dominio para la contabilidad exacta en centavos (`¢`) y
/// nano-dólares (`1 USD = 1,000,000,000 nanoUsd`, `1 ¢ = 10,000,000 nanoUsd`)
/// de cada llamada HTTP `POST` realizada a la API de inferencia (Gemini / Groq).
library;

class ApiUsageUnits {
  static const int nanoPerUsd = 1000000000; // 1e9
  static const int nanoPerCent = 10000000; // 1e7

  static double nanoToCents(int nanoUsd) => nanoUsd / nanoPerCent;
  static double nanoToUsd(int nanoUsd) => nanoUsd / nanoPerUsd;
  static int centsToNano(double cents) => (cents * nanoPerCent).round();

  /// Formatea un monto en nano-dólares priorizando centavos (`¢`):
  /// - `0` -> `"0.00 ¢"`
  /// - `< 1 ¢` -> 3 decimales (ej. `"0.034 ¢"`, `"0.415 ¢"`) para reflejar cada `POST`
  /// - `>= 1 ¢` -> 2 decimales (ej. `"4.82 ¢"`, `"125.40 ¢"`)
  static String formatCents(int nanoUsd, {bool showPlus = false}) {
    final cents = nanoToCents(nanoUsd);
    final sign = (showPlus && nanoUsd > 0) ? '+' : '';
    if (nanoUsd == 0) {
      return '${sign}0.00 ¢';
    }
    if (cents.abs() < 1.0) {
      return '$sign${cents.toStringAsFixed(3)} ¢';
    }
    return '$sign${cents.toStringAsFixed(2)} ¢';
  }

  /// Formatea el equivalente secundario en dólares estadounidenses con 4 decimales.
  static String formatUsd(int nanoUsd) {
    final usd = nanoToUsd(nanoUsd);
    if (usd.abs() >= 1.0) {
      return '\$${usd.toStringAsFixed(2)} USD';
    }
    return '\$${usd.toStringAsFixed(4)} USD';
  }

  static String formatDayKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String formatMonthKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$y-$m';
  }
}

/// Tarifa por millón de tokens (`1,000,000` tokens) en USD para un modelo LLM.
class ModelPricingRate {
  final double inputUsdPerMillion;
  final double cachedInputUsdPerMillion;
  final double outputUsdPerMillion;

  const ModelPricingRate({
    required this.inputUsdPerMillion,
    required this.cachedInputUsdPerMillion,
    required this.outputUsdPerMillion,
  });

  int calculateCostNanoUsd({
    required int promptTokens,
    required int completionTokens,
    int cachedPromptTokens = 0,
  }) {
    final safePrompt = promptTokens < 0 ? 0 : promptTokens;
    final safeCached = cachedPromptTokens.clamp(0, safePrompt);
    final billableInput = safePrompt - safeCached;
    final safeCompletion = completionTokens < 0 ? 0 : completionTokens;

    final inputUsd = (billableInput / 1000000.0) * inputUsdPerMillion;
    final cachedUsd = (safeCached / 1000000.0) * cachedInputUsdPerMillion;
    final outputUsd = (safeCompletion / 1000000.0) * outputUsdPerMillion;

    return ((inputUsd + cachedUsd + outputUsd) * ApiUsageUnits.nanoPerUsd)
        .round();
  }
}

/// Catálogo preconfigurado de precios oficiales por modelo (con `gemini-3.6-flash` por defecto).
class ModelPricingCatalog {
  static ModelPricingRate forModel(String model) {
    final m = model.trim().toLowerCase();

    // Familia Gemini 3.6 Flash / 3.5 Flash (Modelo principal del usuario)
    if (m.contains('3.6-flash') || m == 'gemini-3.5-flash') {
      return const ModelPricingRate(
        inputUsdPerMillion: 0.15,
        cachedInputUsdPerMillion: 0.0375,
        outputUsdPerMillion: 0.60,
      );
    }

    // Modelos Flash-Lite (3.5 / 3.1)
    if (m.contains('flash-lite')) {
      return const ModelPricingRate(
        inputUsdPerMillion: 0.075,
        cachedInputUsdPerMillion: 0.01875,
        outputUsdPerMillion: 0.30,
      );
    }

    // Gemini 4 Hydrogen / Argon
    if (m.contains('gemini-4-hydrogen') || m.contains('gemini-4-argon')) {
      return const ModelPricingRate(
        inputUsdPerMillion: 0.30,
        cachedInputUsdPerMillion: 0.075,
        outputUsdPerMillion: 1.20,
      );
    }

    // Gemini 4 Carbon / Neon / Pro
    if (m.contains('carbon') || m.contains('neon') || m.contains('pro')) {
      return const ModelPricingRate(
        inputUsdPerMillion: 1.25,
        cachedInputUsdPerMillion: 0.3125,
        outputUsdPerMillion: 10.00,
      );
    }

    // Gemini 2.0 Flash
    if (m.contains('2.0-flash')) {
      return const ModelPricingRate(
        inputUsdPerMillion: 0.10,
        cachedInputUsdPerMillion: 0.025,
        outputUsdPerMillion: 0.40,
      );
    }

    // Groq Cloud LLaMA 3.3 70B
    if (m.contains('llama-3.3-70b')) {
      return const ModelPricingRate(
        inputUsdPerMillion: 0.59,
        cachedInputUsdPerMillion: 0.59,
        outputUsdPerMillion: 0.79,
      );
    }

    // Fallback estándar Flash
    return const ModelPricingRate(
      inputUsdPerMillion: 0.15,
      cachedInputUsdPerMillion: 0.0375,
      outputUsdPerMillion: 0.60,
    );
  }
}

/// Evento emitido inmediatamente tras cada `POST` exitoso a la API de inferencia.
class ApiPostUsageEvent {
  final String provider;
  final String model;
  final int promptTokens;
  final int completionTokens;
  final int cachedPromptTokens;
  final bool isEstimated;
  final DateTime timestamp;

  const ApiPostUsageEvent({
    required this.provider,
    required this.model,
    required this.promptTokens,
    required this.completionTokens,
    this.cachedPromptTokens = 0,
    this.isEstimated = false,
    required this.timestamp,
  });

  int get totalTokens => promptTokens + completionTokens;

  /// Extrae el evento de uso desde el objeto JSON OpenAI-compatible devuelto por Gemini o Groq.
  /// Si el proveedor no incluyó `usage`, calcula una estimación conservadora por caracteres (~4 chars/token).
  factory ApiPostUsageEvent.fromHttpJson({
    required String provider,
    required String model,
    required Map<String, dynamic> responseJson,
    required String fallbackPromptText,
    required String fallbackResponseText,
    DateTime? timestamp,
  }) {
    final now = timestamp ?? DateTime.now();
    final usage = responseJson['usage'];
    if (usage is Map<String, dynamic>) {
      final promptTokens = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
      final completionTokens =
          (usage['completion_tokens'] as num?)?.toInt() ?? 0;
      int cachedTokens = 0;
      final details = usage['prompt_tokens_details'];
      if (details is Map<String, dynamic>) {
        cachedTokens = (details['cached_tokens'] as num?)?.toInt() ?? 0;
      }

      if (promptTokens > 0 || completionTokens > 0) {
        return ApiPostUsageEvent(
          provider: provider,
          model: model,
          promptTokens: promptTokens,
          completionTokens: completionTokens,
          cachedPromptTokens: cachedTokens,
          isEstimated: false,
          timestamp: now,
        );
      }
    }

    final estPrompt = (fallbackPromptText.length / 4).ceil();
    final estCompletion = (fallbackResponseText.length / 4).ceil().clamp(12, 5000);
    return ApiPostUsageEvent(
      provider: provider,
      model: model,
      promptTokens: estPrompt,
      completionTokens: estCompletion,
      cachedPromptTokens: 0,
      isEstimated: true,
      timestamp: now,
    );
  }
}

/// Libro mayor individual por dispositivo (ej. Celular Android o Laptop Windows)
/// para sumar ambos equipos sin conflictos de concurrencia.
class DeviceUsageLedger {
  final String deviceId;
  final String deviceLabel; // 'Android' o 'Windows'
  final int totalNanoUsd;
  final int totalPosts;
  final String monthKey;
  final int monthNanoUsd;
  final int monthPosts;
  final String dayKey;
  final int dayNanoUsd;
  final int dayPosts;
  final int updatedAtMs;

  const DeviceUsageLedger({
    required this.deviceId,
    required this.deviceLabel,
    this.totalNanoUsd = 0,
    this.totalPosts = 0,
    required this.monthKey,
    this.monthNanoUsd = 0,
    this.monthPosts = 0,
    required this.dayKey,
    this.dayNanoUsd = 0,
    this.dayPosts = 0,
    required this.updatedAtMs,
  });

  Map<String, dynamic> toJson() => {
        'id': deviceId,
        'lbl': deviceLabel,
        'tot_n': totalNanoUsd,
        'tot_p': totalPosts,
        'mk': monthKey,
        'm_n': monthNanoUsd,
        'm_p': monthPosts,
        'dk': dayKey,
        'd_n': dayNanoUsd,
        'd_p': dayPosts,
        'u_ms': updatedAtMs,
      };

  factory DeviceUsageLedger.fromJson(Map<String, dynamic> json) {
    return DeviceUsageLedger(
      deviceId: json['id'] as String? ?? 'unknown',
      deviceLabel: json['lbl'] as String? ?? 'Device',
      totalNanoUsd: (json['tot_n'] as num?)?.toInt() ?? 0,
      totalPosts: (json['tot_p'] as num?)?.toInt() ?? 0,
      monthKey: json['mk'] as String? ?? '1970-01',
      monthNanoUsd: (json['m_n'] as num?)?.toInt() ?? 0,
      monthPosts: (json['m_p'] as num?)?.toInt() ?? 0,
      dayKey: json['dk'] as String? ?? '1970-01-01',
      dayNanoUsd: (json['d_n'] as num?)?.toInt() ?? 0,
      dayPosts: (json['d_p'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['u_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Resumen unificado (Celular + Laptop + Calibración) listo para mostrarse en la UI de "Hoy".
class ApiUsageSnapshot {
  final int totalNanoUsd;
  final int totalPosts;
  final int monthNanoUsd;
  final int monthPosts;
  final int todayNanoUsd;
  final int todayPosts;
  final int calibrationBaseNanoUsd;
  final int? lastPostNanoUsd;
  final int? lastPostPromptTokens;
  final int? lastPostCompletionTokens;
  final String? lastPostModel;
  final DateTime? lastPostAt;
  final double? customInputUsdPerMillion;
  final double? customOutputUsdPerMillion;
  final int syncedDevicesCount;
  final bool isCloudSynced;

  const ApiUsageSnapshot({
    this.totalNanoUsd = 0,
    this.totalPosts = 0,
    this.monthNanoUsd = 0,
    this.monthPosts = 0,
    this.todayNanoUsd = 0,
    this.todayPosts = 0,
    this.calibrationBaseNanoUsd = 0,
    this.lastPostNanoUsd,
    this.lastPostPromptTokens,
    this.lastPostCompletionTokens,
    this.lastPostModel,
    this.lastPostAt,
    this.customInputUsdPerMillion,
    this.customOutputUsdPerMillion,
    this.syncedDevicesCount = 1,
    this.isCloudSynced = false,
  });

  String get formattedTotalCents => ApiUsageUnits.formatCents(totalNanoUsd);
  String get formattedTotalUsd => ApiUsageUnits.formatUsd(totalNanoUsd);
  String get formattedMonthCents => ApiUsageUnits.formatCents(monthNanoUsd);
  String get formattedTodayCents => ApiUsageUnits.formatCents(todayNanoUsd);
  String? get formattedLastPostCents => lastPostNanoUsd != null
      ? ApiUsageUnits.formatCents(lastPostNanoUsd!, showPlus: true)
      : null;
}
