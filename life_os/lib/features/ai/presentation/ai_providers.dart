import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/crypto_providers.dart';
import '../../calendar/presentation/calendar_provider.dart';
import '../../finance/presentation/finance_provider.dart';
import '../../notes/presentation/notes_provider.dart';
import '../../projects/presentation/projects_provider.dart';
import '../../settings/presentation/settings_provider.dart';
import '../../tasks/presentation/tasks_provider.dart';
import '../data/api_usage_tracker_service.dart';
import '../data/daily_briefing_service.dart';
import '../data/fallback_llm_service.dart';
import '../data/gemini_llm_service.dart';
import '../data/groq_llm_service.dart';
import '../data/kev_action_dispatcher.dart';
import '../data/kev_llm_service.dart';
import '../data/mock_llm_service.dart';
import '../domain/daily_briefing.dart';

/// Disponibilidad de claves y nombres de modelos configurados en `.env`.
class AiProviderAvailability {
  final bool hasGeminiKey;
  final bool hasGroqKey;
  final String geminiModel;
  final String groqModel;

  const AiProviderAvailability({
    required this.hasGeminiKey,
    required this.hasGroqKey,
    required this.geminiModel,
    required this.groqModel,
  });
}

final aiProviderAvailabilityProvider = Provider<AiProviderAvailability>((ref) {
  String? geminiKey;
  String? groqKey;
  String geminiModel = 'gemini-3.6-flash';

  try {
    geminiKey = dotenv.env['GEMINI_API_KEY'];
    groqKey = dotenv.env['GROQ_API_KEY'];
    final customGeminiModel = dotenv.env['GEMINI_MODEL'];
    if (customGeminiModel != null && customGeminiModel.trim().isNotEmpty) {
      geminiModel = customGeminiModel.trim();
    }
  } catch (_) {}

  final validGemini = geminiKey != null &&
      geminiKey.isNotEmpty &&
      geminiKey != 'your-gemini-api-key-here';
  final validGroq = groqKey != null &&
      groqKey.isNotEmpty &&
      groqKey != 'your-groq-api-key-here';

  return AiProviderAvailability(
    hasGeminiKey: validGemini,
    hasGroqKey: validGroq,
    geminiModel: geminiModel,
    groqModel: 'openai/gpt-oss-20b',
  );
});

/// Proveedor del servicio de inferencia de Kev con soporte de LLM predeterminado
/// seleccionable en Ajustes y Fallback automático bidireccional (`Groq ⇄ Gemini`).
final kevLlmServiceProvider = Provider<KevLlmService>((ref) {
  final settings = ref.watch(appSettingsProvider);

  String? geminiKey;
  String? groqKey;
  try {
    geminiKey = dotenv.env['GEMINI_API_KEY'];
    groqKey = dotenv.env['GROQ_API_KEY'];
  } catch (_) {}

  final validGemini = geminiKey != null &&
      geminiKey.isNotEmpty &&
      geminiKey != 'your-gemini-api-key-here';
  final validGroq = groqKey != null &&
      groqKey.isNotEmpty &&
      groqKey != 'your-groq-api-key-here';

  void recordUsage(event) {
    ref.read(apiUsageProvider.notifier).recordPostUsage(event);
  }

  final KevLlmService? geminiService = validGemini
      ? GeminiLlmService(
          apiKey: geminiKey,
          onUsageRecorded: recordUsage,
        )
      : null;

  final KevLlmService? groqService = validGroq
      ? GroqLlmService(
          apiKey: groqKey,
          onUsageRecorded: recordUsage,
        )
      : null;

  if (geminiService == null && groqService == null) {
    debugPrint(
        '📦 [Kev AI] Sin claves de API configuradas -> Modo Mock Local (Offline)');
    return MockLlmService();
  }

  final preferGroq =
      settings.defaultLlmProvider == KevLlmProviderPreference.groq;
  final KevLlmService? primary = preferGroq ? groqService : geminiService;
  final KevLlmService? secondary = preferGroq ? geminiService : groqService;

  if (primary != null && secondary != null) {
    if (settings.llmFallbackEnabled) {
      debugPrint(
        '🛡️ [Kev AI] Primario: ${primary.providerName} -> Fallback activo: ${secondary.providerName}',
      );
      return FallbackLlmService(
        primary: primary,
        fallback: secondary,
      );
    }
    debugPrint('🎯 [Kev AI] Primario exclusivo (sin fallback): ${primary.providerName}');
    return primary;
  }

  // Solo una de las dos API keys está disponible en `.env`
  final singleAvailable = primary ?? secondary!;
  debugPrint('✨ [Kev AI] Conectado a único proveedor disponible: ${singleAvailable.providerName}');
  return singleAvailable;
});

/// Retorna el nombre del motor de inferencia activo para visualización en la UI.
final activeLlmProviderNameProvider = Provider<String>((ref) {
  final service = ref.watch(kevLlmServiceProvider);
  return service.providerName;
});

/// Proveedor del servicio de síntesis de briefing diario.
final dailyBriefingServiceProvider = Provider<DailyBriefingService>((ref) {
  return DailyBriefingService(
    taskRepository: ref.watch(taskRepositoryProvider),
    calendarRepository: ref.watch(calendarRepositoryProvider),
    financeRepository: ref.watch(financeRepositoryProvider),
    vault: ref.watch(keyVaultServiceProvider),
  );
});

/// Proveedor del resumen matutino inteligente (Daily Briefing) para el día actual.
final dailyBriefingProvider = FutureProvider<DailyBriefing>((ref) async {
  final service = ref.watch(dailyBriefingServiceProvider);
  return service.generateBriefing();
});

/// Proveedor del despachador de acciones tipadas de Kev.
///
/// Conecta la intención interpretada por Kev con los repositorios criptográficos
/// E2EE del sistema (`TaskRepository`, `NoteRepository`, `ProjectRepository`,
/// `CalendarRepository`, `FinanceRepository`), utilizando la clave activa
/// de la sesión provista por [keyVaultServiceProvider].
final kevActionDispatcherProvider = Provider<KevActionDispatcher>((ref) {
  return KevActionDispatcher(
    taskRepository: ref.watch(taskRepositoryProvider),
    noteRepository: ref.watch(noteRepositoryProvider),
    projectRepository: ref.watch(projectRepositoryProvider),
    calendarRepository: ref.watch(calendarRepositoryProvider),
    financeRepository: ref.watch(financeRepositoryProvider),
    vault: ref.watch(keyVaultServiceProvider),
    dailyBriefingService: ref.watch(dailyBriefingServiceProvider),
  );
});
