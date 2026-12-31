import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/supabase_providers.dart';
import '../data/esp32_audio_preview_service.dart';
import '../data/esp32_remote_config_service.dart';
import '../domain/esp32_remote_config.dart';

class Esp32RemoteConfigUiState {
  final Esp32RemoteConfig publishedConfig;
  final Esp32RemoteConfig draftConfig;
  final Esp32RemoteStatus deviceStatus;
  final bool isLoading;
  final bool isSaving;
  final bool cloudSyncedLastSave;
  final String? feedbackMessage;
  final bool isPreviewingVolume;
  final String? previewingVoice;
  final String? previewStatusMessage;
  final bool previewStatusIsError;

  const Esp32RemoteConfigUiState({
    this.publishedConfig = const Esp32RemoteConfig(),
    this.draftConfig = const Esp32RemoteConfig(),
    this.deviceStatus = const Esp32RemoteStatus(),
    this.isLoading = false,
    this.isSaving = false,
    this.cloudSyncedLastSave = true,
    this.feedbackMessage,
    this.isPreviewingVolume = false,
    this.previewingVoice,
    this.previewStatusMessage,
    this.previewStatusIsError = false,
  });

  bool get hasUnsavedChanges =>
      !draftConfig.hasSameParametersAs(publishedConfig);

  bool get isAppliedOnDevice =>
      publishedConfig.version > 0 &&
      deviceStatus.appliedVersion >= publishedConfig.version;

  Esp32RemoteConfigUiState copyWith({
    Esp32RemoteConfig? publishedConfig,
    Esp32RemoteConfig? draftConfig,
    Esp32RemoteStatus? deviceStatus,
    bool? isLoading,
    bool? isSaving,
    bool? cloudSyncedLastSave,
    String? feedbackMessage,
    bool clearFeedback = false,
    bool? isPreviewingVolume,
    String? previewingVoice,
    bool clearPreviewingVoice = false,
    String? previewStatusMessage,
    bool clearPreviewStatus = false,
    bool? previewStatusIsError,
  }) {
    return Esp32RemoteConfigUiState(
      publishedConfig: publishedConfig ?? this.publishedConfig,
      draftConfig: draftConfig ?? this.draftConfig,
      deviceStatus: deviceStatus ?? this.deviceStatus,
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      cloudSyncedLastSave: cloudSyncedLastSave ?? this.cloudSyncedLastSave,
      feedbackMessage:
          clearFeedback ? null : (feedbackMessage ?? this.feedbackMessage),
      isPreviewingVolume: isPreviewingVolume ?? this.isPreviewingVolume,
      previewingVoice: clearPreviewingVoice
          ? null
          : (previewingVoice ?? this.previewingVoice),
      previewStatusMessage: clearPreviewStatus
          ? null
          : (previewStatusMessage ?? this.previewStatusMessage),
      previewStatusIsError: previewStatusIsError ?? this.previewStatusIsError,
    );
  }
}

final esp32RemoteConfigServiceProvider =
    Provider<Esp32RemoteConfigService>((ref) {
  return Esp32RemoteConfigService(
    client: ref.watch(supabaseClientProvider),
  );
});

final esp32AudioPreviewServiceProvider =
    Provider<Esp32AudioPreviewService>((ref) {
  final service = Esp32AudioPreviewService();
  ref.onDispose(() {
    service.dispose();
  });
  return service;
});

class Esp32RemoteConfigNotifier extends Notifier<Esp32RemoteConfigUiState> {
  @override
  Esp32RemoteConfigUiState build() {
    final service = ref.watch(esp32RemoteConfigServiceProvider);
    _hydrate(service);
    return const Esp32RemoteConfigUiState(isLoading: true);
  }

  Future<void> _hydrate(Esp32RemoteConfigService service) async {
    final cached = await service.loadCachedState();
    state = state.copyWith(
      publishedConfig: cached.$1,
      draftConfig: cached.$1,
      deviceStatus: cached.$2,
      isLoading: true,
    );

    final remote = await service.fetchFromCloud();
    state = state.copyWith(
      publishedConfig: remote.$1,
      draftConfig: remote.$1,
      deviceStatus: remote.$2,
      isLoading: false,
    );
  }

  void updateDraft(Esp32RemoteConfig Function(Esp32RemoteConfig current) fn) {
    state = state.copyWith(
      draftConfig: fn(state.draftConfig).clamped(),
      clearFeedback: true,
    );
  }

  void resetToSafeDefaults() {
    final defaults = Esp32RemoteConfig(version: state.publishedConfig.version);
    state = state.copyWith(
      draftConfig: defaults,
      feedbackMessage:
          'Valores seguros restablecidos en el borrador. Pulsa "Guardar y Enviar al ESP32" para aplicarlos.',
    );
  }

  Future<void> refreshDeviceStatus() async {
    final service = ref.read(esp32RemoteConfigServiceProvider);
    state = state.copyWith(isLoading: true, clearFeedback: true);
    final remote = await service.fetchFromCloud();
    final keepDraft = state.hasUnsavedChanges ? state.draftConfig : remote.$1;
    state = state.copyWith(
      publishedConfig: remote.$1,
      draftConfig: keepDraft,
      deviceStatus: remote.$2,
      isLoading: false,
    );
  }

  Future<void> previewSpeakerVolume() async {
    final audio = ref.read(esp32AudioPreviewServiceProvider);
    final pct = state.draftConfig.speakerVolumePercent;
    state = state.copyWith(
      isPreviewingVolume: true,
      clearPreviewingVoice: true,
      previewStatusMessage:
          'Probando tono de referencia del ESP32 al $pct% (escala relativa)...',
      previewStatusIsError: false,
    );

    try {
      await audio.previewSpeakerVolume(state.draftConfig.speakerVolume);
      state = state.copyWith(
        isPreviewingVolume: false,
        previewStatusMessage:
            'Tono de prueba reproducido al $pct% (referencia relativa antes de enviar al ESP32).',
        previewStatusIsError: false,
      );
    } catch (e) {
      state = state.copyWith(
        isPreviewingVolume: false,
        previewStatusMessage: 'No se pudo reproducir el tono de prueba: $e',
        previewStatusIsError: true,
      );
    }
  }

  Future<void> previewTtsVoice([String? voiceOverride]) async {
    final audio = ref.read(esp32AudioPreviewServiceProvider);
    final targetVoice = voiceOverride ?? state.draftConfig.ttsVoice;
    final wasCached = audio.isVoiceCached(targetVoice);

    state = state.copyWith(
      isPreviewingVolume: false,
      previewingVoice: targetVoice,
      previewStatusMessage: wasCached
          ? 'Reproduciendo timbre "$targetVoice" desde caché...'
          : 'Sintetizando muestra real de "$targetVoice" con Gemini TTS...',
      previewStatusIsError: false,
    );

    final result = await audio.previewTtsVoice(
      voiceName: targetVoice,
      esp32SpeakerVolume: state.draftConfig.speakerVolume,
    );

    state = state.copyWith(
      clearPreviewingVoice: true,
      previewStatusMessage: result.message,
      previewStatusIsError: !result.success,
    );
  }

  Future<void> stopAudioPreview() async {
    final audio = ref.read(esp32AudioPreviewServiceProvider);
    await audio.stop();
    state = state.copyWith(
      isPreviewingVolume: false,
      clearPreviewingVoice: true,
      previewStatusMessage: 'Vista previa de audio detenida.',
      previewStatusIsError: false,
    );
  }

  Future<bool> saveAndPublishToEsp32() async {
    final service = ref.read(esp32RemoteConfigServiceProvider);
    state = state.copyWith(isSaving: true, clearFeedback: true);

    final (saved, syncedOk) = await service.publishConfig(
      state.draftConfig,
      currentPublishedVersion: state.publishedConfig.version,
    );

    state = state.copyWith(
      publishedConfig: saved,
      draftConfig: saved,
      isSaving: false,
      cloudSyncedLastSave: syncedOk,
      feedbackMessage: syncedOk
          ? 'Configuración v${saved.version} enviada a Supabase. Despierta tu ESP32 o da un toque corto a PTT para aplicarla al instante.'
          : 'Guardada localmente (v${saved.version}), pero sin conexión actual a Supabase. Vuelve a enviarla con internet.',
    );
    return syncedOk;
  }
}

final esp32RemoteConfigProvider =
    NotifierProvider<Esp32RemoteConfigNotifier, Esp32RemoteConfigUiState>(
  Esp32RemoteConfigNotifier.new,
);
