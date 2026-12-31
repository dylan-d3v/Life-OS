import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../domain/esp32_remote_config.dart';
import 'esp32_remote_config_provider.dart';

/// Módulo de Configuración Remota del Satélite Hardware ESP32 (Windows y Android).
///
/// Permite controlar inalámbricamente volumen seguro (10%-45%), ganancia del INMP441,
/// voz TTS, brillo activo/reloj e inversión de píxeles de la pantalla OLED GME12864,
/// tiempo de Deep Sleep, proveedor LLM predeterminado, fallback Groq ⇄ Gemini y modelos
/// personalizados sin reflashear ni usar cable USB.
class Esp32RemoteConfigView extends ConsumerStatefulWidget {
  const Esp32RemoteConfigView({super.key});

  @override
  ConsumerState<Esp32RemoteConfigView> createState() =>
      _Esp32RemoteConfigViewState();
}

class _Esp32RemoteConfigViewState extends ConsumerState<Esp32RemoteConfigView> {
  late final TextEditingController _groqModelCtrl;
  late final TextEditingController _geminiModelCtrl;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(esp32RemoteConfigProvider).draftConfig;
    _groqModelCtrl = TextEditingController(text: initial.groqModel);
    _geminiModelCtrl = TextEditingController(text: initial.geminiModel);
  }

  @override
  void dispose() {
    _groqModelCtrl.dispose();
    _geminiModelCtrl.dispose();
    super.dispose();
  }

  void _syncControllersIfNeeded(Esp32RemoteConfig draft) {
    if (_groqModelCtrl.text != draft.groqModel &&
        !FocusScope.of(context).hasFocus) {
      _groqModelCtrl.text = draft.groqModel;
    }
    if (_geminiModelCtrl.text != draft.geminiModel &&
        !FocusScope.of(context).hasFocus) {
      _geminiModelCtrl.text = draft.geminiModel;
    }
  }

  @override
  Widget build(BuildContext context) {
    final uiState = ref.watch(esp32RemoteConfigProvider);
    final draft = uiState.draftConfig;
    final status = uiState.deviceStatus;
    final notifier = ref.read(esp32RemoteConfigProvider.notifier);

    _syncControllersIfNeeded(draft);

    return Container(
      color: const Color(0xFF0F172A),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Encabezado Principal ──
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Control Remoto — Satélite ESP32',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          'Configura audio, pantalla OLED, energía y modelos IA de tu asistente de bolsillo vía Supabase.',
                          style: TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    OutlinedButton.icon(
                      key: const Key('esp32_refresh_status_button'),
                      onPressed: uiState.isLoading
                          ? null
                          : () => notifier.refreshDeviceStatus(),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(
                        uiState.isLoading
                            ? 'Consultando...'
                            : 'Actualizar Estado',
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF38BDF8),
                        side: const BorderSide(color: Color(0xFF334155)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                // ── 1. TARJETA DE ESTADO EN VIVO + SIMULADOR OLED 128x64 ──
                _buildStatusAndOledPreviewCard(uiState, draft, status),
                const SizedBox(height: 18),

                // ── 2. TARJETA DE AUDIO (MAX98357A + INMP441 + GEMINI TTS) ──
                _buildAudioSectionCard(uiState, draft, notifier),
                const SizedBox(height: 18),

                // ── 3. TARJETA DE PANTALLA OLED GME12864 Y ENERGÍA ──
                _buildOledAndPowerSectionCard(draft, notifier),
                const SizedBox(height: 18),

                // ── 4. TARJETA DE INTELIGENCIA KEV Y MODELOS PERSONALIZADOS ──
                _buildAiRoutingSectionCard(draft, notifier),
                const SizedBox(height: 20),

                if (uiState.feedbackMessage != null) ...[
                  Container(
                    key: const Key('esp32_feedback_banner'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: uiState.cloudSyncedLastSave
                          ? const Color(0x2210B981)
                          : const Color(0x22F59E0B),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: uiState.cloudSyncedLastSave
                            ? const Color(0xFF10B981)
                            : const Color(0xFFF59E0B),
                      ),
                    ),
                    child: Text(
                      uiState.feedbackMessage!,
                      style: TextStyle(
                        color: uiState.cloudSyncedLastSave
                            ? const Color(0xFF34D399)
                            : const Color(0xFFFBBF24),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],

                // ── Barra de Acciones Finales ──
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    ElevatedButton.icon(
                      key: const Key('esp32_save_publish_button'),
                      onPressed: uiState.isSaving
                          ? null
                          : () => notifier.saveAndPublishToEsp32(),
                      icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: Text(
                        uiState.isSaving
                            ? 'Enviando a Supabase...'
                            : (uiState.hasUnsavedChanges
                                ? 'Guardar y Enviar al ESP32 *'
                                : 'Reenviar Configuración al ESP32'),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const Key('esp32_reset_defaults_button'),
                      onPressed: uiState.isSaving
                          ? null
                          : () {
                              notifier.resetToSafeDefaults();
                              final reset =
                                  ref.read(esp32RemoteConfigProvider).draftConfig;
                              _groqModelCtrl.text = reset.groqModel;
                              _geminiModelCtrl.text = reset.geminiModel;
                            },
                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                      label: const Text('Restablecer Valores Seguros'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF94A3B8),
                        side: const BorderSide(color: Color(0xFF334155)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusAndOledPreviewCard(
    Esp32RemoteConfigUiState uiState,
    Esp32RemoteConfig draft,
    Esp32RemoteStatus status,
  ) {
    final pubVer = uiState.publishedConfig.version;
    final String badgeLabel;
    final Color badgeColor;

    if (uiState.hasUnsavedChanges) {
      badgeLabel = 'CAMBIOS SIN ENVIAR EN BORRADOR';
      badgeColor = const Color(0xFFF59E0B);
    } else if (pubVer == 0) {
      badgeLabel = 'VALORES POR DEFECTO (SIN PUBLICAR AÚN)';
      badgeColor = const Color(0xFF94A3B8);
    } else if (uiState.isAppliedOnDevice) {
      badgeLabel = 'SINCRONIZADO CON ESP32 (v${status.appliedVersion})';
      badgeColor = const Color(0xFF34D399);
    } else {
      badgeLabel =
          'PENDIENTE EN NUBE (v$pubVer) • DESPIERTA O TOCA PTT EN EL ESP32';
      badgeColor = const Color(0xFF38BDF8);
    }

    // Simulación realista del panel físico monocromático celeste GME12864 (128x64)
    final double intensity = (0.35 + (draft.oledBrightnessPct / 100.0) * 0.65)
        .clamp(0.35, 1.0);
    final Color cyanPixel =
        const Color(0xFF38BDF8).withValues(alpha: intensity);
    final Color darkPixel = const Color(0xFF040914);
    final Color screenBg = draft.oledInverted ? cyanPixel : darkPixel;
    final Color screenFg = draft.oledInverted ? darkPixel : cyanPixel;

    final String lastSeenText = status.lastSeenAt != null
        ? DateFormat('dd/MM HH:mm:ss').format(status.lastSeenAt!.toLocal())
        : 'Sin reporte aún';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Wrap(
        spacing: 24,
        runSpacing: 18,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  key: const Key('esp32_sync_status_badge'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: badgeColor.withAlpha(150)),
                  ),
                  child: Text(
                    badgeLabel,
                    style: TextStyle(
                      color: badgeColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Cómo recibe los cambios tu Satélite ESP32:',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '• Si está en modo reloj (Deep Sleep): al pulsar PTT despierta y aplica los cambios automáticamente.\n'
                  '• Si ya está despierto: haz un toque corto (< 0.35 s) en el botón PTT para sincronizar al instante.',
                  style: TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  children: [
                    Text(
                      'Último ACK: $lastSeenText',
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 11.5,
                      ),
                    ),
                    if (status.freeHeapKb != null)
                      Text(
                        'RAM libre: ${status.freeHeapKb} KB',
                        style: const TextStyle(
                          color: Color(0xFF34D399),
                          fontSize: 11.5,
                        ),
                      ),
                    if (status.wifiRssi != null)
                      Text(
                        'Wi-Fi: ${status.wifiRssi} dBm',
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // Simulador visual de la pantalla OLED 0.96" GME12864 (proporción 2:1)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                key: const Key('esp32_oled_live_preview'),
                width: 210,
                height: 105,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: screenBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF475569),
                    width: 2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF38BDF8)
                          .withValues(alpha: intensity * 0.18),
                      blurRadius: 12,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '25/12 22:50',
                          style: TextStyle(
                            color: screenFg,
                            fontSize: 9.5,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Row(
                          children: [
                            Icon(Icons.wifi, size: 11, color: screenFg),
                            const SizedBox(width: 4),
                            Icon(Icons.battery_full, size: 12, color: screenFg),
                          ],
                        ),
                      ],
                    ),
                    Divider(color: screenFg, height: 4, thickness: 0.8),
                    Text(
                      '* LISTO PARA VOZ *',
                      style: TextStyle(
                        color: screenFg,
                        fontSize: 11,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Vol:${draft.speakerVolumePercent}% • ${draft.isGroqPrimary ? "GROQ" : "GEMINI"}',
                      style: TextStyle(
                        color: screenFg,
                        fontSize: 9.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Vista previa OLED 0.96" (${draft.oledInverted ? "Invertida" : "Normal"} • ${draft.oledBrightnessPct}%)',
                style: const TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAudioSectionCard(
    Esp32RemoteConfigUiState uiState,
    Esp32RemoteConfig draft,
    Esp32RemoteConfigNotifier notifier,
  ) {
    final isPreviewingAnyVoice = uiState.previewingVoice != null;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.volume_up_rounded, size: 19, color: Color(0xFF38BDF8)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Audio, Micrófono y Confirmación por Voz (TTS)',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Volumen Altavoz (10% - 45%) + Botón Probar Volumen
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Volumen de salida MAX98357A (Protegido máx. 45% para 8Ω 0.5W @ 3.3V):',
                style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${draft.speakerVolumePercent}%',
                    key: const Key('esp32_volume_percent_label'),
                    style: const TextStyle(
                      color: Color(0xFF38BDF8),
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    key: const Key('esp32_preview_volume_button'),
                    onPressed: uiState.isPreviewingVolume
                        ? null
                        : () => notifier.previewSpeakerVolume(),
                    icon: const Icon(Icons.graphic_eq_rounded, size: 15),
                    label: Text(
                      uiState.isPreviewingVolume
                          ? 'Sonando...'
                          : 'Probar volumen',
                      style: const TextStyle(fontSize: 12),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF38BDF8),
                      side: const BorderSide(color: Color(0xFF334155)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ],
          ),
          Slider(
            key: const Key('esp32_speaker_volume_slider'),
            value: draft.speakerVolume,
            min: Esp32ConfigCatalog.minSafeSpeakerVolume,
            max: Esp32ConfigCatalog.maxSafeSpeakerVolume,
            divisions: 35,
            activeColor: const Color(0xFF0284C7),
            inactiveColor: const Color(0xFF0F172A),
            onChanged: (val) =>
                notifier.updateDraft((c) => c.copyWith(speakerVolume: val)),
          ),
          const SizedBox(height: 8),

          // Ganancia Micrófono INMP441 (2.5x - 15.0x)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              const Text(
                'Ganancia digital del micrófono INMP441 (Calibrado recomendado: 7.5x):',
                style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
              ),
              Text(
                '${draft.micGain.toStringAsFixed(1)}x',
                style: const TextStyle(
                  color: Color(0xFF34D399),
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('esp32_mic_gain_slider'),
            value: draft.micGain,
            min: Esp32ConfigCatalog.minMicGain,
            max: Esp32ConfigCatalog.maxMicGain,
            divisions: 25,
            activeColor: const Color(0xFF10B981),
            inactiveColor: const Color(0xFF0F172A),
            onChanged: (val) =>
                notifier.updateDraft((c) => c.copyWith(micGain: val)),
          ),
          const Divider(color: Color(0xFF334155), height: 20),

          // Switch TTS ON/OFF
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Confirmación hablada por Voz TTS (Gemini 24 kHz)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Si la desactivas, el satélite confirmará solo con tonos musicales cortos + resumen en la pantalla OLED.',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch(
                key: const Key('esp32_tts_enabled_switch'),
                value: draft.ttsEnabled,
                activeTrackColor: const Color(0xFF0284C7),
                onChanged: (val) =>
                    notifier.updateDraft((c) => c.copyWith(ttsEnabled: val)),
              ),
            ],
          ),
          if (draft.ttsEnabled) ...[
            const SizedBox(height: 12),
            const Text(
              'Timbre de voz de Kev en el altavoz (elige uno y púlsalo para probarlo antes de guardar):',
              style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final voice in Esp32ConfigCatalog.geminiTtsVoices)
                  ChoiceChip(
                    key: Key('esp32_tts_voice_chip_$voice'),
                    label: Text(voice),
                    selected: draft.ttsVoice == voice,
                    selectedColor: const Color(0xFF0284C7),
                    backgroundColor: const Color(0xFF0F172A),
                    labelStyle: TextStyle(
                      color: draft.ttsVoice == voice
                          ? Colors.white
                          : const Color(0xFF94A3B8),
                      fontSize: 12,
                    ),
                    onSelected: (_) => notifier.updateDraft(
                      (c) => c.copyWith(ttsVoice: voice),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ElevatedButton.icon(
                  key: const Key('esp32_preview_voice_button'),
                  onPressed: isPreviewingAnyVoice
                      ? null
                      : () => notifier.previewTtsVoice(draft.ttsVoice),
                  icon: isPreviewingAnyVoice
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.play_arrow_rounded, size: 17),
                  label: Text(
                    isPreviewingAnyVoice
                        ? 'Preparando "${uiState.previewingVoice}"...'
                        : 'Probar voz "${draft.ttsVoice}"',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0369A1),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                if (isPreviewingAnyVoice || uiState.isPreviewingVolume)
                  OutlinedButton.icon(
                    key: const Key('esp32_stop_preview_button'),
                    onPressed: () => notifier.stopAudioPreview(),
                    icon: const Icon(Icons.stop_rounded, size: 16),
                    label: const Text('Detener', style: TextStyle(fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFCA5A5),
                      side: const BorderSide(color: Color(0xFF475569)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (uiState.previewStatusMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('esp32_preview_status_text'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: uiState.previewStatusIsError
                      ? const Color(0xFFF59E0B)
                      : const Color(0xFF334155),
                ),
              ),
              child: Text(
                uiState.previewStatusMessage!,
                style: TextStyle(
                  color: uiState.previewStatusIsError
                      ? const Color(0xFFFBBF24)
                      : const Color(0xFF38BDF8),
                  fontSize: 11.5,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOledAndPowerSectionCard(
    Esp32RemoteConfig draft,
    Esp32RemoteConfigNotifier notifier,
  ) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.brightness_6_rounded,
                  size: 19, color: Color(0xFF38BDF8)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Pantalla OLED 0.96" (GME12864) y Ahorro de Energía',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF334155)),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded,
                    size: 16, color: Color(0xFF38BDF8)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Nota de hardware: El módulo OLED GME12864 emite luz monocromática celeste fija (no contiene LEDs RGB para cambiar a otros colores). Puedes ajustar su brillo e invertir la polaridad de píxeles (fondo celeste con texto oscuro).',
                    style: TextStyle(
                      color: Color(0xFF94A3B8),
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Brillo activo (15% - 100%)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              const Text(
                'Brillo en modo activo (piso seguro 15%):',
                style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
              ),
              Text(
                '${draft.oledBrightnessPct}%',
                style: const TextStyle(
                  color: Color(0xFF38BDF8),
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('esp32_oled_brightness_slider'),
            value: draft.oledBrightnessPct.toDouble(),
            min: Esp32ConfigCatalog.minSafeOledBrightnessPct.toDouble(),
            max: Esp32ConfigCatalog.maxActiveOledBrightnessPct.toDouble(),
            divisions: 17,
            activeColor: const Color(0xFF38BDF8),
            inactiveColor: const Color(0xFF0F172A),
            onChanged: (val) => notifier.updateDraft(
              (c) => c.copyWith(oledBrightnessPct: val.round()),
            ),
          ),

          // Brillo en Reloj Deep Sleep (15% - 85%)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              const Text(
                'Brillo del reloj grande en descanso (Deep Sleep):',
                style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
              ),
              Text(
                '${draft.oledSleepBrightnessPct}%',
                style: const TextStyle(
                  color: Color(0xFF818CF8),
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('esp32_oled_sleep_brightness_slider'),
            value: draft.oledSleepBrightnessPct.toDouble(),
            min: Esp32ConfigCatalog.minSafeOledBrightnessPct.toDouble(),
            max: Esp32ConfigCatalog.maxSleepOledBrightnessPct.toDouble(),
            divisions: 14,
            activeColor: const Color(0xFF818CF8),
            inactiveColor: const Color(0xFF0F172A),
            onChanged: (val) => notifier.updateDraft(
              (c) => c.copyWith(oledSleepBrightnessPct: val.round()),
            ),
          ),

          // Switch Invertir Píxeles
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Modo de pantalla invertida (Fondo celeste / Texto negro)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Invierte por hardware los píxeles del controlador SSD1306/SSD1315.',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch(
                key: const Key('esp32_oled_inverted_switch'),
                value: draft.oledInverted,
                activeTrackColor: const Color(0xFF38BDF8),
                onChanged: (val) =>
                    notifier.updateDraft((c) => c.copyWith(oledInverted: val)),
              ),
            ],
          ),
          const Divider(color: Color(0xFF334155), height: 22),

          // Tiempo de inactividad antes de Deep Sleep
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              const Text(
                'Tiempo de espera antes de entrar en Deep Sleep:',
                style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
              ),
              Text(
                '${draft.inactivitySleepSec} s',
                style: const TextStyle(
                  color: Color(0xFFFBBF24),
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          Slider(
            key: const Key('esp32_sleep_timeout_slider'),
            value: draft.inactivitySleepSec.toDouble(),
            min: Esp32ConfigCatalog.minSleepTimeoutSec.toDouble(),
            max: Esp32ConfigCatalog.maxSleepTimeoutSec.toDouble(),
            divisions: 21,
            activeColor: const Color(0xFFF59E0B),
            inactiveColor: const Color(0xFF0F172A),
            onChanged: (val) => notifier.updateDraft(
              (c) => c.copyWith(inactivitySleepSec: val.round()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAiRoutingSectionCard(
    Esp32RemoteConfig draft,
    Esp32RemoteConfigNotifier notifier,
  ) {
    final isGroqPrimary = draft.isGroqPrimary;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.auto_awesome_rounded,
                  size: 19, color: Color(0xFF818CF8)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Motor LLM, Fallback y Modelos Personalizados del ESP32',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'Proveedor LLM predeterminado en el satélite:',
            style: TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const Key('esp32_llm_default_gemini_chip'),
                label: const Text(
                  'Google Gemini • Recomendado (14 tools CRUD)',
                ),
                selected: !isGroqPrimary,
                selectedColor: const Color(0xFF0284C7),
                backgroundColor: const Color(0xFF0F172A),
                labelStyle: TextStyle(
                  color:
                      !isGroqPrimary ? Colors.white : const Color(0xFF94A3B8),
                  fontSize: 12,
                  fontWeight:
                      !isGroqPrimary ? FontWeight.w600 : FontWeight.normal,
                ),
                onSelected: (_) => notifier.updateDraft(
                  (c) => c.copyWith(defaultLlmProvider: 'gemini'),
                ),
              ),
              ChoiceChip(
                key: const Key('esp32_llm_default_groq_chip'),
                label: const Text('Groq Cloud • Gratis'),
                selected: isGroqPrimary,
                selectedColor: const Color(0xFF059669),
                backgroundColor: const Color(0xFF0F172A),
                labelStyle: TextStyle(
                  color: isGroqPrimary ? Colors.white : const Color(0xFF94A3B8),
                  fontSize: 12,
                  fontWeight:
                      isGroqPrimary ? FontWeight.w600 : FontWeight.normal,
                ),
                onSelected: (_) => notifier.updateDraft(
                  (c) => c.copyWith(defaultLlmProvider: 'groq'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Switch Fallback ESP32
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Fallback automático en el ESP32 (Groq ⇄ Gemini)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isGroqPrimary
                          ? 'Si Groq falla o llega al límite diario (429/404), el ESP32 salta automáticamente a Gemini (${draft.geminiModel}).'
                          : 'Si Gemini falla, el ESP32 salta automáticamente a Groq (${draft.groqModel}).',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch(
                key: const Key('esp32_llm_fallback_switch'),
                value: draft.llmFallbackEnabled,
                activeTrackColor: const Color(0xFF6366F1),
                onChanged: (val) => notifier.updateDraft(
                  (c) => c.copyWith(llmFallbackEnabled: val),
                ),
              ),
            ],
          ),
          const Divider(color: Color(0xFF334155), height: 22),

          // Selector + Input personalizado de Modelo Groq
          const Text(
            'Modelo de Groq Cloud (puedes elegir un preset o escribir otro ID si Groq lanza uno nuevo):',
            style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final m in Esp32ConfigCatalog.groqModelPresets)
                ChoiceChip(
                  key: Key('esp32_groq_preset_$m'),
                  label: Text(m),
                  selected: draft.groqModel == m,
                  selectedColor: const Color(0xFF059669),
                  backgroundColor: const Color(0xFF0F172A),
                  labelStyle: TextStyle(
                    color: draft.groqModel == m
                        ? Colors.white
                        : const Color(0xFF94A3B8),
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                  ),
                  onSelected: (_) {
                    _groqModelCtrl.text = m;
                    notifier.updateDraft((c) => c.copyWith(groqModel: m));
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('esp32_custom_groq_model_input'),
            controller: _groqModelCtrl,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontFamily: 'monospace',
            ),
            onChanged: (val) =>
                notifier.updateDraft((c) => c.copyWith(groqModel: val)),
            decoration: InputDecoration(
              labelText: 'ID de modelo Groq activo en ESP32',
              labelStyle:
                  const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              isDense: true,
              filled: true,
              fillColor: const Color(0xFF0F172A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Selector + Input personalizado de Modelo Gemini
          const Text(
            'Modelo de Google Gemini en ESP32:',
            style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final m in Esp32ConfigCatalog.geminiModelPresets)
                ChoiceChip(
                  key: Key('esp32_gemini_preset_$m'),
                  label: Text(m),
                  selected: draft.geminiModel == m,
                  selectedColor: const Color(0xFF0284C7),
                  backgroundColor: const Color(0xFF0F172A),
                  labelStyle: TextStyle(
                    color: draft.geminiModel == m
                        ? Colors.white
                        : const Color(0xFF94A3B8),
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                  ),
                  onSelected: (_) {
                    _geminiModelCtrl.text = m;
                    notifier.updateDraft((c) => c.copyWith(geminiModel: m));
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('esp32_custom_gemini_model_input'),
            controller: _geminiModelCtrl,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontFamily: 'monospace',
            ),
            onChanged: (val) =>
                notifier.updateDraft((c) => c.copyWith(geminiModel: val)),
            decoration: InputDecoration(
              labelText: 'ID de modelo Gemini activo en ESP32',
              labelStyle:
                  const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              isDense: true,
              filled: true,
              fillColor: const Color(0xFF0F172A),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
