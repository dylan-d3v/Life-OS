import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/biometric_auth_service.dart';
import 'auth_controller.dart';

/// Pantalla de Bloqueo Biométrico Visual (`App Lock`).
///
/// Protege la visualización de todas las secciones privadas de Life-OS
/// (Finanzas, Notas, Proyectos, Tareas, Ajustes) cuando el usuario tiene activo
/// el switch "Pedir Huella / Windows Hello al abrir la app", manteniendo
/// vivas en segundo plano las alarmas del Horario Diario y las órdenes rápidas de Kev.
///
/// Incluye un botón de emergencia para desbloquear con la Contraseña Maestra E2EE.
class BiometricLockOverlay extends ConsumerStatefulWidget {
  const BiometricLockOverlay({super.key});

  @override
  ConsumerState<BiometricLockOverlay> createState() =>
      _BiometricLockOverlayState();
}

class _BiometricLockOverlayState extends ConsumerState<BiometricLockOverlay> {
  final TextEditingController _emergencyMasterController =
      TextEditingController();
  bool _showEmergencyInput = false;
  bool _obscureEmergency = true;
  bool _isVerifying = false;
  String? _feedbackError;

  @override
  void dispose() {
    _emergencyMasterController.dispose();
    super.dispose();
  }

  Future<void> _handleBiometricUnlock() async {
    setState(() {
      _isVerifying = true;
      _feedbackError = null;
    });
    try {
      final ok = await ref.read(appLockProvider.notifier).unlockWithBiometrics();
      if (!ok && mounted) {
        setState(() {
          _feedbackError =
              'No se completó la verificación biométrica. Intenta de nuevo o usa tu Contraseña Maestra.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isVerifying = false);
      }
    }
  }

  Future<void> _handleEmergencyMasterUnlock() async {
    final pwd = _emergencyMasterController.text;
    if (pwd.isEmpty) {
      setState(() {
        _feedbackError = 'Ingresa tu Contraseña Maestra E2EE.';
      });
      return;
    }

    setState(() {
      _isVerifying = true;
      _feedbackError = null;
    });

    try {
      final valid = await ref
          .read(authRepositoryProvider)
          .verifyMasterPasswordEmergency(pwd);
      if (valid) {
        _emergencyMasterController.clear();
        ref.read(appLockProvider.notifier).unlockAfterEmergencyVerification();
      } else if (mounted) {
        setState(() {
          _feedbackError = 'Contraseña Maestra incorrecta.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isVerifying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final methodLabel =
        ref.watch(biometricAuthServiceProvider).platformMethodLabel;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            width: 440,
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF334155)),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black38,
                  blurRadius: 24,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(
                  Icons.fingerprint_rounded,
                  size: 56,
                  color: Color(0xFF38BDF8),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Life-OS Bloqueado',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Tus alarmas y Kev rápido siguen activos en segundo plano. Verifica tu identidad para ver tu bóveda.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 24),

                // Botón Principal: Huella Digital / Windows Hello
                ElevatedButton.icon(
                  key: const Key('app_lock_biometric_unlock_button'),
                  onPressed: _isVerifying ? null : _handleBiometricUnlock,
                  icon: const Icon(Icons.fingerprint_rounded, size: 22),
                  label: Text('Desbloquear con $methodLabel'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Botón de Emergencia: Usar Contraseña Maestra
                OutlinedButton.icon(
                  key: const Key('app_lock_emergency_toggle_button'),
                  onPressed: _isVerifying
                      ? null
                      : () {
                          setState(() {
                            _showEmergencyInput = !_showEmergencyInput;
                            _feedbackError = null;
                          });
                        },
                  icon: const Icon(Icons.vpn_key_outlined, size: 18),
                  label: Text(
                    _showEmergencyInput
                        ? 'Ocultar Contraseña Maestra'
                        : 'Usar Contraseña Maestra (Emergencia)',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFCBD5E1),
                    side: const BorderSide(color: Color(0xFF475569)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),

                if (_showEmergencyInput) ...[
                  const SizedBox(height: 14),
                  TextField(
                    key: const Key('app_lock_emergency_password_input'),
                    controller: _emergencyMasterController,
                    obscureText: _obscureEmergency,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => _handleEmergencyMasterUnlock(),
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'Contraseña Maestra E2EE',
                      labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                      filled: true,
                      fillColor: const Color(0xFF0F172A),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureEmergency
                              ? Icons.visibility_off
                              : Icons.visibility,
                          color: const Color(0xFF64748B),
                        ),
                        onPressed: () {
                          setState(
                              () => _obscureEmergency = !_obscureEmergency);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ElevatedButton(
                    key: const Key('app_lock_emergency_submit_button'),
                    onPressed:
                        _isVerifying ? null : _handleEmergencyMasterUnlock,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF10B981),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text('Confirmar Contraseña Maestra'),
                  ),
                ],

                if (_feedbackError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _feedbackError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFF87171),
                      fontSize: 12,
                    ),
                  ),
                ],

                const SizedBox(height: 16),
                TextButton(
                  onPressed: _isVerifying
                      ? null
                      : () {
                          ref.read(authControllerProvider.notifier).signOut();
                        },
                  child: const Text(
                    'Cerrar sesión y cambiar de cuenta',
                    style: TextStyle(color: Color(0xFF64748B), fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
