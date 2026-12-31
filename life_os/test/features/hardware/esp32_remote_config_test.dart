import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/features/hardware/data/esp32_remote_config_service.dart';
import 'package:life_os/features/hardware/domain/esp32_remote_config.dart';
import 'package:life_os/features/hardware/presentation/esp32_remote_config_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Esp32RemoteConfig Domain & Safety Clamps', () {
    test('Aplica límites físicos seguros para proteger parlante 8Ω 0.5W y pantalla OLED GME12864', () {
      const unsafe = Esp32RemoteConfig(
        version: -2,
        speakerVolume: 0.95, // Excede 45%
        micGain: 40.0, // Excede 15.0x
        ttsVoice: '   ',
        oledBrightnessPct: 2, // Debajo de 15% apagaría GME12864
        oledSleepBrightnessPct: 99, // Excede 85%
        defaultLlmProvider: 'INVALIDO',
        groqModel: '',
        geminiModel: '',
        inactivitySleepSec: 3, // Debajo de 15 s
      );

      final safe = unsafe.clamped();
      expect(safe.version, equals(0));
      expect(safe.speakerVolume, closeTo(0.45, 0.001));
      expect(safe.speakerVolumePercent, equals(45));
      expect(safe.micGain, closeTo(15.0, 0.001));
      expect(safe.ttsVoice, equals('Kore'));
      expect(safe.oledBrightnessPct, equals(15));
      expect(safe.oledSleepBrightnessPct, equals(85));
      expect(safe.defaultLlmProvider, equals('gemini'));
      expect(safe.groqModel, equals('openai/gpt-oss-20b'));
      expect(safe.geminiModel, equals('gemini-3.6-flash'));
      expect(safe.inactivitySleepSec, equals(15));
    });

    test('Serializa y deserializa JSON preservando todos los parámetros remotos', () {
      const cfg = Esp32RemoteConfig(
        version: 4,
        speakerVolume: 0.32,
        micGain: 8.5,
        ttsEnabled: false,
        ttsVoice: 'Aoede',
        oledBrightnessPct: 70,
        oledSleepBrightnessPct: 40,
        oledInverted: true,
        defaultLlmProvider: 'gemini',
        llmFallbackEnabled: false,
        groqModel: 'qwen/qwen3.8-27b',
        geminiModel: 'gemini-3.8-flash',
        inactivitySleepSec: 45,
        updatedAtMs: 1798258000000,
      );

      final restored = Esp32RemoteConfig.fromJson(cfg.toJson());
      expect(restored.version, equals(4));
      expect(restored.speakerVolumePercent, equals(32));
      expect(restored.micGain, closeTo(8.5, 0.001));
      expect(restored.ttsEnabled, isFalse);
      expect(restored.ttsVoice, equals('Aoede'));
      expect(restored.oledBrightnessPct, equals(70));
      expect(restored.oledSleepBrightnessPct, equals(40));
      expect(restored.oledInverted, isTrue);
      expect(restored.isGroqPrimary, isFalse);
      expect(restored.primaryModelName, equals('gemini-3.8-flash'));
      expect(restored.fallbackModelName, equals('qwen/qwen3.8-27b'));
      expect(restored.llmFallbackEnabled, isFalse);
      expect(restored.inactivitySleepSec, equals(45));
    });

    test('Esp32RemoteConfigService incrementa versión y persiste en caché local', () async {
      SharedPreferences.setMockInitialValues({});
      final service = Esp32RemoteConfigService(
        nowProvider: () => DateTime(2026, 12, 25, 23, 0),
      );

      const draft = Esp32RemoteConfig(
        speakerVolume: 0.30,
        oledInverted: true,
        defaultLlmProvider: 'gemini',
      );

      final (published, ok) = await service.publishConfig(
        draft,
        currentPublishedVersion: 0,
      );
      expect(ok, isTrue);
      expect(published.version, equals(1));
      expect(published.speakerVolumePercent, equals(30));
      expect(published.oledInverted, isTrue);

      final (loadedCfg, _) = await service.loadCachedState();
      expect(loadedCfg.version, equals(1));
      expect(loadedCfg.speakerVolumePercent, equals(30));
      expect(loadedCfg.defaultLlmProvider, equals('gemini'));
    });
  });

  group('Esp32RemoteConfigView Widget Tests', () {
    testWidgets(
        'Renderiza simulador OLED en vivo, permite editar controles y publicar configuración v1',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Esp32RemoteConfigView(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verificar presencia de simulador OLED, nota monocromática y controles principales
      expect(find.text('Control Remoto — Satélite ESP32'), findsOneWidget);
      expect(find.byKey(const Key('esp32_oled_live_preview')), findsOneWidget);
      expect(find.text('45%'), findsOneWidget);
      expect(
        find.textContaining('monocromática celeste fija'),
        findsOneWidget,
      );

      // Activar inversión de pantalla OLED
      final invSwitch = find.byKey(const Key('esp32_oled_inverted_switch'));
      await tester.ensureVisible(invSwitch);
      await tester.tap(invSwitch);
      await tester.pumpAndSettle();
      expect(find.textContaining('Invertida'), findsOneWidget);

      // Verificar que Gemini es el primario por defecto y permite alternar a Groq
      expect(find.textContaining('GEMINI'), findsOneWidget);
      final groqChip = find.byKey(const Key('esp32_llm_default_groq_chip'));
      await tester.ensureVisible(groqChip);
      await tester.tap(groqChip);
      await tester.pumpAndSettle();
      final geminiChip = find.byKey(const Key('esp32_llm_default_gemini_chip'));
      await tester.ensureVisible(geminiChip);
      await tester.tap(geminiChip);
      await tester.pumpAndSettle();

      final customGroqInput =
          find.byKey(const Key('esp32_custom_groq_model_input'));
      await tester.ensureVisible(customGroqInput);
      await tester.enterText(customGroqInput, 'openai/gpt-oss-120b');
      await tester.pumpAndSettle();

      // Guardar y publicar hacia Supabase
      final saveBtn = find.byKey(const Key('esp32_save_publish_button'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('esp32_feedback_banner')), findsOneWidget);
      expect(find.textContaining('v1'), findsWidgets);
    });

    testWidgets(
        'Renderiza sin overflow en pantalla compacta de smartphone Android (360 x 800)',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Esp32RemoteConfigView(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('esp32_oled_live_preview')), findsOneWidget);
      expect(find.byKey(const Key('esp32_speaker_volume_slider')), findsOneWidget);
    });
  });
}
