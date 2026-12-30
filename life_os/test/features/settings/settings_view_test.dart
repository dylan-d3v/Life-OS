import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/core/auth/biometric_auth_service.dart';
import 'package:life_os/core/crypto/crypto.dart';
import 'package:life_os/core/providers/crypto_providers.dart';
import 'package:life_os/features/settings/presentation/settings_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnlockedVaultNotifier extends KeyVaultNotifier {
  final KeyVaultService unlockedVault;
  _UnlockedVaultNotifier(this.unlockedVault);

  @override
  KeyVaultService build() => unlockedVault;
}

class _ControllableBioAdapter implements BiometricPlatformAdapter {
  bool allowAuth;
  int calls = 0;
  _ControllableBioAdapter({required this.allowAuth});

  @override
  Future<BiometricAvailability> checkAvailability() async {
    return const BiometricAvailability(
      isAvailable: true,
      status: 'available',
      methodLabel: 'Windows Hello',
    );
  }

  @override
  Future<BiometricAuthResult> authenticate({
    required String title,
    required String reason,
  }) async {
    calls++;
    return BiometricAuthResult(authenticated: allowAuth);
  }
}

class _EnrolledBioStateNotifier extends BiometricEnrollmentNotifier {
  @override
  Future<BiometricEnrollmentState> build() async {
    return const BiometricEnrollmentState(
      isHardwareAvailable: true,
      hardwareStatus: 'available',
      methodLabel: 'Windows Hello',
      enrolledEmail: 'dylan@lifeos.app',
    );
  }
}

void main() {
  testWidgets(
      'SettingsView permite al usuario revelar y ocultar su clave criptográfica guardada (B2)',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final vault = KeyVaultService();
    final keyBytes = List<int>.generate(32, (i) => i + 1);
    final secretKey = SecretKey(keyBytes);
    final expectedBase64 = base64Encode(keyBytes);

    vault.setActiveKey(
      secretKey,
      masterPassword: 'MiClaveSecretaUsuario2026',
      derivedKeyBase64: expectedBase64,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultServiceProvider.overrideWith(
            () => _UnlockedVaultNotifier(vault),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SettingsView(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Por defecto la clave está oculta por seguridad
    expect(find.text('ESTADO: DESBLOQUEADA'), findsOneWidget);
    expect(find.text('Mostrar Clave Guardada'), findsOneWidget);
    expect(find.byKey(const Key('revealed_master_password')), findsNothing);
    expect(find.byKey(const Key('revealed_derived_key')), findsNothing);

    // Al pulsar "Mostrar Clave Guardada", se revela tanto la contraseña maestra como la clave derivada AES-256
    await tester.tap(find.byKey(const Key('toggle_show_saved_key_button')));
    await tester.pumpAndSettle();

    expect(find.text('Ocultar Clave'), findsOneWidget);
    expect(find.text('MiClaveSecretaUsuario2026'), findsOneWidget);
    expect(find.text(expectedBase64), findsOneWidget);

    // Al volver a pulsar, se oculta nuevamente
    await tester.tap(find.byKey(const Key('toggle_show_saved_key_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('revealed_master_password')), findsNothing);

    // Verificar nueva sección de Acceso Biométrico (Huella / Windows Hello)
    expect(
      find.text('Acceso Biométrico (Huella / Windows Hello)'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('enroll_biometrics_button')), findsOneWidget);
    expect(find.byKey(const Key('biometric_app_lock_switch')), findsOneWidget);

    // Fase 4 (F1 + G1): Verificar secciones de Kev IA y Respaldo de Datos en SettingsView
    expect(find.text('Asistente Inteligente Kev'), findsOneWidget);
    expect(find.byKey(const Key('kev_fab_visible_switch')), findsOneWidget);
    expect(find.byKey(const Key('kev_persistent_notif_switch')), findsOneWidget);
    expect(find.byKey(const Key('kev_floating_bubble_switch')), findsOneWidget);
    expect(
        find.byKey(const Key('grant_overlay_permission_button')), findsOneWidget);
    expect(find.byKey(const Key('reset_kev_onboarding_button')), findsOneWidget);

    expect(find.text('Respaldo y Soberanía de Datos'), findsOneWidget);
    expect(find.byKey(const Key('export_backup_button')), findsOneWidget);
    expect(find.byKey(const Key('open_import_backup_dialog_button')), findsOneWidget);

    // Fase 5 (E1 + F1 Parte 2): Verificar controles de Notificaciones y Recordatorios
    expect(find.text('Notificaciones y Recordatorios Locales'), findsOneWidget);
    expect(find.byKey(const Key('notifications_enabled_switch')), findsOneWidget);
    expect(find.byKey(const Key('daily_reminder_time_button')), findsOneWidget);
    expect(find.byKey(const Key('tone_chip_chime')), findsOneWidget);
    expect(find.byKey(const Key('test_notification_button')), findsOneWidget);

    // Verificar selector de LLM predeterminado, switch de fallback, barra de cuota Groq y lista de solo lectura
    expect(find.byKey(const Key('llm_provider_chip_gemini')), findsOneWidget);
    expect(find.byKey(const Key('llm_provider_chip_groq')), findsOneWidget);
    expect(find.byKey(const Key('kev_llm_fallback_switch')), findsOneWidget);
    expect(find.byKey(const Key('groq_free_quota_bar_card')), findsOneWidget);
    expect(find.byKey(const Key('groq_free_quota_progress_bar')), findsOneWidget);
    expect(find.byKey(const Key('per_model_accounting_section')), findsOneWidget);
    expect(find.byKey(const Key('active_ai_models_readonly_list')), findsOneWidget);
    expect(find.text('Solo lectura'), findsOneWidget);
    expect(find.text('whisper-large-v3-turbo'), findsOneWidget);
    expect(find.textContaining('gemini-2.5-flash-preview-tts'), findsOneWidget);
    expect(
      find.byKey(const Key('open_esp32_remote_config_from_settings_btn')),
      findsOneWidget,
    );

    // Cambiar LLM predeterminado a Groq y desactivar fallback -> persiste y actualiza UI
    await tester.ensureVisible(find.byKey(const Key('llm_provider_chip_groq')));
    await tester.tap(find.byKey(const Key('llm_provider_chip_groq')));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('life_os_setting_kev_default_llm'), equals('groq'));

    await tester.ensureVisible(find.byKey(const Key('kev_llm_fallback_switch')));
    await tester.tap(find.byKey(const Key('kev_llm_fallback_switch')));
    await tester.pumpAndSettle();
    expect(prefs.getBool('life_os_setting_kev_llm_fallback_enabled'), isFalse);
    expect(find.text('Desactivado'), findsOneWidget);
  });

  testWidgets(
      'SettingsView exige verificación de Huella / Windows Hello antes de Mostrar Clave Guardada cuando hay biometría vinculada',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final vault = KeyVaultService();
    vault.setActiveKey(
      SecretKey(List<int>.generate(32, (i) => i + 1)),
      masterPassword: 'ClaveProtegidaConHuella',
    );
    final adapter = _ControllableBioAdapter(allowAuth: false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyVaultServiceProvider.overrideWith(
            () => _UnlockedVaultNotifier(vault),
          ),
          biometricAuthServiceProvider.overrideWithValue(
            BiometricAuthService(adapter: adapter),
          ),
          biometricEnrollmentProvider.overrideWith(
            _EnrolledBioStateNotifier.new,
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SettingsView(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Si Windows Hello / Huella falla o se cancela, NO se revela la clave maestra
    await tester.tap(find.byKey(const Key('toggle_show_saved_key_button')));
    await tester.pumpAndSettle();
    expect(adapter.calls, equals(1));
    expect(find.byKey(const Key('revealed_master_password')), findsNothing);

    // 2. Si Windows Hello / Huella aprueba la identidad, SÍ se revela la clave maestra
    adapter.allowAuth = true;
    await tester.tap(find.byKey(const Key('toggle_show_saved_key_button')));
    await tester.pumpAndSettle();
    expect(adapter.calls, equals(2));
    expect(find.text('ClaveProtegidaConHuella'), findsOneWidget);
  });
}
