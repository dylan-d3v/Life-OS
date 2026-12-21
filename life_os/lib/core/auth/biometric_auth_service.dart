import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../features/settings/presentation/settings_provider.dart';
import '../crypto/crypto.dart';
import '../notifications/android_system_bridge.dart';

/// Estado del soporte físico biométrico en el dispositivo actual.
class BiometricAvailability {
  final bool isAvailable;
  final String status; // 'available', 'not_enrolled', 'no_hardware', 'unavailable'
  final String methodLabel; // 'Huella Digital' (Android) o 'Windows Hello' (Windows)

  const BiometricAvailability({
    required this.isAvailable,
    required this.status,
    required this.methodLabel,
  });
}

/// Resultado devuelto por el diálogo biométrico del sistema operativo.
class BiometricAuthResult {
  final bool authenticated;
  final String? errorMessage;

  const BiometricAuthResult({
    required this.authenticated,
    this.errorMessage,
  });
}

/// Credenciales desencriptadas tras una verificación biométrica exitosa.
class BiometricEnrolledCredentials {
  final String email;
  final String accountPassword;
  final String masterPassword;
  final String derivedKeyBase64;
  final String? userId;

  const BiometricEnrolledCredentials({
    required this.email,
    required this.accountPassword,
    required this.masterPassword,
    required this.derivedKeyBase64,
    this.userId,
  });
}

/// Excepción controlada cuando el usuario cancela voluntariamente el lector de huella / Windows Hello.
class BiometricCancelledException implements Exception {
  final String message;
  const BiometricCancelledException(this.message);

  @override
  String toString() => message;
}

/// Adaptador abstracto hacia el sistema biométrico del OS (inyectable para tests).
abstract class BiometricPlatformAdapter {
  Future<BiometricAvailability> checkAvailability();
  Future<BiometricAuthResult> authenticate({
    required String title,
    required String reason,
  });
}

/// Implementación real conectada con Android `BiometricPrompt` y Windows 10/11 `Windows Hello`.
class NativeBiometricPlatformAdapter implements BiometricPlatformAdapter {
  const NativeBiometricPlatformAdapter();

  static String get defaultPlatformLabel =>
      (!kIsWeb && Platform.isWindows) ? 'Windows Hello' : 'Huella Digital';

  @override
  Future<BiometricAvailability> checkAvailability() async {
    final map = await AndroidSystemBridge.instance.checkBiometricAvailability();
    return BiometricAvailability(
      isAvailable: (map['available'] as bool?) ?? false,
      status: (map['status'] as String?) ?? 'unavailable',
      methodLabel: (map['label'] as String?) ?? defaultPlatformLabel,
    );
  }

  @override
  Future<BiometricAuthResult> authenticate({
    required String title,
    required String reason,
  }) async {
    final map = await AndroidSystemBridge.instance.authenticateBiometric(
      title: title,
      reason: reason,
    );
    return BiometricAuthResult(
      authenticated: (map['authenticated'] as bool?) ?? false,
      errorMessage: map['error'] as String?,
    );
  }
}

/// Servicio de Autenticación Biométrica Cifrada (AES-256-GCM) para Life-OS.
///
/// Reglas de seguridad:
/// 1. Solo permite enrolar credenciales cuando el usuario ya inició sesión con sus
///    credenciales tradicionales y se encuentra dentro del módulo de Ajustes.
/// 2. Almacena un sobre cifrado independiente (`_kBiometricVaultPref`) que sobrevive
///    a `signOut()` para permitir re-ingreso rápido desde `AuthScreen`, pero jamás
///    descifra ni expone su contenido sin respuesta afirmativa del lector biométrico.
class BiometricAuthService {
  static const String _kBiometricWrapKeyPref = 'life_os_biometric_wrap_v1';
  static const String _kBiometricVaultPref = 'life_os_biometric_vault_v1';
  static const String _kBiometricEnrolledEmailPref =
      'life_os_biometric_enrolled_email_v1';

  final BiometricPlatformAdapter _adapter;
  final EncryptionService _encryption;

  BiometricAuthService({
    BiometricPlatformAdapter? adapter,
    EncryptionService? encryption,
  })  : _adapter = adapter ?? const NativeBiometricPlatformAdapter(),
        _encryption = encryption ?? EncryptionService();

  /// Etiqueta amigable según el sistema operativo actual.
  String get platformMethodLabel =>
      NativeBiometricPlatformAdapter.defaultPlatformLabel;

  /// Consulta si el dispositivo tiene lector de huella (Android) o Windows Hello (Windows) activo.
  Future<BiometricAvailability> checkHardwareAvailability() {
    return _adapter.checkAvailability();
  }

  /// Retorna el correo de la cuenta vinculada biométricamente en este equipo, o `null` si no hay ninguna.
  Future<String?> getEnrolledEmail() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encryptedVault = prefs.getString(_kBiometricVaultPref);
      final wrapKey = prefs.getString(_kBiometricWrapKeyPref);
      final email = prefs.getString(_kBiometricEnrolledEmailPref);
      if (encryptedVault == null ||
          encryptedVault.isEmpty ||
          wrapKey == null ||
          wrapKey.isEmpty ||
          email == null ||
          email.trim().isEmpty) {
        return null;
      }
      return email.trim();
    } catch (_) {
      return null;
    }
  }

  /// Indica si existe un vínculo biométrico activo en este dispositivo.
  Future<bool> isBiometricLoginEnrolled() async {
    final email = await getEnrolledEmail();
    return email != null && email.isNotEmpty;
  }

  /// Vincula las credenciales de la cuenta actual con la Huella Digital / Windows Hello.
  /// Exige una verificación biométrica exitosa en vivo antes de guardar el sobre cifrado.
  Future<void> enrollBiometricCredentials({
    required String email,
    required String accountPassword,
    required String masterPassword,
    required SecretKey derivedKey,
    String? userId,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isEmpty ||
        accountPassword.isEmpty ||
        masterPassword.isEmpty) {
      throw StateError(
        'Se requieren el correo, la contraseña de cuenta y la contraseña maestra activa para vincular.',
      );
    }

    final availability = await _adapter.checkAvailability();
    if (!availability.isAvailable) {
      if (availability.status == 'not_enrolled') {
        throw StateError(
          'No tienes ninguna huella o método configurado en ${availability.methodLabel} dentro de los Ajustes de tu sistema operativo.',
        );
      }
      throw StateError(
        '${availability.methodLabel} no está disponible en este dispositivo.',
      );
    }

    final auth = await _adapter.authenticate(
      title: 'Vincular ${availability.methodLabel}',
      reason:
          'Confirma tu identidad para enlazar tu cuenta ($cleanEmail) en Life-OS',
    );
    if (!auth.authenticated) {
      throw BiometricCancelledException(
        auth.errorMessage ?? 'Vinculación biométrica cancelada.',
      );
    }

    final keyBytes = await derivedKey.extractBytes();
    final dkBase64 = base64Encode(keyBytes);

    final prefs = await SharedPreferences.getInstance();
    final wrapKey = await _getOrCreateBiometricWrapKey(prefs);

    final envelope = <String, dynamic>{
      'email': cleanEmail,
      'account_password': accountPassword,
      'master_password': masterPassword,
      'dk': dkBase64,
      if (userId != null && userId.isNotEmpty) 'uid': userId,
      'linked_at': DateTime.now().toUtc().toIso8601String(),
    };

    final encryptedPayload = await _encryption.encryptJson(envelope, wrapKey);
    await prefs.setString(_kBiometricVaultPref, encryptedPayload.serialize());
    await prefs.setString(_kBiometricEnrolledEmailPref, cleanEmail);
  }

  /// Solicita Huella Digital / Windows Hello y, únicamente si el sistema operativo
  /// confirma la identidad del usuario, desencripta y retorna las credenciales enlazadas.
  Future<BiometricEnrolledCredentials> authenticateAndRetrieveCredentials({
    String? customReason,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final rawEncrypted = prefs.getString(_kBiometricVaultPref);
    final rawWrapKey = prefs.getString(_kBiometricWrapKeyPref);
    final cachedEmail = prefs.getString(_kBiometricEnrolledEmailPref);

    if (rawEncrypted == null || rawWrapKey == null || cachedEmail == null) {
      throw StateError(
        'Aún no has vinculado tu huella digital. Inicia sesión con tus credenciales normales y actívala en Ajustes.',
      );
    }

    final label = platformMethodLabel;
    final auth = await _adapter.authenticate(
      title: 'Iniciar sesión con $label',
      reason:
          customReason ?? 'Accede a tu cuenta $cachedEmail y desbloquea tu bóveda E2EE',
    );

    if (!auth.authenticated) {
      throw BiometricCancelledException(
        auth.errorMessage ?? 'Verificación biométrica cancelada.',
      );
    }

    final wrapKeyBytes = base64Decode(rawWrapKey);
    if (wrapKeyBytes.length != 32) {
      throw StateError('El sobre biométrico local es inválido. Vuelve a vincularlo en Ajustes.');
    }

    final payload = EncryptedPayload.deserialize(rawEncrypted);
    final envelope = await _encryption.decryptJson(
      payload,
      SecretKey(wrapKeyBytes),
    );

    final email = (envelope['email'] as String? ?? '').trim();
    final accountPassword = envelope['account_password'] as String? ?? '';
    final masterPassword = envelope['master_password'] as String? ?? '';
    final dkBase64 = envelope['dk'] as String? ?? '';
    final uid = envelope['uid'] as String?;

    if (email.isEmpty || accountPassword.isEmpty || dkBase64.isEmpty) {
      throw StateError('Credenciales biométricas incompletas. Vuelve a vincularlas en Ajustes.');
    }

    return BiometricEnrolledCredentials(
      email: email,
      accountPassword: accountPassword,
      masterPassword: masterPassword,
      derivedKeyBase64: dkBase64,
      userId: (uid != null && uid.isNotEmpty) ? uid : null,
    );
  }

  /// Verifica únicamente la identidad biométrica del propietario (para desbloquear
  /// el App Lock o revelar la Clave Maestra Guardada en Ajustes).
  Future<bool> verifyIdentityOnly({
    required String title,
    required String reason,
  }) async {
    final res = await _adapter.authenticate(title: title, reason: reason);
    return res.authenticated;
  }

  /// Elimina de forma segura el sobre biométrico de este dispositivo.
  Future<void> unlinkBiometricCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kBiometricVaultPref);
      await prefs.remove(_kBiometricWrapKeyPref);
      await prefs.remove(_kBiometricEnrolledEmailPref);
    } catch (_) {}
  }

  Future<SecretKey> _getOrCreateBiometricWrapKey(SharedPreferences prefs) async {
    final existing = prefs.getString(_kBiometricWrapKeyPref);
    if (existing != null && existing.isNotEmpty) {
      try {
        final bytes = base64Decode(existing);
        if (bytes.length == 32) {
          return SecretKey(bytes);
        }
      } catch (_) {}
    }
    final randomBytes = KeyVaultService.generateSalt(32);
    await prefs.setString(_kBiometricWrapKeyPref, base64Encode(randomBytes));
    return SecretKey(randomBytes);
  }
}

// =============================================================================
// Proveedores Reactivos de Estado Biométrico y Bloqueo Visual (App Lock)
// =============================================================================

final biometricAuthServiceProvider = Provider<BiometricAuthService>((ref) {
  return BiometricAuthService();
});

class BiometricEnrollmentState {
  final bool isHardwareAvailable;
  final String hardwareStatus;
  final String methodLabel;
  final String? enrolledEmail;

  const BiometricEnrollmentState({
    required this.isHardwareAvailable,
    required this.hardwareStatus,
    required this.methodLabel,
    this.enrolledEmail,
  });

  bool get isEnrolled => enrolledEmail != null && enrolledEmail!.isNotEmpty;
}

class BiometricEnrollmentNotifier
    extends AsyncNotifier<BiometricEnrollmentState> {
  @override
  Future<BiometricEnrollmentState> build() => _load();

  Future<BiometricEnrollmentState> _load() async {
    final service = ref.watch(biometricAuthServiceProvider);
    final availability = await service.checkHardwareAvailability();
    final email = await service.getEnrolledEmail();
    return BiometricEnrollmentState(
      isHardwareAvailable: availability.isAvailable,
      hardwareStatus: availability.status,
      methodLabel: availability.methodLabel,
      enrolledEmail: email,
    );
  }

  Future<void> refresh() async {
    state = await AsyncValue.guard(_load);
  }

  Future<void> unlink() async {
    final service = ref.read(biometricAuthServiceProvider);
    await service.unlinkBiometricCredentials();
    await ref
        .read(appSettingsProvider.notifier)
        .setBiometricAppLockEnabled(false);
    await refresh();
  }
}

final biometricEnrollmentProvider = AsyncNotifierProvider<
    BiometricEnrollmentNotifier, BiometricEnrollmentState>(
  BiometricEnrollmentNotifier.new,
);

/// Estado del Bloqueo Biométrico Visual (`App Lock`) al abrir o volver a la app.
class AppLockState {
  final bool isLocked;
  final DateTime? backgroundedAt;
  final bool unlockedDuringCurrentRun;

  const AppLockState({
    this.isLocked = false,
    this.backgroundedAt,
    this.unlockedDuringCurrentRun = false,
  });

  AppLockState copyWith({
    bool? isLocked,
    DateTime? backgroundedAt,
    bool clearBackgroundedAt = false,
    bool? unlockedDuringCurrentRun,
  }) {
    return AppLockState(
      isLocked: isLocked ?? this.isLocked,
      backgroundedAt:
          clearBackgroundedAt ? null : (backgroundedAt ?? this.backgroundedAt),
      unlockedDuringCurrentRun:
          unlockedDuringCurrentRun ?? this.unlockedDuringCurrentRun,
    );
  }
}

class AppLockNotifier extends Notifier<AppLockState> {
  final DateTime Function() _nowProvider;

  AppLockNotifier({DateTime Function()? nowProvider})
      : _nowProvider = nowProvider ?? DateTime.now;

  @override
  AppLockState build() {
    _checkColdStartLock();
    return const AppLockState();
  }

  Future<void> _checkColdStartLock() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lockEnabled =
          prefs.getBool(AppSettingsNotifier.kBiometricAppLockEnabledKey) ??
              false;
      final enrolledEmail =
          prefs.getString('life_os_biometric_enrolled_email_v1');
      if (lockEnabled &&
          enrolledEmail != null &&
          enrolledEmail.isNotEmpty &&
          !state.unlockedDuringCurrentRun) {
        state = state.copyWith(isLocked: true);
      }
    } catch (_) {}
  }

  /// Se invoca cuando el usuario acaba de autenticarse en `AuthScreen` para no
  /// volver a pedirle la huella inmediatamente al entrar al `AdaptiveScaffold`.
  void markAuthenticatedNow() {
    state = state.copyWith(
      isLocked: false,
      clearBackgroundedAt: true,
      unlockedDuringCurrentRun: true,
    );
  }

  /// Gestiona transiciones de primer/segundo plano respetando el Tiempo de Gracia configurado (por defecto 5 min).
  void handleLifecycleChange(Object lifecycleState) {
    final settings = ref.read(appSettingsProvider);
    if (!settings.biometricAppLockEnabled) {
      if (state.backgroundedAt != null) {
        state = state.copyWith(clearBackgroundedAt: true);
      }
      return;
    }

    final stateName = lifecycleState.toString();
    if (stateName.endsWith('paused') || stateName.endsWith('hidden')) {
      if (state.backgroundedAt == null) {
        state = state.copyWith(backgroundedAt: _nowProvider());
      }
    } else if (stateName.endsWith('resumed')) {
      final bgAt = state.backgroundedAt;
      if (bgAt == null) return;

      final graceMinutes = settings.biometricLockGraceMinutes;
      // graceMinutes < 0 significa "Solo al abrir la app desde cero"
      if (graceMinutes < 0) {
        state = state.copyWith(clearBackgroundedAt: true);
        return;
      }

      final elapsed = _nowProvider().difference(bgAt);
      if (graceMinutes == 0 || elapsed >= Duration(minutes: graceMinutes)) {
        state = state.copyWith(
          isLocked: true,
          clearBackgroundedAt: true,
        );
      } else {
        state = state.copyWith(clearBackgroundedAt: true);
      }
    }
  }

  /// Bloquea manualmente la pantalla visual de inmediato.
  void lockNow() {
    state = state.copyWith(isLocked: true, clearBackgroundedAt: true);
  }

  /// Desbloquea solicitando Huella Digital / Windows Hello.
  Future<bool> unlockWithBiometrics() async {
    final service = ref.read(biometricAuthServiceProvider);
    final ok = await service.verifyIdentityOnly(
      title: 'Desbloquear Life-OS',
      reason: 'Verifica tu identidad con ${service.platformMethodLabel} para ver tu información',
    );
    if (ok) {
      state = state.copyWith(
        isLocked: false,
        clearBackgroundedAt: true,
        unlockedDuringCurrentRun: true,
      );
    }
    return ok;
  }

  /// Desbloquea validando la Contraseña Maestra E2EE (Botón de Emergencia).
  void unlockAfterEmergencyVerification() {
    state = state.copyWith(
      isLocked: false,
      clearBackgroundedAt: true,
      unlockedDuringCurrentRun: true,
    );
  }
}

final appLockProvider = NotifierProvider<AppLockNotifier, AppLockState>(
  AppLockNotifier.new,
);
