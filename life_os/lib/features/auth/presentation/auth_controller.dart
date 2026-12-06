import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/auth/biometric_auth_service.dart';
import '../../../core/providers/crypto_providers.dart';
import '../../../core/providers/supabase_providers.dart';
import '../data/auth_repository.dart';

/// Proveedor para el repositorio de autenticación.
final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    client: ref.watch(supabaseClientProvider),
    vault: ref.watch(keyVaultServiceProvider),
    biometricService: ref.watch(biometricAuthServiceProvider),
  );
});

/// Proveedor de cambios en la sesión de autenticación.
final authStateProvider = StreamProvider<AuthState>((ref) {
  final repo = ref.watch(authRepositoryProvider);
  return repo.authStateChanges;
});

/// Controlador reactivo para acciones de autenticación y desbloqueo de la bóveda.
class AuthController extends AsyncNotifier<void> {
  @override
  FutureOr<void> build() {
    // Estado inicial en reposo
    return null;
  }

  Future<void> signIn({
    required String email,
    required String password,
    required String masterKeyPassword,
  }) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      await ref.read(authRepositoryProvider).signIn(
            email: email,
            password: password,
            masterKeyPassword: masterKeyPassword,
          );
      ref.read(appLockProvider.notifier).markAuthenticatedNow();
    });
  }

  Future<void> signInWithBiometrics() async {
    state = const AsyncValue.loading();
    try {
      await ref.read(authRepositoryProvider).signInWithBiometrics();
      ref.read(appLockProvider.notifier).markAuthenticatedNow();
      state = const AsyncValue.data(null);
    } on BiometricCancelledException {
      // Si el usuario cancela voluntariamente la ventana de huella / Windows Hello,
      // volvemos al estado de reposo sin lanzar un SnackBar de error rojo.
      state = const AsyncValue.data(null);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> signUp({
    required String email,
    required String password,
    required String masterKeyPassword,
  }) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() async {
      await ref.read(authRepositoryProvider).signUp(
            email: email,
            password: password,
            masterKeyPassword: masterKeyPassword,
          );
      ref.read(appLockProvider.notifier).markAuthenticatedNow();
    });
  }

  Future<void> unlockVault({
    required String email,
    required String masterKeyPassword,
  }) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(authRepositoryProvider).unlockVault(
          email: email,
          masterKeyPassword: masterKeyPassword,
        ));
  }

  Future<void> signOut() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => ref.read(authRepositoryProvider).signOut());
  }
}

final authControllerProvider =
    AsyncNotifierProvider<AuthController, void>(AuthController.new);
