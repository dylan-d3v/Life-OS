import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../domain/esp32_remote_config.dart';

/// Servicio de sincronización remota para el satélite ESP32 a través de
/// `Supabase Auth user_metadata` (`Zero-SQL`, `Zero-PC`), con caché local
/// inmediata en `SharedPreferences`.
class Esp32RemoteConfigService {
  static const String kLocalConfigPref = 'life_os_esp32_remote_config_cache_v1';
  static const String kLocalStatusPref = 'life_os_esp32_remote_status_cache_v1';
  static const String kCloudConfigMetaKey = 'life_os_esp32_config_v1';
  static const String kCloudStatusMetaKey = 'life_os_esp32_status_v1';

  final SupabaseClient? client;
  final DateTime Function() _nowProvider;

  Esp32RemoteConfigService({
    this.client,
    DateTime Function()? nowProvider,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  Future<(Esp32RemoteConfig, Esp32RemoteStatus)> loadCachedState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      Esp32RemoteConfig cfg = const Esp32RemoteConfig();
      Esp32RemoteStatus st = const Esp32RemoteStatus();

      final rawCfg = prefs.getString(kLocalConfigPref);
      if (rawCfg != null && rawCfg.isNotEmpty) {
        cfg = Esp32RemoteConfig.fromJson(
          jsonDecode(rawCfg) as Map<String, dynamic>,
        );
      }

      final rawSt = prefs.getString(kLocalStatusPref);
      if (rawSt != null && rawSt.isNotEmpty) {
        st = Esp32RemoteStatus.fromJson(
          jsonDecode(rawSt) as Map<String, dynamic>,
        );
      }

      return (cfg, st);
    } catch (_) {
      return (const Esp32RemoteConfig(), const Esp32RemoteStatus());
    }
  }

  /// Consulta `user_metadata` en Supabase Auth para traer la configuración
  /// publicada más reciente y el último acuse de recibo (`ACK`) del ESP32.
  Future<(Esp32RemoteConfig, Esp32RemoteStatus)> fetchFromCloud() async {
    final cached = await loadCachedState();
    final supabase = client;
    if (supabase == null) {
      return cached;
    }
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return cached;
    }

    try {
      User? user;
      try {
        final res = await supabase.auth.getUser();
        user = res.user;
      } catch (_) {
        user = supabase.auth.currentUser;
      }

      if (user == null) {
        return cached;
      }

      final meta = user.userMetadata ?? const <String, dynamic>{};
      Esp32RemoteConfig resolvedCfg = cached.$1;
      Esp32RemoteStatus resolvedSt = cached.$2;

      final remoteCfgRaw = meta[kCloudConfigMetaKey];
      final Map<String, dynamic>? cfgMap = _coerceMap(remoteCfgRaw);
      if (cfgMap != null) {
        final remoteCfg = Esp32RemoteConfig.fromJson(cfgMap);
        if (remoteCfg.version >= resolvedCfg.version) {
          resolvedCfg = remoteCfg;
        }
      }

      final remoteStRaw = meta[kCloudStatusMetaKey];
      final Map<String, dynamic>? stMap = _coerceMap(remoteStRaw);
      if (stMap != null) {
        resolvedSt = Esp32RemoteStatus.fromJson(stMap);
      }

      await _saveCache(resolvedCfg, resolvedSt);
      return (resolvedCfg, resolvedSt);
    } catch (_) {
      return cached;
    }
  }

  /// Incrementa la versión de configuración, aplica clamps físicos seguros,
  /// guarda localmente y publica en `Supabase Auth user_metadata`.
  Future<(Esp32RemoteConfig, bool)> publishConfig(
    Esp32RemoteConfig draft, {
    required int currentPublishedVersion,
  }) async {
    final baseVersion = draft.version > currentPublishedVersion
        ? draft.version
        : currentPublishedVersion;
    final nextConfig = draft
        .copyWith(
          version: baseVersion + 1,
          updatedAtMs: _nowProvider().millisecondsSinceEpoch,
        )
        .clamped();

    final cached = await loadCachedState();
    await _saveCache(nextConfig, cached.$2);

    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return (nextConfig, true);
    }

    final supabase = client;
    if (supabase == null) {
      return (nextConfig, false);
    }

    try {
      await supabase.auth.updateUser(
        UserAttributes(
          data: {kCloudConfigMetaKey: nextConfig.toJson()},
        ),
      );
      return (nextConfig, true);
    } catch (_) {
      return (nextConfig, false);
    }
  }

  static Map<String, dynamic>? _coerceMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.trim().startsWith('{')) {
      try {
        return jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<void> _saveCache(
    Esp32RemoteConfig cfg,
    Esp32RemoteStatus st,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kLocalConfigPref, jsonEncode(cfg.toJson()));
      await prefs.setString(kLocalStatusPref, jsonEncode(st.toJson()));
    } catch (_) {}
  }
}
