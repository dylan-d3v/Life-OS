import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// Evento de actualización de texto en vivo durante grabación continua de voz.
class VoiceTranscriptionEvent {
  final String text;
  final bool isFinalSegment;

  const VoiceTranscriptionEvent({
    required this.text,
    required this.isFinalSegment,
  });
}

/// Puente multiplataforma hacia las APIs nativas del Sistema Operativo:
/// - **Android**: `NotificationManager`, `AlarmManager`, `KevForegroundService` con `RemoteInput`,
///   `WindowManager` Overlay y `SpeechRecognizer`.
/// - **Windows 10/11**: Notificaciones Toast nativas en el Centro de Actividades de Windows (WinRT),
///   Modo Mini-Barra Flotante `Always-on-Top` sobre otras ventanas (`window_manager`) y
///   reconocimiento continuo de voz con `System.Speech.Recognition`.
///
/// En entornos de test (`FLUTTER_TEST`), opera de forma segura sin lanzar procesos externos.
class AndroidSystemBridge {
  static const MethodChannel channel =
      MethodChannel('com.example.life_os/native_system');

  static final AndroidSystemBridge instance = AndroidSystemBridge._internal();

  final StreamController<String> _externalPromptController =
      StreamController<String>.broadcast();
  final StreamController<void> _openVoiceModalController =
      StreamController<void>.broadcast();
  final StreamController<bool> _bubbleStateFromNativeController =
      StreamController<bool>.broadcast();
  final StreamController<VoiceTranscriptionEvent> _voiceTextController =
      StreamController<VoiceTranscriptionEvent>.broadcast();
  final StreamController<bool> _voiceStateController =
      StreamController<bool>.broadcast();

  bool _initialized = false;

  // Estado para dictado continuo y ventana flotante en Windows
  Process? _windowsSpeechProcess;
  String _windowsAccumulatedText = '';
  String _windowsLatestPartial = '';
  bool _windowsCompactModeActive = false;

  AndroidSystemBridge._internal() {
    _ensureInitialized();
  }

  bool get _isWindowsDesktopRuntime =>
      !kIsWeb &&
      Platform.isWindows &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  void _ensureInitialized() {
    if (_initialized) return;
    _initialized = true;
    try {
      channel.setMethodCallHandler(_handleNativeCallback);
    } catch (_) {}
  }

  /// Flujo de órdenes enviadas a Kev desde fuera de la app (Notificación Permanente o Botón Flotante).
  Stream<String> get onExternalKevPrompt => _externalPromptController.stream;

  /// Evento emitido cuando el usuario pulsa "🎙️ Hablar" desde la notificación para abrir el modal de voz.
  Stream<void> get onOpenKevVoiceModal => _openVoiceModalController.stream;

  /// Flujo cuando el usuario activa/oculta el botón flotante desde la notificación permanente o con "✕".
  Stream<bool> get onBubbleStateChangedFromNative =>
      _bubbleStateFromNativeController.stream;

  /// Flujo de texto transcrito en tiempo real mientras el usuario habla en el micrófono de Kev.
  Stream<VoiceTranscriptionEvent> get onVoiceTextUpdated =>
      _voiceTextController.stream;

  /// Flujo del estado activo/inactivo del micrófono (`true` = grabando, `false` = detenido).
  Stream<bool> get onVoiceRecordingStateChanged => _voiceStateController.stream;

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    switch (call.method) {
      case 'onExternalKevPrompt':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final prompt = (args?['prompt'] as String?)?.trim() ?? '';
        if (prompt.isNotEmpty) {
          _externalPromptController.add(prompt);
        }
        break;
      case 'onOpenKevVoiceModal':
        _openVoiceModalController.add(null);
        break;
      case 'onKevSettingsChangedFromNative':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final bubbleEnabled = args?['bubbleEnabled'] as bool?;
        if (bubbleEnabled != null) {
          _bubbleStateFromNativeController.add(bubbleEnabled);
        }
        break;
      case 'onVoiceTextUpdated':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final text = (args?['text'] as String?) ?? '';
        final isFinal = (args?['isFinalSegment'] as bool?) ?? false;
        _voiceTextController.add(
          VoiceTranscriptionEvent(text: text, isFinalSegment: isFinal),
        );
        break;
      case 'onVoiceRecordingStateChanged':
        final args = call.arguments as Map<dynamic, dynamic>?;
        final isRecording = (args?['isRecording'] as bool?) ?? false;
        _voiceStateController.add(isRecording);
        final finalText = args?['text'] as String?;
        if (finalText != null && finalText.isNotEmpty) {
          _voiceTextController.add(
            VoiceTranscriptionEvent(text: finalText, isFinalSegment: true),
          );
        }
        break;
    }
    return null;
  }

  /// Solicita permisos del sistema en Android 13+ (`POST_NOTIFICATIONS` y `RECORD_AUDIO`).
  Future<void> requestSystemPermissions() async {
    if (_isWindowsDesktopRuntime) return;
    try {
      await channel.invokeMethod<bool>('requestSystemPermissions');
    } catch (_) {}
  }

  /// Publica inmediatamente una notificación real en el panel de notificaciones del sistema
  /// (Android `NotificationManager` o Windows 10/11 `ToastNotificationManager` en el Centro de Actividades).
  Future<void> showSystemNotification({
    required int notificationId,
    required String title,
    required String body,
    required String tone,
  }) async {
    if (_isWindowsDesktopRuntime) {
      await _showWindowsToastNotification(
        title: title,
        body: body,
        silent: tone == 'silent',
        isAlarm: tone == 'alarm',
      );
      return;
    }
    try {
      await channel.invokeMethod<bool>('showSystemNotification', {
        'notificationId': notificationId,
        'title': title,
        'body': body,
        'tone': tone,
      });
    } catch (_) {}
  }

  /// Dispara una Notificación Toast nativa de Windows 10/11 en la esquina inferior derecha y Centro de Actividades.
  Future<void> _showWindowsToastNotification({
    required String title,
    required String body,
    required bool silent,
    bool isAlarm = false,
  }) async {
    try {
      final safeTitle = _escapeXml(title);
      final safeBody = _escapeXml(body);
      final audioNode = silent
          ? '<audio silent="true"/>'
          : (isAlarm
              ? '<audio src="ms-winsoundevent:Notification.Looping.Alarm" loop="true"/>'
              : '<audio src="ms-winsoundevent:Notification.Default"/>');
      final scenarioAttr = isAlarm ? ' scenario="alarm"' : '';

      final psScript = '''
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
\$xmlStr = @"
<toast$scenarioAttr>
  <visual>
    <binding template="ToastGeneric">
      <text>$safeTitle</text>
      <text>$safeBody</text>
    </binding>
  </visual>
  $audioNode
</toast>
"@
\$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
\$xml.LoadXml(\$xmlStr)
\$toast = [Windows.UI.Notifications.ToastNotification]::new(\$xml)
\$appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier(\$appId).Show(\$toast)
''';

      await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', psScript],
        runInShell: false,
      );
    } catch (_) {}
  }

  String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;')
        .replaceAll(r'$', '');
  }

  /// Programa una alarma en el `AlarmManager` del sistema Android para despertar y mostrar la notificación.
  /// (En Windows el `Timer` en memoria de `NotificationService` dispara `showSystemNotification` -> Toast nativo).
  Future<void> scheduleSystemReminder({
    required int notificationId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required String tone,
  }) async {
    if (_isWindowsDesktopRuntime) return;
    try {
      await channel.invokeMethod<bool>('scheduleSystemReminder', {
        'notificationId': notificationId,
        'title': title,
        'body': body,
        'scheduledAtMillis': scheduledAt.millisecondsSinceEpoch,
        'tone': tone,
      });
    } catch (_) {}
  }

  /// Cancela un recordatorio programado en el `AlarmManager` y retira su notificación del panel del sistema.
  Future<void> cancelSystemReminder(int notificationId) async {
    if (_isWindowsDesktopRuntime) return;
    try {
      await channel.invokeMethod<bool>('cancelSystemReminder', {
        'notificationId': notificationId,
      });
    } catch (_) {}
  }

  /// Cancela todas las alarmas y notificaciones programadas en el sistema Android.
  Future<void> cancelAllSystemReminders() async {
    if (_isWindowsDesktopRuntime) return;
    try {
      await channel.invokeMethod<bool>('cancelAllSystemReminders');
    } catch (_) {}
  }

  /// Configura el servicio en primer plano de Kev:
  /// - En **Android**: Notificación Permanente + Botón Flotante sobre otras apps.
  /// - En **Windows**: Activa o desactiva el modo Mini-Barra Flotante `Always-on-Top` sobre otras ventanas.
  Future<void> configureKevSystemService({
    required bool persistentEnabled,
    required bool bubbleEnabled,
    String? statusText,
  }) async {
    if (_isWindowsDesktopRuntime) {
      await _applyWindowsFloatingMode(bubbleEnabled);
      return;
    }
    try {
      await channel.invokeMethod<Map<dynamic, dynamic>>(
        'configureKevSystemService',
        {
          'persistentEnabled': persistentEnabled,
          'bubbleEnabled': bubbleEnabled,
          'statusText': ?statusText,
        },
      );
    } catch (_) {}
  }

  /// Alterna en Windows entre la ventana completa de escritorio (1280x800) y la
  /// Mini-Barra Flotante de Kev Always-on-Top (430x210) que flota sobre otros programas.
  Future<void> _applyWindowsFloatingMode(bool floatingEnabled) async {
    if (!_isWindowsDesktopRuntime) return;
    if (_windowsCompactModeActive == floatingEnabled) return;
    _windowsCompactModeActive = floatingEnabled;

    try {
      if (floatingEnabled) {
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setMinimumSize(const Size(360, 185));
        await windowManager.setSize(const Size(440, 210));
        await windowManager.setTitle('✨ Kev AI — Barra Flotante Life-OS');
      } else {
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setMinimumSize(const Size(960, 640));
        await windowManager.setSize(const Size(1280, 800));
        await windowManager.center();
        await windowManager.setTitle('Life-OS — Ecosistema Personal E2EE');
      }
    } catch (_) {}
  }

  /// Actualiza el subtítulo de la Notificación Permanente y del Botón Flotante con la respuesta de Kev.
  Future<void> updateKevExecutionResult({
    required String message,
    required bool isError,
  }) async {
    if (_isWindowsDesktopRuntime) return;
    try {
      await channel.invokeMethod<bool>('updateKevExecutionResult', {
        'message': message,
        'isError': isError,
      });
    } catch (_) {}
  }

  /// Verifica si la app cuenta con el permiso de superposición (En Windows siempre es `true`).
  Future<bool> canDrawOverlays() async {
    if (_isWindowsDesktopRuntime) return true;
    try {
      final res = await channel.invokeMethod<bool>('canDrawOverlays');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Abre la pantalla del sistema Android para conceder el permiso "Mostrar sobre otras aplicaciones".
  Future<bool> requestOverlayPermission() async {
    if (_isWindowsDesktopRuntime) return true;
    try {
      final res = await channel.invokeMethod<bool>('requestOverlayPermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Inicia el dictado continuo de voz estilo Chat LLM (en Android con `SpeechRecognizer`
  /// y en Windows con `System.Speech.Recognition.SpeechRecognitionEngine`).
  Future<void> startInAppVoice({String initialText = ''}) async {
    if (_isWindowsDesktopRuntime) {
      await _startWindowsContinuousVoice(initialText);
      return;
    }
    try {
      await channel.invokeMethod<bool>('startInAppVoice', {
        'initialText': initialText,
      });
    } catch (_) {}
  }

  /// Detiene manualmente el dictado de voz continuo y retorna el texto acumulado.
  Future<String> stopInAppVoice() async {
    if (_isWindowsDesktopRuntime) {
      return _stopWindowsContinuousVoice();
    }
    try {
      final res = await channel.invokeMethod<String>('stopInAppVoice');
      return res ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _startWindowsContinuousVoice(String initialText) async {
    await _stopWindowsContinuousVoice();
    _windowsAccumulatedText = initialText.trim();
    _windowsLatestPartial = '';
    _voiceStateController.add(true);

    const psSpeechScript = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
try {
  Add-Type -AssemblyName System.Speech
  $rec = New-Object System.Speech.Recognition.SpeechRecognitionEngine
  $rec.LoadGrammar((New-Object System.Speech.Recognition.DictationGrammar))
  $rec.SetInputToDefaultAudioDevice()
  Register-ObjectEvent -InputObject $rec -EventName SpeechHypothesized -Action {
    $t = $Event.SourceEventArgs.Result.Text
    if ($t) { [Console]::WriteLine("PARTIAL:$t") }
  } | Out-Null
  Register-ObjectEvent -InputObject $rec -EventName SpeechRecognized -Action {
    $t = $Event.SourceEventArgs.Result.Text
    if ($t) { [Console]::WriteLine("FINAL:$t") }
  } | Out-Null
  $rec.RecognizeAsync([System.Speech.Recognition.RecognizeMode]::Multiple)
  while ($true) { Start-Sleep -Milliseconds 150 }
} catch {
  [Console]::WriteLine("ERROR:$($_.Exception.Message)")
}
''';

    try {
      final process = await Process.start(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', psSpeechScript],
        runInShell: false,
      );
      _windowsSpeechProcess = process;

      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        final trimmed = line.trim();
        if (trimmed.startsWith('PARTIAL:')) {
          final partial = trimmed.substring('PARTIAL:'.length).trim();
          if (partial.isNotEmpty) {
            _windowsLatestPartial = partial;
            final combined = _combineStrings(_windowsAccumulatedText, partial);
            _voiceTextController.add(
              VoiceTranscriptionEvent(text: combined, isFinalSegment: false),
            );
          }
        } else if (trimmed.startsWith('FINAL:')) {
          final finalSeg = trimmed.substring('FINAL:'.length).trim();
          if (finalSeg.isNotEmpty) {
            _windowsAccumulatedText =
                _combineStrings(_windowsAccumulatedText, finalSeg);
            _windowsLatestPartial = '';
            _voiceTextController.add(
              VoiceTranscriptionEvent(
                text: _windowsAccumulatedText,
                isFinalSegment: true,
              ),
            );
          }
        }
      });
    } catch (_) {
      _voiceStateController.add(false);
    }
  }

  Future<String> _stopWindowsContinuousVoice() async {
    if (_windowsLatestPartial.isNotEmpty) {
      _windowsAccumulatedText =
          _combineStrings(_windowsAccumulatedText, _windowsLatestPartial);
      _windowsLatestPartial = '';
    }
    try {
      _windowsSpeechProcess?.kill();
    } catch (_) {}
    _windowsSpeechProcess = null;
    _voiceStateController.add(false);
    if (_windowsAccumulatedText.isNotEmpty) {
      _voiceTextController.add(
        VoiceTranscriptionEvent(
          text: _windowsAccumulatedText,
          isFinalSegment: true,
        ),
      );
    }
    return _windowsAccumulatedText;
  }

  String _combineStrings(String base, String addition) {
    final b = base.trim();
    final a = addition.trim();
    if (b.isEmpty) return a;
    if (a.isEmpty) return b;
    return '$b $a';
  }

  /// Recupera cualquier orden que haya sido enviada desde la notificación antes de que Flutter terminara de arrancar.
  Future<void> consumePendingExternalActions() async {
    if (_isWindowsDesktopRuntime) return;
    try {
      final res = await channel.invokeMethod<Map<dynamic, dynamic>>(
        'consumePendingExternalActions',
      );
      if (res == null) return;
      final prompts = (res['prompts'] as List<dynamic>?) ?? const [];
      for (final p in prompts) {
        final str = p?.toString().trim() ?? '';
        if (str.isNotEmpty) {
          _externalPromptController.add(str);
        }
      }
      final openVoice = (res['openVoice'] as bool?) ?? false;
      if (openVoice) {
        _openVoiceModalController.add(null);
      }
    } catch (_) {}
  }

  // ===========================================================================
  // BIOMETRÍA NATIVA MULTIPLATAFORMA (HUELLA ANDROID & WINDOWS HELLO)
  // ===========================================================================

  /// Obtiene la ruta privada de almacenamiento interno de la aplicación en Android (`context.filesDir`).
  Future<String?> getAppDataDirectory() async {
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    if (_isWindowsDesktopRuntime) {
      return Platform.environment['LOCALAPPDATA'];
    }
    try {
      return await channel.invokeMethod<String>('getAppDataDirectory');
    } catch (_) {
      return null;
    }
  }

  /// Consulta la disponibilidad real del sensor de Huella Digital (Android)
  /// o Windows Hello (Windows 10/11).
  Future<Map<String, dynamic>> checkBiometricAvailability() async {
    final defaultLabel =
        (!kIsWeb && Platform.isWindows) ? 'Windows Hello' : 'Huella Digital';
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return {
        'available': false,
        'status': 'unavailable',
        'label': defaultLabel,
      };
    }

    try {
      final res = await channel.invokeMethod<Map<dynamic, dynamic>>(
        'checkBiometricAvailability',
      );
      if (res != null) {
        return {
          'available': (res['available'] as bool?) ?? false,
          'status': (res['status'] as String?) ?? 'unavailable',
          'label': (res['label'] as String?) ?? defaultLabel,
          if (res['error'] != null) 'error': res['error'].toString(),
        };
      }
    } catch (_) {
      // Fallback para Windows si se ejecuta sobre un runner previo sin recompilar C++
      if (_isWindowsDesktopRuntime) {
        return _checkWindowsHelloPowerShellFallback();
      }
    }

    return {
      'available': false,
      'status': 'unavailable',
      'label': defaultLabel,
    };
  }

  /// Solicita autenticación biométrica nativa (BiometricPrompt en Android o Windows Hello en Windows).
  Future<Map<String, dynamic>> authenticateBiometric({
    required String title,
    required String reason,
  }) async {
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return {
        'authenticated': false,
        'error': 'Entorno de prueba sin sensor físico',
      };
    }

    try {
      final res = await channel.invokeMethod<Map<dynamic, dynamic>>(
        'authenticateBiometric',
        {
          'title': title,
          'reason': reason,
        },
      );
      if (res != null) {
        return {
          'authenticated': (res['authenticated'] as bool?) ?? false,
          if (res['error'] != null) 'error': res['error'].toString(),
        };
      }
    } catch (e) {
      if (_isWindowsDesktopRuntime) {
        return _authenticateWindowsHelloPowerShellFallback(reason);
      }
      return {
        'authenticated': false,
        'error': e.toString(),
      };
    }

    return {
      'authenticated': false,
      'error': 'No se recibió respuesta del sensor biométrico.',
    };
  }

  Future<Map<String, dynamic>> _checkWindowsHelloPowerShellFallback() async {
    try {
      const ps = r'''
[Windows.Security.Credentials.UI.UserConsentVerifier, Windows.Security.Credentials.UI, ContentType = WindowsRuntime] | Out-Null
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
$op = [Windows.Security.Credentials.UI.UserConsentVerifier]::CheckAvailabilityAsync()
$task = $asTask.MakeGenericMethod([Windows.Security.Credentials.UI.UserConsentVerifierAvailability]).Invoke($null, @($op))
$task.Wait()
Write-Output $task.Result
''';
      final proc = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', ps],
        runInShell: false,
      );
      final out = proc.stdout.toString().trim();
      final isAvail = out == 'Available';
      return {
        'available': isAvail,
        'status': isAvail ? 'available' : 'unavailable',
        'label': 'Windows Hello',
      };
    } catch (_) {
      return {
        'available': false,
        'status': 'unavailable',
        'label': 'Windows Hello',
      };
    }
  }

  Future<Map<String, dynamic>> _authenticateWindowsHelloPowerShellFallback(
    String reason,
  ) async {
    try {
      final safeReason = reason.replaceAll("'", '');
      final ps = '''
[Windows.Security.Credentials.UI.UserConsentVerifier, Windows.Security.Credentials.UI, ContentType = WindowsRuntime] | Out-Null
Add-Type -AssemblyName System.Runtime.WindowsRuntime
\$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { \$_.Name -eq 'AsTask' -and \$_.GetParameters().Count -eq 1 -and \$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
\$op = [Windows.Security.Credentials.UI.UserConsentVerifier]::RequestVerificationAsync('$safeReason')
\$task = \$asTask.MakeGenericMethod([Windows.Security.Credentials.UI.UserConsentVerificationResult]).Invoke(\$null, @(\$op))
\$task.Wait()
Write-Output \$task.Result
''';
      final proc = await Process.run(
        'powershell',
        ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', ps],
        runInShell: false,
      );
      final out = proc.stdout.toString().trim();
      final verified = out == 'Verified';
      return {
        'authenticated': verified,
        if (!verified) 'error': 'Verificación de Windows Hello cancelada o fallida.',
      };
    } catch (e) {
      return {
        'authenticated': false,
        'error': e.toString(),
      };
    }
  }
}
