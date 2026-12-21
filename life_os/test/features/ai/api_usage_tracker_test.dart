import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:life_os/core/crypto/crypto.dart';
import 'package:life_os/features/ai/data/api_usage_tracker_service.dart';
import 'package:life_os/features/ai/data/gemini_llm_service.dart';
import 'package:life_os/features/ai/domain/api_usage_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ApiUsageTrackerService & gemini-3.6-flash Tests', () {
    late EncryptionService encryptionService;
    late KeyVaultService vault;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      encryptionService = EncryptionService();
      vault = KeyVaultService();
      vault.setActiveKey(SecretKey(Uint8List(32)));
    });

    test(
        'GeminiLlmService (gemini-3.6-flash) extrae usage de cada POST y acumula el gasto exacto en centavos',
        () async {
      final now = DateTime(2026, 12, 7, 15, 30);
      final tracker = ApiUsageTrackerService(
        encryptionService: encryptionService,
        vault: vault,
        nowProvider: () => now,
      );

      ApiPostUsageEvent? capturedEvent;

      final mockHttpResponse = {
        'id': 'chatcmpl-36flash',
        'choices': [
          {
            'index': 0,
            'message': {
              'role': 'assistant',
              'tool_calls': [
                {
                  'id': 'call-1',
                  'type': 'function',
                  'function': {
                    'name': 'create_task',
                    'arguments': jsonEncode({
                      'title': 'Probar monitor de centavos',
                      'priority': 2,
                    }),
                  },
                }
              ],
            },
          }
        ],
        'usage': {
          'prompt_tokens': 1000,
          'completion_tokens': 100,
          'total_tokens': 1100,
        },
      };

      final mockClient = MockClient((_) async {
        return http.Response(
          jsonEncode(mockHttpResponse),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final gemini = GeminiLlmService(
        apiKey: 'test-api-key',
        model: 'gemini-3.6-flash',
        client: mockClient,
        onUsageRecorded: (ev) {
          capturedEvent = ev;
        },
      );

      await gemini.parseUserIntent(
        'Anota probar monitor de centavos',
        referenceDateTime: now,
      );

      expect(capturedEvent, isNotNull);
      expect(capturedEvent!.model, equals('gemini-3.6-flash'));
      expect(capturedEvent!.promptTokens, equals(1000));
      expect(capturedEvent!.completionTokens, equals(100));
      expect(capturedEvent!.isEstimated, isFalse);

      // Cálculo exacto para gemini-3.6-flash ($0.15 / 1M in, $0.60 / 1M out):
      // 1000 in = $0.000150 USD (0.015 ¢)
      // 100 out = $0.000060 USD (0.006 ¢)
      // Total 1 POST = $0.000210 USD = 0.021 ¢
      final snap1 = await tracker.recordPost(capturedEvent!);
      expect(snap1.totalPosts, equals(1));
      expect(snap1.todayPosts, equals(1));
      expect(snap1.monthPosts, equals(1));
      expect(snap1.formattedTotalCents, equals('0.021 ¢'));
      expect(snap1.formattedLastPostCents, equals('+0.021 ¢'));

      // Segundo POST idéntico -> sube inmediatamente a 0.042 ¢
      final snap2 = await tracker.recordPost(capturedEvent!);
      expect(snap2.totalPosts, equals(2));
      expect(snap2.formattedTotalCents, equals('0.042 ¢'));

      // Calibrar con un saldo inicial de 4.50 ¢ -> total = 4.54 ¢
      final snapCalibrated = await tracker.updateCalibration(
        calibrationBaseCents: 4.50,
      );
      expect(snapCalibrated.formattedTotalCents, equals('4.54 ¢'));
    });

    test(
        'mergeDeviceLedgers suma sin conflictos los centavos gastados en Celular Android y Laptop Windows',
        () {
      const androidLedger = DeviceUsageLedger(
        deviceId: 'android_11aa',
        deviceLabel: 'Android',
        totalNanoUsd: 25000000, // 2.50 ¢
        totalPosts: 40,
        monthKey: '2026-12',
        monthNanoUsd: 25000000,
        monthPosts: 40,
        dayKey: '2026-12-07',
        dayNanoUsd: 5000000, // 0.50 ¢
        dayPosts: 8,
        updatedAtMs: 1700000100,
      );

      const windowsLedger = DeviceUsageLedger(
        deviceId: 'windows_22bb',
        deviceLabel: 'Windows',
        totalNanoUsd: 35000000, // 3.50 ¢
        totalPosts: 60,
        monthKey: '2026-12',
        monthNanoUsd: 35000000,
        monthPosts: 60,
        dayKey: '2026-12-07',
        dayNanoUsd: 10000000, // 1.00 ¢
        dayPosts: 15,
        updatedAtMs: 1700000200,
      );

      final merged = ApiUsageTrackerService.mergeDeviceLedgers(
        local: {'windows_22bb': windowsLedger},
        remote: {'android_11aa': androidLedger},
        effectiveResetEpochMs: 0,
      );

      expect(merged.length, equals(2));
      final combinedNano = merged.values
          .fold<int>(0, (acc, item) => acc + item.totalNanoUsd);
      // 2.50 ¢ (Android) + 3.50 ¢ (Windows) = 6.00 ¢ exactos
      expect(ApiUsageUnits.formatCents(combinedNano), equals('6.00 ¢'));
    });
  });
}
