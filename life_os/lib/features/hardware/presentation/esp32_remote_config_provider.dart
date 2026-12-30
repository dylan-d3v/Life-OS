import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/supabase_providers.dart';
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

  const Esp32RemoteConfigUiState({
    this.publishedConfig = const Esp32RemoteConfig(),
    this.draftConfig = const Esp32RemoteConfig(),
    this.deviceStatus = const Esp32RemoteStatus(),
    this.isLoading = false,
    this.isSaving = false,
    this.cloudSyncedLastSave = true,
    this.feedbackMessage,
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
    );
  }
}

final esp32RemoteConfigServiceProvider =
    Provider<Esp32RemoteConfigService>((ref) {
  return Esp32RemoteConfigService(
    client: ref.watch(supabaseClientProvider),
  );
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
