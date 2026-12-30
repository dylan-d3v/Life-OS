import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/providers/crypto_providers.dart';
import '../../../core/providers/supabase_providers.dart';
import '../domain/api_usage_models.dart';

/// Servicio de Contabilidad y Sincronización Multi-Dispositivo (Android + Windows)
/// del gasto de API en centavos (`¢`).
///
/// Características:
/// 1. Persistencia local inmediata en `SharedPreferences` tras cada `POST` (`0 ms`).
/// 2. Fusión libre de conflictos (CRDT por `deviceId`) cifrada con AES-256-GCM en
///    `user_metadata` (`life_os_api_usage_v1`) de Supabase Auth, sumando los centavos
///    consumidos en el celular Android y en la laptop Windows sin requerir tablas SQL nuevas.
class ApiUsageTrackerService {
  static const String _kDeviceIdPref = 'life_os_api_usage_device_id_v1';
  static const String _kLedgerStatePref = 'life_os_api_usage_state_v1';
  static const String _kUserMetaKey = 'life_os_api_usage_e2ee_v1';

  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final DateTime Function() _nowProvider;

  ApiUsageTrackerService({
    this.client,
    required this.encryptionService,
    required this.vault,
    DateTime Function()? nowProvider,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  static String get _currentPlatformLabel {
    if (kIsWeb) return 'Web';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isIOS) return 'iOS';
    return 'Desktop';
  }

  Future<String> getOrCreateDeviceId([SharedPreferences? existingPrefs]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    final current = prefs.getString(_kDeviceIdPref);
    if (current != null && current.isNotEmpty) {
      return current;
    }
    final rng = Random.secure();
    final hex = List<int>.generate(4, (_) => rng.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final prefix = _currentPlatformLabel.toLowerCase();
    final newId = '${prefix}_$hex';
    await prefs.setString(_kDeviceIdPref, newId);
    return newId;
  }

  /// Carga el estado local actual calculando los acumulados del día, del mes y total.
  Future<ApiUsageSnapshot> loadSnapshot() async {
    final store = await _readLocalStore();
    return _computeSnapshot(store);
  }

  /// Registra un nuevo `POST` a la API, actualiza el libro local al instante
  /// y sincroniza en segundo plano con la nube cifrada para unificar Celular + PC.
  Future<ApiUsageSnapshot> recordPost(ApiPostUsageEvent event) async {
    final prefs = await SharedPreferences.getInstance();
    final myDeviceId = await getOrCreateDeviceId(prefs);
    final store = await _readLocalStore(prefs);
    final now = event.timestamp;
    final todayKey = ApiUsageUnits.formatDayKey(now);
    final monthKey = ApiUsageUnits.formatMonthKey(now);

    final effectiveRate = _resolveRate(
      event.model,
      customInput: store.customInputUsdPerMillion,
      customOutput: store.customOutputUsdPerMillion,
    );

    final postNanoUsd = effectiveRate.calculateCostNanoUsd(
      promptTokens: event.promptTokens,
      completionTokens: event.completionTokens,
      cachedPromptTokens: event.cachedPromptTokens,
    );

    final prev = store.ledgers[myDeviceId];
    final prevMonthNano =
        (prev != null && prev.monthKey == monthKey) ? prev.monthNanoUsd : 0;
    final prevMonthPosts =
        (prev != null && prev.monthKey == monthKey) ? prev.monthPosts : 0;
    final prevDayNano =
        (prev != null && prev.dayKey == todayKey) ? prev.dayNanoUsd : 0;
    final prevDayPosts =
        (prev != null && prev.dayKey == todayKey) ? prev.dayPosts : 0;

    // Actualizar desglose individual del modelo usado (ej. gemini-3.6-flash vs openai/gpt-oss-20b)
    final modelKey = event.model.trim().isEmpty ? 'unknown' : event.model.trim();
    final updatedModelEntries =
        Map<String, DeviceModelUsageEntry>.from(prev?.modelEntries ?? const {});
    final prevModel = updatedModelEntries[modelKey];
    final prevModelDayPosts =
        (prevModel != null && prevModel.dayKey == todayKey)
            ? prevModel.dayPosts
            : 0;
    final prevModelDayTokens =
        (prevModel != null && prevModel.dayKey == todayKey)
            ? prevModel.dayTokens
            : 0;
    final prevModelDayNano =
        (prevModel != null && prevModel.dayKey == todayKey)
            ? prevModel.dayNanoUsd
            : 0;

    updatedModelEntries[modelKey] = DeviceModelUsageEntry(
      model: modelKey,
      totalPosts: (prevModel?.totalPosts ?? 0) + 1,
      totalTokens: (prevModel?.totalTokens ?? 0) + event.totalTokens,
      totalNanoUsd: (prevModel?.totalNanoUsd ?? 0) + postNanoUsd,
      dayKey: todayKey,
      dayPosts: prevModelDayPosts + 1,
      dayTokens: prevModelDayTokens + event.totalTokens,
      dayNanoUsd: prevModelDayNano + postNanoUsd,
    );

    // Si la respuesta provino de Groq con cabeceras x-ratelimit-*, guardar el remanente real
    final isGroqPost = ModelPricingCatalog.isFreeTierModel(modelKey) ||
        event.provider.toLowerCase().contains('groq');
    final hasLiveGroqHeaders = isGroqPost &&
        event.rateLimitRequests != null &&
        event.rateRemainingRequests != null &&
        event.rateLimitRequests! > 0;

    final updatedDeviceLedger = DeviceUsageLedger(
      deviceId: myDeviceId,
      deviceLabel: _currentPlatformLabel,
      totalNanoUsd: (prev?.totalNanoUsd ?? 0) + postNanoUsd,
      totalPosts: (prev?.totalPosts ?? 0) + 1,
      monthKey: monthKey,
      monthNanoUsd: prevMonthNano + postNanoUsd,
      monthPosts: prevMonthPosts + 1,
      dayKey: todayKey,
      dayNanoUsd: prevDayNano + postNanoUsd,
      dayPosts: prevDayPosts + 1,
      updatedAtMs: now.millisecondsSinceEpoch,
      modelEntries: updatedModelEntries,
      groqHeaderDayKey: hasLiveGroqHeaders
          ? todayKey
          : (prev?.groqHeaderDayKey == todayKey ? prev?.groqHeaderDayKey : null),
      groqHeaderLimitReq: hasLiveGroqHeaders
          ? event.rateLimitRequests
          : (prev?.groqHeaderDayKey == todayKey
              ? prev?.groqHeaderLimitReq
              : null),
      groqHeaderRemainingReq: hasLiveGroqHeaders
          ? event.rateRemainingRequests
          : (prev?.groqHeaderDayKey == todayKey
              ? prev?.groqHeaderRemainingReq
              : null),
      groqHeaderAtMs: hasLiveGroqHeaders
          ? now.millisecondsSinceEpoch
          : (prev?.groqHeaderDayKey == todayKey ? prev?.groqHeaderAtMs : null),
    );

    final updatedLedgers =
        Map<String, DeviceUsageLedger>.from(store.ledgers)
          ..[myDeviceId] = updatedDeviceLedger;

    final updatedStore = store.copyWith(
      ledgers: updatedLedgers,
      lastPostNanoUsd: postNanoUsd,
      lastPostPromptTokens: event.promptTokens,
      lastPostCompletionTokens: event.completionTokens,
      lastPostModel: event.model,
      lastPostAtMs: now.millisecondsSinceEpoch,
    );

    await _writeLocalStore(updatedStore, prefs);

    // Lanzar sincronización E2EE en segundo plano (sin bloquear la respuesta de Kev)
    syncWithCloud().ignore();

    return _computeSnapshot(updatedStore);
  }

  /// Actualiza la calibración (saldo inicial en centavos y/o tarifas personalizadas por 1M de tokens).
  Future<ApiUsageSnapshot> updateCalibration({
    required double calibrationBaseCents,
    double? customInputUsdPerMillion,
    double? customOutputUsdPerMillion,
    bool clearCustomRates = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final store = await _readLocalStore(prefs);
    final nowMs = _nowProvider().millisecondsSinceEpoch;

    final updatedStore = store.copyWith(
      calibrationBaseNanoUsd: ApiUsageUnits.centsToNano(calibrationBaseCents),
      calibrationUpdatedAtMs: nowMs,
      customInputUsdPerMillion: customInputUsdPerMillion,
      customOutputUsdPerMillion: customOutputUsdPerMillion,
      clearCustomRates: clearCustomRates,
    );

    await _writeLocalStore(updatedStore, prefs);
    syncWithCloud().ignore();
    return _computeSnapshot(updatedStore);
  }

  /// Reinicia todos los contadores acumulados a `0.00 ¢` (aplicando un `resetEpochMs`
  /// que se propaga tanto a Android como a Windows al sincronizar).
  Future<ApiUsageSnapshot> resetAllUsage() async {
    final prefs = await SharedPreferences.getInstance();
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    final resetStore = _InternalUsageStore(
      resetEpochMs: nowMs,
      calibrationBaseNanoUsd: 0,
      calibrationUpdatedAtMs: nowMs,
      ledgers: const {},
    );
    await _writeLocalStore(resetStore, prefs);
    syncWithCloud().ignore();
    return _computeSnapshot(resetStore);
  }

  /// Fusiona dos conjuntos de libros mayores por dispositivo (Android + Windows)
  /// sin pérdida ni sobreescritura de centavos.
  static Map<String, DeviceUsageLedger> mergeDeviceLedgers({
    required Map<String, DeviceUsageLedger> local,
    required Map<String, DeviceUsageLedger> remote,
    required int effectiveResetEpochMs,
  }) {
    final allKeys = <String>{...local.keys, ...remote.keys};
    final merged = <String, DeviceUsageLedger>{};

    for (final id in allKeys) {
      final l = local[id];
      final r = remote[id];

      final lValid = (l != null && l.updatedAtMs >= effectiveResetEpochMs) ? l : null;
      final rValid = (r != null && r.updatedAtMs >= effectiveResetEpochMs) ? r : null;

      if (lValid != null && rValid != null) {
        // Para un mismo dispositivo, conservar siempre el registro con mayor progreso acumulado
        if (rValid.totalPosts > lValid.totalPosts ||
            (rValid.totalPosts == lValid.totalPosts &&
                rValid.totalNanoUsd >= lValid.totalNanoUsd)) {
          merged[id] = rValid;
        } else {
          merged[id] = lValid;
        }
      } else if (lValid != null) {
        merged[id] = lValid;
      } else if (rValid != null) {
        merged[id] = rValid;
      }
    }
    return merged;
  }

  /// Sincroniza bidireccionalmente con `user_metadata` cifrado (AES-256-GCM) en Supabase Auth,
  /// sumando automáticamente el gasto del celular Android y de la laptop Windows.
  Future<ApiUsageSnapshot> syncWithCloud() async {
    final prefs = await SharedPreferences.getInstance();
    var localStore = await _readLocalStore(prefs);
    final supabase = client;

    if (supabase == null || !vault.isUnlocked) {
      return _computeSnapshot(localStore);
    }
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return _computeSnapshot(localStore);
    }

    try {
      // 1. Obtener metadatos más recientes del usuario en Supabase Auth
      User? remoteUser;
      try {
        final userRes = await supabase.auth.getUser();
        remoteUser = userRes.user;
      } catch (_) {
        remoteUser = supabase.auth.currentUser;
      }

      if (remoteUser == null) {
        return _computeSnapshot(localStore);
      }

      final rawEncrypted = remoteUser.userMetadata?[_kUserMetaKey] as String?;
      _InternalUsageStore? remoteStore;

      if (rawEncrypted != null && rawEncrypted.isNotEmpty) {
        try {
          final payload = EncryptedPayload.deserialize(rawEncrypted);
          final decryptedJson = await encryptionService.decryptJson(
            payload,
            vault.activeKey,
          );
          remoteStore = _InternalUsageStore.fromJson(decryptedJson);
        } catch (_) {
          remoteStore = null;
        }
      }

      // 2. Fusionar estado local + remoto (CRDT por dispositivo)
      final effectiveReset = max(
        localStore.resetEpochMs,
        remoteStore?.resetEpochMs ?? 0,
      );

      final mergedLedgers = mergeDeviceLedgers(
        local: localStore.ledgers,
        remote: remoteStore?.ledgers ?? const {},
        effectiveResetEpochMs: effectiveReset,
      );

      final useRemoteCalib = remoteStore != null &&
          remoteStore.calibrationUpdatedAtMs >
              localStore.calibrationUpdatedAtMs;

      final useRemoteLastPost = remoteStore != null &&
          (remoteStore.lastPostAtMs ?? 0) > (localStore.lastPostAtMs ?? 0);

      final mergedStore = _InternalUsageStore(
        resetEpochMs: effectiveReset,
        calibrationBaseNanoUsd: useRemoteCalib
            ? remoteStore.calibrationBaseNanoUsd
            : localStore.calibrationBaseNanoUsd,
        calibrationUpdatedAtMs: useRemoteCalib
            ? remoteStore.calibrationUpdatedAtMs
            : localStore.calibrationUpdatedAtMs,
        customInputUsdPerMillion: useRemoteCalib
            ? remoteStore.customInputUsdPerMillion
            : localStore.customInputUsdPerMillion,
        customOutputUsdPerMillion: useRemoteCalib
            ? remoteStore.customOutputUsdPerMillion
            : localStore.customOutputUsdPerMillion,
        ledgers: mergedLedgers,
        lastPostNanoUsd: useRemoteLastPost
            ? remoteStore.lastPostNanoUsd
            : localStore.lastPostNanoUsd,
        lastPostPromptTokens: useRemoteLastPost
            ? remoteStore.lastPostPromptTokens
            : localStore.lastPostPromptTokens,
        lastPostCompletionTokens: useRemoteLastPost
            ? remoteStore.lastPostCompletionTokens
            : localStore.lastPostCompletionTokens,
        lastPostModel: useRemoteLastPost
            ? remoteStore.lastPostModel
            : localStore.lastPostModel,
        lastPostAtMs: useRemoteLastPost
            ? remoteStore.lastPostAtMs
            : localStore.lastPostAtMs,
        isCloudSynced: true,
      );

      await _writeLocalStore(mergedStore, prefs);

      // 3. Subir estado fusionado cifrado con AES-256-GCM si hubo cambios locales nuevos
      final encryptedOut = await encryptionService.encryptJson(
        mergedStore.toJson(),
        vault.activeKey,
      );
      await supabase.auth.updateUser(
        UserAttributes(
          data: {_kUserMetaKey: encryptedOut.serialize()},
        ),
      );

      return _computeSnapshot(mergedStore);
    } catch (_) {
      return _computeSnapshot(localStore);
    }
  }

  ModelPricingRate _resolveRate(
    String model, {
    double? customInput,
    double? customOutput,
  }) {
    final catalogRate = ModelPricingCatalog.forModel(model);
    // Los modelos del Free Tier de Groq siempre cuestan $0.00 incluso si hay tarifa custom de Gemini
    if (ModelPricingCatalog.isFreeTierModel(model)) {
      return catalogRate;
    }
    if (customInput != null && customOutput != null) {
      return ModelPricingRate(
        inputUsdPerMillion: customInput,
        cachedInputUsdPerMillion: customInput * 0.25,
        outputUsdPerMillion: customOutput,
      );
    }
    return catalogRate;
  }

  ApiUsageSnapshot _computeSnapshot(_InternalUsageStore store) {
    final now = _nowProvider();
    final todayKey = ApiUsageUnits.formatDayKey(now);
    final monthKey = ApiUsageUnits.formatMonthKey(now);

    int sumTotalNano = store.calibrationBaseNanoUsd;
    int sumTotalPosts = 0;
    int sumMonthNano = store.calibrationBaseNanoUsd;
    int sumMonthPosts = 0;
    int sumTodayNano = 0;
    int sumTodayPosts = 0;

    // Agregadores por modelo y cuota diaria de Groq
    final Map<String, ({
      int totalPosts,
      int todayPosts,
      int totalTokens,
      int todayTokens,
      int totalNano,
      int todayNano,
    })> modelAgg = {};

    int groqTodayLocalPosts = 0;
    int groqTodayLocalTokens = 0;
    int? freshestGroqLimitReq;
    int? freshestGroqRemReq;
    int freshestGroqHeaderMs = -1;

    for (final ledger in store.ledgers.values) {
      if (ledger.updatedAtMs < store.resetEpochMs) continue;
      sumTotalNano += ledger.totalNanoUsd;
      sumTotalPosts += ledger.totalPosts;

      if (ledger.monthKey == monthKey) {
        sumMonthNano += ledger.monthNanoUsd;
        sumMonthPosts += ledger.monthPosts;
      }
      if (ledger.dayKey == todayKey) {
        sumTodayNano += ledger.dayNanoUsd;
        sumTodayPosts += ledger.dayPosts;
      }

      for (final entry in ledger.modelEntries.values) {
        final isToday = entry.dayKey == todayKey;
        final dPosts = isToday ? entry.dayPosts : 0;
        final dTokens = isToday ? entry.dayTokens : 0;
        final dNano = isToday ? entry.dayNanoUsd : 0;

        final prevAgg = modelAgg[entry.model];
        modelAgg[entry.model] = (
          totalPosts: (prevAgg?.totalPosts ?? 0) + entry.totalPosts,
          todayPosts: (prevAgg?.todayPosts ?? 0) + dPosts,
          totalTokens: (prevAgg?.totalTokens ?? 0) + entry.totalTokens,
          todayTokens: (prevAgg?.todayTokens ?? 0) + dTokens,
          totalNano: (prevAgg?.totalNano ?? 0) + entry.totalNanoUsd,
          todayNano: (prevAgg?.todayNano ?? 0) + dNano,
        );

        if (ModelPricingCatalog.isFreeTierModel(entry.model)) {
          groqTodayLocalPosts += dPosts;
          groqTodayLocalTokens += dTokens;
        }
      }

      if (ledger.groqHeaderDayKey == todayKey &&
          ledger.groqHeaderLimitReq != null &&
          ledger.groqHeaderRemainingReq != null &&
          (ledger.groqHeaderAtMs ?? 0) > freshestGroqHeaderMs) {
        freshestGroqHeaderMs = ledger.groqHeaderAtMs ?? 0;
        freshestGroqLimitReq = ledger.groqHeaderLimitReq;
        freshestGroqRemReq = ledger.groqHeaderRemainingReq;
      }
    }

    final breakdown = modelAgg.entries.map((e) {
      final isFree = ModelPricingCatalog.isFreeTierModel(e.key);
      return ModelUsageSummary(
        model: e.key,
        providerLabel: ModelPricingCatalog.providerForModel(e.key),
        isFreeTier: isFree,
        totalPosts: e.value.totalPosts,
        todayPosts: e.value.todayPosts,
        totalTokens: e.value.totalTokens,
        todayTokens: e.value.todayTokens,
        totalNanoUsd: e.value.totalNano,
        todayNanoUsd: e.value.todayNano,
      );
    }).toList()
      ..sort((a, b) => b.totalPosts.compareTo(a.totalPosts));

    final int effectiveGroqReqLimit =
        (freshestGroqLimitReq != null && freshestGroqLimitReq > 0)
            ? freshestGroqLimitReq
            : GroqFreeQuotaStatus.defaultDailyRequestLimit;
    final int headerUsedToday =
        (freshestGroqLimitReq != null && freshestGroqRemReq != null)
            ? (freshestGroqLimitReq - freshestGroqRemReq)
                .clamp(0, freshestGroqLimitReq)
            : 0;
    final int effectiveGroqUsedReq = max(groqTodayLocalPosts, headerUsedToday);

    final groqQuota = GroqFreeQuotaStatus(
      dailyRequestLimit: effectiveGroqReqLimit,
      usedRequestsToday: effectiveGroqUsedReq,
      dailyTokenLimit: GroqFreeQuotaStatus.defaultDailyTokenLimit,
      usedTokensToday: groqTodayLocalTokens,
      syncedFromLiveHeaders: freshestGroqLimitReq != null,
    );

    return ApiUsageSnapshot(
      totalNanoUsd: sumTotalNano,
      totalPosts: sumTotalPosts,
      monthNanoUsd: sumMonthNano,
      monthPosts: sumMonthPosts,
      todayNanoUsd: sumTodayNano,
      todayPosts: sumTodayPosts,
      calibrationBaseNanoUsd: store.calibrationBaseNanoUsd,
      lastPostNanoUsd: store.lastPostNanoUsd,
      lastPostPromptTokens: store.lastPostPromptTokens,
      lastPostCompletionTokens: store.lastPostCompletionTokens,
      lastPostModel: store.lastPostModel,
      lastPostAt: store.lastPostAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(store.lastPostAtMs!)
          : null,
      customInputUsdPerMillion: store.customInputUsdPerMillion,
      customOutputUsdPerMillion: store.customOutputUsdPerMillion,
      syncedDevicesCount:
          store.ledgers.isEmpty ? 1 : store.ledgers.keys.length,
      isCloudSynced: store.isCloudSynced,
      modelBreakdown: breakdown,
      groqFreeQuota: groqQuota,
    );
  }

  Future<_InternalUsageStore> _readLocalStore([
    SharedPreferences? existingPrefs,
  ]) async {
    try {
      final prefs = existingPrefs ?? await SharedPreferences.getInstance();
      final raw = prefs.getString(_kLedgerStatePref);
      if (raw == null || raw.isEmpty) {
        return const _InternalUsageStore();
      }
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return _InternalUsageStore.fromJson(map);
    } catch (_) {
      return const _InternalUsageStore();
    }
  }

  Future<void> _writeLocalStore(
    _InternalUsageStore store, [
    SharedPreferences? existingPrefs,
  ]) async {
    try {
      final prefs = existingPrefs ?? await SharedPreferences.getInstance();
      await prefs.setString(_kLedgerStatePref, jsonEncode(store.toJson()));
    } catch (_) {}
  }
}

class _InternalUsageStore {
  final int resetEpochMs;
  final int calibrationBaseNanoUsd;
  final int calibrationUpdatedAtMs;
  final double? customInputUsdPerMillion;
  final double? customOutputUsdPerMillion;
  final Map<String, DeviceUsageLedger> ledgers;
  final int? lastPostNanoUsd;
  final int? lastPostPromptTokens;
  final int? lastPostCompletionTokens;
  final String? lastPostModel;
  final int? lastPostAtMs;
  final bool isCloudSynced;

  const _InternalUsageStore({
    this.resetEpochMs = 0,
    this.calibrationBaseNanoUsd = 0,
    this.calibrationUpdatedAtMs = 0,
    this.customInputUsdPerMillion,
    this.customOutputUsdPerMillion,
    this.ledgers = const {},
    this.lastPostNanoUsd,
    this.lastPostPromptTokens,
    this.lastPostCompletionTokens,
    this.lastPostModel,
    this.lastPostAtMs,
    this.isCloudSynced = false,
  });

  _InternalUsageStore copyWith({
    int? resetEpochMs,
    int? calibrationBaseNanoUsd,
    int? calibrationUpdatedAtMs,
    double? customInputUsdPerMillion,
    double? customOutputUsdPerMillion,
    bool clearCustomRates = false,
    Map<String, DeviceUsageLedger>? ledgers,
    int? lastPostNanoUsd,
    int? lastPostPromptTokens,
    int? lastPostCompletionTokens,
    String? lastPostModel,
    int? lastPostAtMs,
    bool? isCloudSynced,
  }) {
    return _InternalUsageStore(
      resetEpochMs: resetEpochMs ?? this.resetEpochMs,
      calibrationBaseNanoUsd:
          calibrationBaseNanoUsd ?? this.calibrationBaseNanoUsd,
      calibrationUpdatedAtMs:
          calibrationUpdatedAtMs ?? this.calibrationUpdatedAtMs,
      customInputUsdPerMillion: clearCustomRates
          ? null
          : (customInputUsdPerMillion ?? this.customInputUsdPerMillion),
      customOutputUsdPerMillion: clearCustomRates
          ? null
          : (customOutputUsdPerMillion ?? this.customOutputUsdPerMillion),
      ledgers: ledgers ?? this.ledgers,
      lastPostNanoUsd: lastPostNanoUsd ?? this.lastPostNanoUsd,
      lastPostPromptTokens: lastPostPromptTokens ?? this.lastPostPromptTokens,
      lastPostCompletionTokens:
          lastPostCompletionTokens ?? this.lastPostCompletionTokens,
      lastPostModel: lastPostModel ?? this.lastPostModel,
      lastPostAtMs: lastPostAtMs ?? this.lastPostAtMs,
      isCloudSynced: isCloudSynced ?? this.isCloudSynced,
    );
  }

  Map<String, dynamic> toJson() => {
        'reset_ms': resetEpochMs,
        'cal_n': calibrationBaseNanoUsd,
        'cal_ms': calibrationUpdatedAtMs,
        if (customInputUsdPerMillion != null)
          'c_in': customInputUsdPerMillion,
        if (customOutputUsdPerMillion != null)
          'c_out': customOutputUsdPerMillion,
        'ledgers': {
          for (final e in ledgers.entries) e.key: e.value.toJson(),
        },
        if (lastPostNanoUsd != null) 'lp_n': lastPostNanoUsd,
        if (lastPostPromptTokens != null) 'lp_in': lastPostPromptTokens,
        if (lastPostCompletionTokens != null) 'lp_out': lastPostCompletionTokens,
        if (lastPostModel != null) 'lp_m': lastPostModel,
        if (lastPostAtMs != null) 'lp_ms': lastPostAtMs,
        'synced': isCloudSynced,
      };

  factory _InternalUsageStore.fromJson(Map<String, dynamic> json) {
    final rawLedgers = json['ledgers'];
    final parsedLedgers = <String, DeviceUsageLedger>{};
    if (rawLedgers is Map) {
      for (final entry in rawLedgers.entries) {
        final v = entry.value;
        if (v is Map<String, dynamic>) {
          parsedLedgers[entry.key.toString()] = DeviceUsageLedger.fromJson(v);
        } else if (v is Map) {
          parsedLedgers[entry.key.toString()] = DeviceUsageLedger.fromJson(
            v.map((k, val) => MapEntry(k.toString(), val)),
          );
        }
      }
    }

    return _InternalUsageStore(
      resetEpochMs: (json['reset_ms'] as num?)?.toInt() ?? 0,
      calibrationBaseNanoUsd: (json['cal_n'] as num?)?.toInt() ?? 0,
      calibrationUpdatedAtMs: (json['cal_ms'] as num?)?.toInt() ?? 0,
      customInputUsdPerMillion: (json['c_in'] as num?)?.toDouble(),
      customOutputUsdPerMillion: (json['c_out'] as num?)?.toDouble(),
      ledgers: parsedLedgers,
      lastPostNanoUsd: (json['lp_n'] as num?)?.toInt(),
      lastPostPromptTokens: (json['lp_in'] as num?)?.toInt(),
      lastPostCompletionTokens: (json['lp_out'] as num?)?.toInt(),
      lastPostModel: json['lp_m'] as String?,
      lastPostAtMs: (json['lp_ms'] as num?)?.toInt(),
      isCloudSynced: json['synced'] as bool? ?? false,
    );
  }
}

// =============================================================================
// Proveedores Reactivos Riverpod para el Monitor de Gasto de la API
// =============================================================================

final apiUsageTrackerServiceProvider = Provider<ApiUsageTrackerService>((ref) {
  return ApiUsageTrackerService(
    client: ref.watch(supabaseClientProvider),
    encryptionService: ref.watch(encryptionServiceProvider),
    vault: ref.watch(keyVaultServiceProvider),
  );
});

class ApiUsageNotifier extends Notifier<ApiUsageSnapshot> {
  @override
  ApiUsageSnapshot build() {
    final service = ref.watch(apiUsageTrackerServiceProvider);
    _hydrate(service);
    return const ApiUsageSnapshot();
  }

  Future<void> _hydrate(ApiUsageTrackerService service) async {
    final localSnap = await service.loadSnapshot();
    state = localSnap;
    final syncedSnap = await service.syncWithCloud();
    state = syncedSnap;
  }

  Future<void> recordPostUsage(ApiPostUsageEvent event) async {
    final service = ref.read(apiUsageTrackerServiceProvider);
    final updated = await service.recordPost(event);
    state = updated;
  }

  Future<void> syncWithCloud() async {
    final service = ref.read(apiUsageTrackerServiceProvider);
    final synced = await service.syncWithCloud();
    state = synced;
  }

  Future<void> calibrate({
    required double calibrationBaseCents,
    double? customInputUsdPerMillion,
    double? customOutputUsdPerMillion,
    bool clearCustomRates = false,
  }) async {
    final service = ref.read(apiUsageTrackerServiceProvider);
    final updated = await service.updateCalibration(
      calibrationBaseCents: calibrationBaseCents,
      customInputUsdPerMillion: customInputUsdPerMillion,
      customOutputUsdPerMillion: customOutputUsdPerMillion,
      clearCustomRates: clearCustomRates,
    );
    state = updated;
  }

  Future<void> resetCounter() async {
    final service = ref.read(apiUsageTrackerServiceProvider);
    final updated = await service.resetAllUsage();
    state = updated;
  }
}

final apiUsageProvider = NotifierProvider<ApiUsageNotifier, ApiUsageSnapshot>(
  ApiUsageNotifier.new,
);
