import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:life_os/features/ai/data/fallback_llm_service.dart';
import 'package:life_os/features/ai/data/gemini_llm_service.dart';
import 'package:life_os/features/ai/data/groq_llm_service.dart';
import 'package:life_os/features/ai/domain/kev_action.dart';

void main() {
  group('FallbackLlmService Tests (Groq ⇄ Gemini)', () {
    test('Usa únicamente el proveedor primario cuando responde con éxito', () async {
      int primaryCalls = 0;
      int fallbackCalls = 0;

      final primary = GroqLlmService(
        apiKey: 'gsk_valid',
        client: MockClient((_) async {
          primaryCalls++;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'function': {
                          'name': 'create_task',
                          'arguments': jsonEncode({'title': 'Tarea rápida en Groq'}),
                        },
                      }
                    ],
                  },
                }
              ],
            }),
            200,
          );
        }),
      );

      final fallback = GeminiLlmService(
        apiKey: 'AIza_valid',
        model: 'gemini-3.6-flash',
        client: MockClient((_) async {
          fallbackCalls++;
          return http.Response('{}', 500);
        }),
      );

      final service = FallbackLlmService(primary: primary, fallback: fallback);
      final action = await service.parseUserIntent('Crear tarea rápida en Groq');

      expect(action, isA<CreateTaskAction>());
      expect((action as CreateTaskAction).title, 'Tarea rápida en Groq');
      expect(primaryCalls, 1);
      expect(fallbackCalls, 0);
    });

    test('Salta automáticamente de Groq a Gemini ante HTTP 429 (cuota gratuita agotada)', () async {
      String? triggeredReason;
      int fallbackCalls = 0;

      final groqPrimary = GroqLlmService(
        apiKey: 'gsk_valid',
        client: MockClient((_) async {
          return http.Response('Rate limit reached for model', 429);
        }),
      );

      final geminiFallback = GeminiLlmService(
        apiKey: 'AIza_valid',
        model: 'gemini-3.6-flash',
        client: MockClient((_) async {
          fallbackCalls++;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'function': {
                          'name': 'log_finance',
                          'arguments': jsonEncode({
                            'type': 'expense',
                            'amount': 8.5,
                            'category': 'Alimentación',
                          }),
                        },
                      }
                    ],
                  },
                }
              ],
            }),
            200,
          );
        }),
      );

      final service = FallbackLlmService(
        primary: groqPrimary,
        fallback: geminiFallback,
        onFallbackTriggered: (reason, _, _) {
          triggeredReason = reason;
        },
      );

      final action = await service.parseUserIntent('Gasté 8.50 en almuerzo');
      expect(action, isA<LogFinanceAction>());
      expect((action as LogFinanceAction).amount, 8.5);
      expect(triggeredReason, 'http_error_429');
      expect(fallbackCalls, 1);
    });

    test('Salta automáticamente de Gemini a Groq ante fallo de red o HTTP 503', () async {
      final geminiPrimary = GeminiLlmService(
        apiKey: 'AIza_valid',
        model: 'gemini-3.6-flash',
        client: MockClient((_) async {
          return http.Response('Service Unavailable', 503);
        }),
      );

      final groqFallback = GroqLlmService(
        apiKey: 'gsk_valid',
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'function': {
                          'name': 'create_note',
                          'arguments': jsonEncode({
                            'title': 'Respaldo Groq exitoso',
                            'content': 'Guardado sin interrupción',
                          }),
                        },
                      }
                    ],
                  },
                }
              ],
            }),
            200,
          );
        }),
      );

      final service = FallbackLlmService(
        primary: geminiPrimary,
        fallback: groqFallback,
      );

      final action = await service.parseUserIntent('Anota respaldo Groq exitoso');
      expect(action, isA<CreateNoteAction>());
      expect((action as CreateNoteAction).title, 'Respaldo Groq exitoso');
    });

    test('NO dispara fallback ante una respuesta conversacional válida o entrada vacía', () async {
      int fallbackCalls = 0;

      final primary = GeminiLlmService(
        apiKey: 'AIza_valid',
        model: 'gemini-3.6-flash',
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'role': 'assistant',
                    'content': '¡Hola! Estoy listo para ayudarte.',
                  },
                }
              ],
            }),
            200,
          );
        }),
      );

      final fallback = GroqLlmService(
        apiKey: 'gsk_valid',
        client: MockClient((_) async {
          fallbackCalls++;
          return http.Response('{}', 200);
        }),
      );

      final service = FallbackLlmService(primary: primary, fallback: fallback);

      final conv = await service.parseUserIntent('Hola Kev');
      expect(conv, isA<UnknownAction>());
      expect((conv as UnknownAction).rawName, 'conversation');
      expect(fallbackCalls, 0);

      final empty = await service.parseUserIntent('   ');
      expect(empty, isA<UnknownAction>());
      expect((empty as UnknownAction).rawName, 'empty_input');
      expect(fallbackCalls, 0);
    });
  });
}
