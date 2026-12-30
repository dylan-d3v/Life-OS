import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/notifications/android_system_bridge.dart';

/// Proveedor LLM predeterminado seleccionable por el usuario en Ajustes (Opción A: Gemini por defecto).
enum KevLlmProviderPreference {
  gemini('gemini', 'Google Gemini', 'gemini-3.6-flash', isFreeTier: false),
  groq('groq', 'Groq Cloud', 'openai/gpt-oss-20b', isFreeTier: true);

  final String key;
  final String displayName;
  final String defaultModel;
  final bool isFreeTier;

  const KevLlmProviderPreference(
    this.key,
    this.displayName,
    this.defaultModel, {
    required this.isFreeTier,
  });

  KevLlmProviderPreference get fallbackCounterpart =>
      this == KevLlmProviderPreference.gemini
          ? KevLlmProviderPreference.groq
          : KevLlmProviderPreference.gemini;

  static KevLlmProviderPreference fromKey(String? raw) {
    if (raw == 'groq') return KevLlmProviderPreference.groq;
    return KevLlmProviderPreference.gemini;
  }
}

/// Preferencias configurables del sistema por dispositivo (Fase 4 y Fase 5 - F1).
class AppSettingsState {
  final bool kevFabVisible;
  final bool kevPersistentNotificationEnabled;
  final bool kevFloatingBubbleEnabled;
  final bool notificationsEnabled;
  final int dailyReminderHour;
  final int dailyReminderMinute;
  final String notificationTone;
  final bool biometricAppLockEnabled;
  final int biometricLockGraceMinutes;
  final KevLlmProviderPreference defaultLlmProvider;
  final bool llmFallbackEnabled;

  const AppSettingsState({
    this.kevFabVisible = true,
    this.kevPersistentNotificationEnabled = true,
    this.kevFloatingBubbleEnabled = false,
    this.notificationsEnabled = true,
    this.dailyReminderHour = 9,
    this.dailyReminderMinute = 0,
    this.notificationTone = 'default',
    this.biometricAppLockEnabled = false,
    this.biometricLockGraceMinutes = 5,
    this.defaultLlmProvider = KevLlmProviderPreference.gemini,
    this.llmFallbackEnabled = true,
  });

  String get formattedReminderTime =>
      '${dailyReminderHour.toString().padLeft(2, '0')}:${dailyReminderMinute.toString().padLeft(2, '0')}';

  String get formattedGracePeriod {
    if (biometricLockGraceMinutes < 0) return 'Solo al iniciar la app';
    if (biometricLockGraceMinutes == 0) return 'Inmediato';
    if (biometricLockGraceMinutes == 1) return '1 minuto';
    return '$biometricLockGraceMinutes minutos';
  }

  AppSettingsState copyWith({
    bool? kevFabVisible,
    bool? kevPersistentNotificationEnabled,
    bool? kevFloatingBubbleEnabled,
    bool? notificationsEnabled,
    int? dailyReminderHour,
    int? dailyReminderMinute,
    String? notificationTone,
    bool? biometricAppLockEnabled,
    int? biometricLockGraceMinutes,
    KevLlmProviderPreference? defaultLlmProvider,
    bool? llmFallbackEnabled,
  }) {
    return AppSettingsState(
      kevFabVisible: kevFabVisible ?? this.kevFabVisible,
      kevPersistentNotificationEnabled: kevPersistentNotificationEnabled ??
          this.kevPersistentNotificationEnabled,
      kevFloatingBubbleEnabled:
          kevFloatingBubbleEnabled ?? this.kevFloatingBubbleEnabled,
      notificationsEnabled: notificationsEnabled ?? this.notificationsEnabled,
      dailyReminderHour: dailyReminderHour ?? this.dailyReminderHour,
      dailyReminderMinute: dailyReminderMinute ?? this.dailyReminderMinute,
      notificationTone: notificationTone ?? this.notificationTone,
      biometricAppLockEnabled:
          biometricAppLockEnabled ?? this.biometricAppLockEnabled,
      biometricLockGraceMinutes:
          biometricLockGraceMinutes ?? this.biometricLockGraceMinutes,
      defaultLlmProvider: defaultLlmProvider ?? this.defaultLlmProvider,
      llmFallbackEnabled: llmFallbackEnabled ?? this.llmFallbackEnabled,
    );
  }
}

class AppSettingsNotifier extends Notifier<AppSettingsState> {
  static const String _kKevFabVisibleKey = 'life_os_setting_kev_fab_visible';
  static const String _kKevPersistentNotifKey =
      'life_os_setting_kev_persistent_notif_enabled';
  static const String _kKevFloatingBubbleKey =
      'life_os_setting_kev_floating_bubble_enabled';
  static const String _kNotificationsEnabledKey =
      'life_os_setting_notifications_enabled';
  static const String _kDailyReminderHourKey =
      'life_os_setting_daily_reminder_hour';
  static const String _kDailyReminderMinuteKey =
      'life_os_setting_daily_reminder_minute';
  static const String _kNotificationToneKey =
      'life_os_setting_notification_tone';
  static const String kBiometricAppLockEnabledKey =
      'life_os_setting_biometric_app_lock_enabled';
  static const String kBiometricLockGraceMinutesKey =
      'life_os_setting_biometric_lock_grace_minutes';
  static const String kKevDefaultLlmKey =
      'life_os_setting_kev_default_llm';
  static const String kKevLlmFallbackEnabledKey =
      'life_os_setting_kev_llm_fallback_enabled';

  StreamSubscription<bool>? _nativeBubbleSub;

  @override
  AppSettingsState build() {
    _loadFromPrefs();
    _nativeBubbleSub?.cancel();
    _nativeBubbleSub = AndroidSystemBridge
        .instance.onBubbleStateChangedFromNative
        .listen((enabled) {
      setKevFloatingBubbleEnabled(enabled, syncNative: false);
    });
    ref.onDispose(() {
      _nativeBubbleSub?.cancel();
    });
    return const AppSettingsState();
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state = state.copyWith(
        kevFabVisible: prefs.getBool(_kKevFabVisibleKey) ?? true,
        kevPersistentNotificationEnabled:
            prefs.getBool(_kKevPersistentNotifKey) ?? true,
        kevFloatingBubbleEnabled:
            prefs.getBool(_kKevFloatingBubbleKey) ?? false,
        notificationsEnabled: prefs.getBool(_kNotificationsEnabledKey) ?? true,
        dailyReminderHour: prefs.getInt(_kDailyReminderHourKey) ?? 9,
        dailyReminderMinute: prefs.getInt(_kDailyReminderMinuteKey) ?? 0,
        notificationTone: prefs.getString(_kNotificationToneKey) ?? 'default',
        biometricAppLockEnabled:
            prefs.getBool(kBiometricAppLockEnabledKey) ?? false,
        biometricLockGraceMinutes:
            prefs.getInt(kBiometricLockGraceMinutesKey) ?? 5,
        defaultLlmProvider: KevLlmProviderPreference.fromKey(
          prefs.getString(kKevDefaultLlmKey),
        ),
        llmFallbackEnabled: prefs.getBool(kKevLlmFallbackEnabledKey) ?? true,
      );
    } catch (_) {}
  }

  Future<void> setKevFabVisible(bool visible) async {
    state = state.copyWith(kevFabVisible: visible);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kKevFabVisibleKey, visible);
    } catch (_) {}
  }

  Future<void> setKevPersistentNotificationEnabled(bool enabled) async {
    state = state.copyWith(kevPersistentNotificationEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kKevPersistentNotifKey, enabled);
    } catch (_) {}
  }

  Future<void> setKevFloatingBubbleEnabled(
    bool enabled, {
    bool syncNative = true,
  }) async {
    state = state.copyWith(kevFloatingBubbleEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kKevFloatingBubbleKey, enabled);
    } catch (_) {}
    if (syncNative && enabled) {
      final canDraw = await AndroidSystemBridge.instance.canDrawOverlays();
      if (!canDraw) {
        await AndroidSystemBridge.instance.requestOverlayPermission();
      }
    }
  }

  Future<void> setNotificationsEnabled(bool enabled) async {
    state = state.copyWith(notificationsEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kNotificationsEnabledKey, enabled);
    } catch (_) {}
  }

  Future<void> setDailyReminderTime(int hour, int minute) async {
    state = state.copyWith(
      dailyReminderHour: hour,
      dailyReminderMinute: minute,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kDailyReminderHourKey, hour);
      await prefs.setInt(_kDailyReminderMinuteKey, minute);
    } catch (_) {}
  }

  Future<void> setNotificationTone(String tone) async {
    state = state.copyWith(notificationTone: tone);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kNotificationToneKey, tone);
    } catch (_) {}
  }

  Future<void> setBiometricAppLockEnabled(bool enabled) async {
    state = state.copyWith(biometricAppLockEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kBiometricAppLockEnabledKey, enabled);
    } catch (_) {}
  }

  Future<void> setBiometricLockGraceMinutes(int minutes) async {
    state = state.copyWith(biometricLockGraceMinutes: minutes);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kBiometricLockGraceMinutesKey, minutes);
    } catch (_) {}
  }

  Future<void> setDefaultLlmProvider(KevLlmProviderPreference provider) async {
    state = state.copyWith(defaultLlmProvider: provider);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kKevDefaultLlmKey, provider.key);
    } catch (_) {}
  }

  Future<void> setLlmFallbackEnabled(bool enabled) async {
    state = state.copyWith(llmFallbackEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kKevLlmFallbackEnabledKey, enabled);
    } catch (_) {}
  }
}

final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettingsState>(
  AppSettingsNotifier.new,
);
