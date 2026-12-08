import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/core/auth/biometric_auth_service.dart';
import 'package:life_os/core/crypto/crypto.dart';
import 'package:life_os/core/providers/crypto_providers.dart';
import 'package:life_os/features/auth/presentation/biometric_lock_overlay.dart';
import 'package:life_os/features/settings/presentation/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeBiometricAdapter implements BiometricPlatformAdapter {
  bool available;
  bool shouldAuthenticate;
  String label;
  int authCalls = 0;

  FakeBiometricAdapter({
    this.available = true,
    this.shouldAuthenticate = true,
    this.label = 'Windows Hello',
  });

  @override
  Future<BiometricAvailability> checkAvailability() async {
    return BiometricAvailability(
      isAvailable: available,
      status: available ? 'available' : 'not_enrolled',
      methodLabel: label,
    );
  }

  @override
  Future<BiometricAuthResult> authenticate({
    required String title,
    required String reason,
  }) async {
    authCalls++;
    return BiometricAuthResult(
      authenticated: shouldAuthenticate,
      errorMessage: shouldAuthenticate ? null : 'Cancelado en prueba',
    );
  }
}

class _TestUnlockedVaultNotifier extends KeyVaultNotifier {
  final KeyVaultService unlocked;
  _TestUnlockedVaultNotifier(this.unlocked);

  @override
  KeyVaultService build() => unlocked;
}

void main() {
  group('BiometricAuthService & AppLock Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
        'enrollBiometricCredentials cifra con AES-256-GCM, sobrevive a signOut de sesión y exige huella para leer',
        () async {
      final adapter = FakeBiometricAdapter(
        available: true,
        shouldAuthenticate: true,
        label: 'Huella Digital',
      );
      final bioService = BiometricAuthService(adapter: adapter);
      final vault = KeyVaultService();
      final keyBytes = List<int>.generate(32, (i) => i + 7);
      final secretKey = SecretKey(keyBytes);

      // 1. Vincular credenciales desde Ajustes
      await bioService.enrollBiometricCredentials(
        email: 'dylan@lifeos.app',
        accountPassword: 'MiPasswordCuenta123!',
        masterPassword: 'MiClaveMaestraSuperSecreta2026',
        derivedKey: secretKey,
      );

      expect(await bioService.isBiometricLoginEnrolled(), isTrue);
      expect(await bioService.getEnrolledEmail(), equals('dylan@lifeos.app'));

      // Verificar que en SharedPreferences jamás esté la contraseña en texto plano
      final prefs = await SharedPreferences.getInstance();
      final rawEnvelope = prefs.getString('life_os_biometric_vault_v1') ?? '';
      expect(rawEnvelope, isNotEmpty);
      expect(rawEnvelope.contains('MiPasswordCuenta123!'), isFalse);
      expect(rawEnvelope.contains('MiClaveMaestraSuperSecreta2026'), isFalse);

      // 2. Simular cerrar sesión normal (limpia el keystore de sesión activa)
      await vault.clearPersistedKeystore();
      // El vínculo biométrico sigue intacto para poder usarse en AuthScreen
      expect(await bioService.isBiometricLoginEnrolled(), isTrue);

      // 3. Si la huella es rechazada o cancelada, NO entrega las credenciales
      adapter.shouldAuthenticate = false;
      await expectLater(
        () => bioService.authenticateAndRetrieveCredentials(),
        throwsA(isA<BiometricCancelledException>()),
      );

      // 4. Si la huella es válida, desencripta y entrega las credenciales exactas
      adapter.shouldAuthenticate = true;
      final creds = await bioService.authenticateAndRetrieveCredentials();
      expect(creds.email, equals('dylan@lifeos.app'));
      expect(creds.accountPassword, equals('MiPasswordCuenta123!'));
      expect(creds.masterPassword, equals('MiClaveMaestraSuperSecreta2026'));
      expect(creds.derivedKeyBase64, equals(base64Encode(keyBytes)));

      // 5. Al desvincular, limpia todo rastro biométrico
      await bioService.unlinkBiometricCredentials();
      expect(await bioService.isBiometricLoginEnrolled(), isFalse);
      expect(await bioService.getEnrolledEmail(), isNull);
    });

    test(
        'AppLockNotifier aplica tiempo de gracia por defecto de 5 minutos al volver de segundo plano',
        () async {
      DateTime fakeNow = DateTime(2026, 12, 6, 14, 0, 0);

      final container = ProviderContainer(
        overrides: [
          appLockProvider.overrideWith(
            () => AppLockNotifier(nowProvider: () => fakeNow),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Activar el bloqueo biométrico con el tiempo de gracia por defecto (5 min)
      await container
          .read(appSettingsProvider.notifier)
          .setBiometricAppLockEnabled(true);
      expect(
        container.read(appSettingsProvider).biometricLockGraceMinutes,
        equals(5),
      );

      container.read(appLockProvider.notifier).markAuthenticatedNow();
      expect(container.read(appLockProvider).isLocked, isFalse);

      // Sale 3 minutos (< 5 min de gracia) -> NO se bloquea al volver
      container
          .read(appLockProvider.notifier)
          .handleLifecycleChange(AppLifecycleState.paused);
      fakeNow = fakeNow.add(const Duration(minutes: 3));
      container
          .read(appLockProvider.notifier)
          .handleLifecycleChange(AppLifecycleState.resumed);
      expect(container.read(appLockProvider).isLocked, isFalse);

      // Sale 6 minutos (>= 5 min de gracia) -> SÍ se bloquea al volver
      container
          .read(appLockProvider.notifier)
          .handleLifecycleChange(AppLifecycleState.paused);
      fakeNow = fakeNow.add(const Duration(minutes: 6));
      container
          .read(appLockProvider.notifier)
          .handleLifecycleChange(AppLifecycleState.resumed);
      expect(container.read(appLockProvider).isLocked, isTrue);
    });

    testWidgets(
        'BiometricLockOverlay permite desbloquear con el botón de emergencia de Contraseña Maestra',
        (tester) async {
      final vault = KeyVaultService();
      vault.setActiveKey(
        SecretKey(List<int>.generate(32, (i) => i + 1)),
        masterPassword: 'ClaveEmergenciaCorrecta99',
      );

      late ProviderContainer capturedContainer;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            keyVaultServiceProvider.overrideWith(
              () => _TestUnlockedVaultNotifier(vault),
            ),
          ],
          child: Builder(
            builder: (context) {
              capturedContainer = ProviderScope.containerOf(context);
              return const MaterialApp(
                home: BiometricLockOverlay(),
              );
            },
          ),
        ),
      );
      capturedContainer.read(appLockProvider.notifier).lockNow();
      await tester.pumpAndSettle();

      expect(capturedContainer.read(appLockProvider).isLocked, isTrue);

      // Abrir campo de emergencia y escribir contraseña maestra correcta
      await tester.tap(find.byKey(const Key('app_lock_emergency_toggle_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('app_lock_emergency_password_input')),
        'ClaveEmergenciaCorrecta99',
      );
      await tester.tap(find.byKey(const Key('app_lock_emergency_submit_button')));
      await tester.pumpAndSettle();

      expect(capturedContainer.read(appLockProvider).isLocked, isFalse);
    });
  });
}
