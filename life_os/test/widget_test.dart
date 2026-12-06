import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/core/auth/biometric_auth_service.dart';
import 'package:life_os/features/auth/presentation/auth_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EnrolledBioNotifier extends BiometricEnrollmentNotifier {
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
  testWidgets('AuthScreen renderiza campos de inicio de sesión y clave maestra', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: AuthScreen(),
        ),
      ),
    );

    expect(find.text('Life-OS'), findsOneWidget);
    expect(find.text('Iniciar Sesión'), findsWidgets);
    expect(find.text('Correo Electrónico'), findsOneWidget);
    expect(find.text('Contraseña de Cuenta'), findsOneWidget);
    expect(find.text('Contraseña Maestra E2EE'), findsOneWidget);
    // Sin huella vinculada en Ajustes, no aparece el botón biométrico
    expect(find.byKey(const Key('biometric_sign_in_button')), findsNothing);
  });

  testWidgets(
      'AuthScreen muestra el botón manual de Huella / Windows Hello cuando hay cuenta vinculada',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          biometricEnrollmentProvider.overrideWith(_EnrolledBioNotifier.new),
        ],
        child: const MaterialApp(
          home: AuthScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('biometric_sign_in_button')), findsOneWidget);
    expect(find.text('Entrar con Windows Hello'), findsOneWidget);
    expect(find.textContaining('dylan@lifeos.app'), findsWidgets);
  });
}
