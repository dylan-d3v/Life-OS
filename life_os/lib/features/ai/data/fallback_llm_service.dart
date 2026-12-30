import 'package:flutter/foundation.dart';
import '../domain/kev_action.dart';
import 'kev_llm_service.dart';

/// Servicio encadenador de resiliencia (`Fallback Chain`) para el motor Kev.
///
/// Intenta primero con el proveedor [primary] elegido por el usuario en Ajustes
/// y, si ocurre un fallo recuperable de cuota/red/servidor (`HTTP 429`, `404`,
/// `5xx`, excepción de red o falta de clave), reintenta automáticamente en el
/// mismo segundo con el proveedor [fallback] (ej. Groq gratis -> Gemini pagado
/// o Gemini pagado -> Groq gratis).
class FallbackLlmService implements KevLlmService {
  final KevLlmService primary;
  final KevLlmService fallback;
  final void Function(String reason, String primaryName, String fallbackName)?
      onFallbackTriggered;

  const FallbackLlmService({
    required this.primary,
    required this.fallback,
    this.onFallbackTriggered,
  });

  @override
  String get providerName =>
      '${primary.providerName} ⇄ Fallback: ${fallback.providerName}';

  /// Determina si el resultado del proveedor primario amerita saltar al proveedor secundario.
  static bool isRecoverableFailure(KevAction action) {
    if (action is! UnknownAction) {
      return false;
    }
    final raw = action.rawName.trim().toLowerCase();
    // Saludos conversacionales o entrada vacía NO son errores del servidor
    if (raw == 'conversation' || raw == 'empty_input') {
      return false;
    }
    return raw.startsWith('http_error_') ||
        raw == 'network_exception' ||
        raw == 'auth_error' ||
        raw == 'empty_choices';
  }

  @override
  Future<KevAction> parseUserIntent(
    String userInput, {
    DateTime? referenceDateTime,
  }) async {
    final primaryResult = await primary.parseUserIntent(
      userInput,
      referenceDateTime: referenceDateTime,
    );

    if (!isRecoverableFailure(primaryResult)) {
      return primaryResult;
    }

    final reason = (primaryResult as UnknownAction).rawName;
    debugPrint(
      '🔄 [Kev Fallback] Primario "${primary.providerName}" falló ($reason). '
      'Saltando automáticamente a "${fallback.providerName}"...',
    );
    onFallbackTriggered?.call(
      reason,
      primary.providerName,
      fallback.providerName,
    );

    return fallback.parseUserIntent(
      userInput,
      referenceDateTime: referenceDateTime,
    );
  }
}
