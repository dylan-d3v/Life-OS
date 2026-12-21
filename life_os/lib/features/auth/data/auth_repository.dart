import 'dart:convert';
import 'package:cryptography/cryptography.dart' as crypto;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/auth/biometric_auth_service.dart';
import '../../../core/crypto/crypto.dart';

/// Repositorio encargado de la autenticación con Supabase y
/// del desbloqueo simultáneo de la bóveda criptográfica local E2EE.
class AuthRepository {
  final SupabaseClient? client;
  final KeyVaultService vault;
  final BiometricAuthService? biometricService;

  AuthRepository({
    this.client,
    required this.vault,
    this.biometricService,
  });

  User? get currentUser => client?.auth.currentUser;

  Stream<AuthState> get authStateChanges =>
      client?.auth.onAuthStateChange ?? const Stream.empty();

  bool get isVaultUnlocked => vault.isUnlocked;

  /// Genera un Salt determinista de 16 bytes a partir del email del usuario
  /// garantizando que la misma clave pueda derivarse en cualquier cliente (Windows, ESP32, móvil).
  Future<List<int>> _generateUserSalt(String email) async {
    final cleanEmail = email.trim().toLowerCase();
    final digest = await crypto.Sha256().hash(utf8.encode('life_os_salt_$cleanEmail'));
    return digest.bytes.sublist(0, 16);
  }

  /// Inicia sesión en Supabase y desbloquea la bóveda criptográfica con la clave maestra.
  /// Ejecuta en paralelo la autenticación y la derivación PBKDF2 (100k iteraciones)
  /// para reducir la latencia a la mitad y garantizar activación inmediata.
  Future<AuthResponse> signIn({
    required String email,
    required String password,
    required String masterKeyPassword,
  }) async {
    final supabase = client;
    if (supabase == null) {
      throw StateError('El cliente de Supabase no está inicializado.');
    }

    final salt = await _generateUserSalt(email);

    final results = await Future.wait([
      supabase.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      ),
      vault.deriveKeyFromPassword(
        masterPassword: masterKeyPassword,
        salt: salt,
      ),
    ]);

    final response = results[0] as AuthResponse;
    final derivedKey = results[1] as crypto.SecretKey;
    final keyBytes = await derivedKey.extractBytes();
    final uid = response.user?.id;

    // Activar clave, persistir en el keystore seguro y notificar a Riverpod reactivamente
    vault.setActiveKey(
      derivedKey,
      masterPassword: masterKeyPassword,
      derivedKeyBase64: base64Encode(keyBytes),
      userId: uid,
      userEmail: email,
    );
    await vault.persistSessionToKeystore(
      key: derivedKey,
      masterPassword: masterKeyPassword,
      userEmail: email,
      userId: uid,
    );

    return response;
  }

  /// Registra un nuevo usuario en Supabase y desbloquea la bóveda con su clave maestra.
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String masterKeyPassword,
  }) async {
    final supabase = client;
    if (supabase == null) {
      throw StateError('El cliente de Supabase no está inicializado.');
    }

    final salt = await _generateUserSalt(email);

    final results = await Future.wait([
      supabase.auth.signUp(
        email: email.trim(),
        password: password,
      ),
      vault.deriveKeyFromPassword(
        masterPassword: masterKeyPassword,
        salt: salt,
      ),
    ]);

    final response = results[0] as AuthResponse;
    final derivedKey = results[1] as crypto.SecretKey;
    final keyBytes = await derivedKey.extractBytes();
    final uid = response.user?.id;

    vault.setActiveKey(
      derivedKey,
      masterPassword: masterKeyPassword,
      derivedKeyBase64: base64Encode(keyBytes),
      userId: uid,
      userEmail: email,
    );
    await vault.persistSessionToKeystore(
      key: derivedKey,
      masterPassword: masterKeyPassword,
      userEmail: email,
      userId: uid,
    );

    return response;
  }

  /// Desbloquea la bóveda local si el usuario ya tiene sesión activa en Supabase.
  Future<void> unlockVault({
    required String email,
    required String masterKeyPassword,
  }) async {
    final salt = await _generateUserSalt(email);
    final derivedKey = await vault.deriveKeyFromPassword(
      masterPassword: masterKeyPassword,
      salt: salt,
    );
    final keyBytes = await derivedKey.extractBytes();
    vault.setActiveKey(
      derivedKey,
      masterPassword: masterKeyPassword,
      derivedKeyBase64: base64Encode(keyBytes),
    );
    await vault.persistSessionToKeystore(
      key: derivedKey,
      masterPassword: masterKeyPassword,
      userEmail: email,
    );
  }

  /// Cierra sesión en Supabase, limpia el keystore local de auto-sesión y destruye la clave de memoria en la bóveda.
  /// Nota: Conserva intacto el sobre biométrico cifrado (`BiometricAuthService`) si el usuario vinculó
  /// su huella / Windows Hello en Ajustes, permitiéndole volver a iniciar sesión desde `AuthScreen`.
  Future<void> signOut() async {
    await vault.clearPersistedKeystore();
    vault.lockVault(clearPersisted: true);
    await client?.auth.signOut();
  }

  /// Verifica las credenciales de la cuenta actual y vincula la Huella Digital / Windows Hello
  /// desde el módulo de Ajustes.
  Future<void> linkBiometricsForCurrentUser({
    required String accountPassword,
    String? fallbackMasterPassword,
  }) async {
    final supabase = client;
    if (supabase == null) {
      throw StateError('El cliente de Supabase no está inicializado.');
    }
    final user = supabase.auth.currentUser;
    final email = user?.email?.trim() ?? '';
    if (email.isEmpty) {
      throw StateError(
        'Debes haber iniciado sesión con tu cuenta antes de vincular la huella digital.',
      );
    }
    if (!vault.isUnlocked) {
      throw StateError('La bóveda E2EE debe estar desbloqueada para vincular la huella.');
    }

    final masterPwd = vault.activeMasterPassword ?? fallbackMasterPassword ?? '';
    if (masterPwd.isEmpty) {
      throw StateError(
        'Por seguridad, confirma también tu Contraseña Maestra E2EE para completar la vinculación.',
      );
    }

    // 1. Verificar que la contraseña de cuenta ingresada sea válida en Supabase
    await supabase.auth.signInWithPassword(
      email: email,
      password: accountPassword,
    );

    // 2. Solicitar huella / Windows Hello y guardar el sobre biométrico cifrado AES-256-GCM
    final bio = biometricService ?? BiometricAuthService();
    await bio.enrollBiometricCredentials(
      email: email,
      accountPassword: accountPassword,
      masterPassword: masterPwd,
      derivedKey: vault.activeKey,
      userId: user?.id ?? vault.activeUserId,
    );
  }

  /// Inicia sesión en Supabase y desbloquea la bóveda E2EE al instante usando
  /// Huella Digital (Android) o Windows Hello (Windows).
  /// Si el dispositivo está en Modo Offline (sin internet), desbloquea la sesión
  /// local cifrada usando el `userId` vinculado para acceder a la base de datos `.db` local.
  Future<AuthResponse?> signInWithBiometrics() async {
    final bio = biometricService ?? BiometricAuthService();
    final creds = await bio.authenticateAndRetrieveCredentials();

    final keyBytes = base64Decode(creds.derivedKeyBase64);
    final secretKey = crypto.SecretKey(keyBytes);

    final supabase = client;
    AuthResponse? response;
    String? resolvedUserId = creds.userId;

    if (supabase != null) {
      try {
        response = await supabase.auth.signInWithPassword(
          email: creds.email,
          password: creds.accountPassword,
        );
        resolvedUserId = response.user?.id ?? resolvedUserId;
      } catch (e) {
        // Si falló por falta de internet pero tenemos el UUID vinculado de la cuenta,
        // permitimos el acceso en Modo Offline a la base de datos local cifrada.
        final msg = e.toString().toLowerCase();
        final isNetworkError = msg.contains('socketexception') ||
            msg.contains('failed host lookup') ||
            msg.contains('clientexception') ||
            msg.contains('timed out') ||
            msg.contains('network');
        if (!isNetworkError || resolvedUserId == null || resolvedUserId.isEmpty) {
          rethrow;
        }
      }
    }

    vault.setActiveKey(
      secretKey,
      masterPassword: creds.masterPassword,
      derivedKeyBase64: creds.derivedKeyBase64,
      userId: resolvedUserId,
      userEmail: creds.email,
    );
    await vault.persistSessionToKeystore(
      key: secretKey,
      masterPassword: creds.masterPassword,
      userEmail: creds.email,
      userId: resolvedUserId,
    );

    return response;
  }

  /// Verifica la Contraseña Maestra E2EE en el modo de emergencia del bloqueo visual (`App Lock`).
  Future<bool> verifyMasterPasswordEmergency(String enteredPassword) async {
    final candidate = enteredPassword;
    if (candidate.isEmpty || !vault.isUnlocked) return false;

    final cachedMaster = vault.activeMasterPassword;
    if (cachedMaster != null && cachedMaster.isNotEmpty) {
      return candidate == cachedMaster;
    }

    final email = currentUser?.email ?? '';
    final expectedBase64 = vault.activeDerivedKeyBase64;
    if (email.isEmpty || expectedBase64 == null || expectedBase64.isEmpty) {
      return false;
    }

    final salt = await _generateUserSalt(email);
    final derived = await vault.deriveKeyFromPassword(
      masterPassword: candidate,
      salt: salt,
    );
    final bytes = await derived.extractBytes();
    return base64Encode(bytes) == expectedBase64;
  }
}
