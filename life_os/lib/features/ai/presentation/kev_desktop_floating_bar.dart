import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/notifications/android_system_bridge.dart';
import '../../settings/presentation/settings_provider.dart';
import 'kev_command_bar_controller.dart';

/// Mini-Barra Flotante de Kev para Escritorio Windows ("Always-on-Top").
///
/// Cuando el usuario activa el Modo Flotante en Windows (desde la barra superior,
/// con `Ctrl + Shift + K` o desde Ajustes), la ventana de Windows se compacta
/// y permanece siempre visible encima de otros programas (Chrome, VS Code, Word, etc.)
/// con soporte completo de dictado continuo de voz (`[🎙️/⏹️]`) y envío directo (`[➤]`).
class KevDesktopFloatingBar extends ConsumerStatefulWidget {
  const KevDesktopFloatingBar({super.key});

  @override
  ConsumerState<KevDesktopFloatingBar> createState() =>
      _KevDesktopFloatingBarState();
}

class _KevDesktopFloatingBarState extends ConsumerState<KevDesktopFloatingBar> {
  late final TextEditingController _controller;
  bool _isVoiceRecording = false;
  StreamSubscription<VoiceTranscriptionEvent>? _voiceTextSub;
  StreamSubscription<bool>? _voiceStateSub;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();

    _voiceTextSub = AndroidSystemBridge.instance.onVoiceTextUpdated.listen((ev) {
      if (!mounted) return;
      _controller.text = ev.text;
      _controller.selection = TextSelection.fromPosition(
        TextPosition(offset: _controller.text.length),
      );
    });

    _voiceStateSub =
        AndroidSystemBridge.instance.onVoiceRecordingStateChanged.listen((rec) {
      if (!mounted) return;
      if (_isVoiceRecording != rec) {
        setState(() => _isVoiceRecording = rec);
      }
    });
  }

  @override
  void dispose() {
    if (_isVoiceRecording) {
      AndroidSystemBridge.instance.stopInAppVoice().ignore();
    }
    _voiceTextSub?.cancel();
    _voiceStateSub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _toggleVoiceRecording() async {
    if (_isVoiceRecording) {
      setState(() => _isVoiceRecording = false);
      final finalText = await AndroidSystemBridge.instance.stopInAppVoice();
      if (mounted && finalText.isNotEmpty) {
        _controller.text = finalText;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: _controller.text.length),
        );
      }
    } else {
      setState(() => _isVoiceRecording = true);
      await AndroidSystemBridge.instance.startInAppVoice(
        initialText: _controller.text,
      );
    }
  }

  Future<void> _handleSubmit() async {
    if (_isVoiceRecording) {
      setState(() => _isVoiceRecording = false);
      final latestVoiceText =
          await AndroidSystemBridge.instance.stopInAppVoice();
      if (latestVoiceText.trim().isNotEmpty &&
          _controller.text.trim().isEmpty) {
        _controller.text = latestVoiceText;
      }
    }

    final text = _controller.text.trim();
    if (text.isEmpty) return;

    _controller.clear();
    await ref.read(kevCommandBarProvider.notifier).executePrompt(text);
  }

  @override
  Widget build(BuildContext context) {
    final kevState = ref.watch(kevCommandBarProvider);
    final lastResult = kevState.lastResult;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF0F172A),
          border: Border.all(color: const Color(0xFF6366F1), width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 1. Cabecera: Título + Botón para restaurar ventana completa
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF6366F1), Color(0xFF818CF8)],
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Icon(
                    Icons.auto_awesome,
                    size: 13,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Kev AI — Flotante (Siempre Visible)',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const Key('exit_windows_floating_mode_button'),
                  onPressed: () {
                    ref
                        .read(appSettingsProvider.notifier)
                        .setKevFloatingBubbleEnabled(false);
                  },
                  icon: const Icon(Icons.open_in_full_rounded, size: 13),
                  label: const Text('Expandir App'),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF38BDF8),
                    visualDensity: VisualDensity.compact,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),

            // 2. Campo de entrada estilo Chat LLM: [ Texto en vivo ] [ 🎙️/⏹️ ] [ ➤ ]
            TextField(
              key: const Key('windows_floating_kev_input'),
              controller: _controller,
              autofocus: true,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: _isVoiceRecording
                    ? '🔴 Grabando voz... (Pulsa ⏹️ o ➤)'
                    : 'Habla o escribe una orden a Kev...',
                hintStyle: TextStyle(
                  color: _isVoiceRecording
                      ? const Color(0xFFF87171)
                      : const Color(0xFF64748B),
                  fontSize: 12,
                ),
                filled: true,
                fillColor: const Color(0xFF1E293B),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFF334155)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: _isVoiceRecording
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF334155),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                    color: _isVoiceRecording
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF6366F1),
                    width: 1.4,
                  ),
                ),
                suffixIcon: kevState.isProcessing
                    ? const Padding(
                        padding: EdgeInsets.all(10),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                                Color(0xFF818CF8)),
                          ),
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: const Key('windows_floating_mic_button'),
                            visualDensity: VisualDensity.compact,
                            tooltip: _isVoiceRecording
                                ? 'Detener grabación'
                                : 'Dictar por voz',
                            icon: Icon(
                              _isVoiceRecording
                                  ? Icons.stop_circle_rounded
                                  : Icons.mic_none_rounded,
                              size: 18,
                              color: _isVoiceRecording
                                  ? const Color(0xFFEF4444)
                                  : const Color(0xFF38BDF8),
                            ),
                            onPressed: _toggleVoiceRecording,
                          ),
                          IconButton(
                            key: const Key('windows_floating_send_button'),
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Enviar orden ahora',
                            icon: const Icon(
                              Icons.send_rounded,
                              size: 17,
                              color: Color(0xFF818CF8),
                            ),
                            onPressed: _handleSubmit,
                          ),
                        ],
                      ),
              ),
              onSubmitted: (_) => _handleSubmit(),
            ),
            const SizedBox(height: 6),

            // 3. Estado / Confirmación rápida de Kev
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _isVoiceRecording
                      ? '🔴 Escuchando micrófono en vivo... Pulsa ⏹️ para parar o ➤ para enviar directo.'
                      : (kevState.isProcessing
                          ? '⏳ Procesando orden con Kev (E2EE)...'
                          : (lastResult != null
                              ? '${lastResult.success ? "✅" : "❌"} ${lastResult.userMessage}'
                              : '💡 Tip: Esta barra flota sobre cualquier ventana de Windows.')),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _isVoiceRecording
                        ? const Color(0xFFF87171)
                        : (lastResult != null
                            ? (lastResult.success
                                ? const Color(0xFF34D399)
                                : const Color(0xFFF87171))
                            : const Color(0xFF94A3B8)),
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
