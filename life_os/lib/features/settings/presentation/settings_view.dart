import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/biometric_auth_service.dart';
import '../../../core/backup/backup_service.dart';
import '../../../core/notifications/android_system_bridge.dart';
import '../../../core/notifications/notification_service.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/providers/crypto_providers.dart';
import '../../../core/providers/supabase_providers.dart';
import '../../ai/data/api_usage_tracker_service.dart';
import '../../ai/domain/api_usage_models.dart';
import '../../ai/presentation/ai_providers.dart';
import '../../ai/presentation/kev_command_bar_controller.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../calendar/presentation/calendar_provider.dart';
import '../../finance/presentation/finance_provider.dart';
import '../../hardware/presentation/esp32_remote_config_provider.dart';
import '../../notes/presentation/notes_provider.dart';
import '../../projects/presentation/projects_provider.dart';
import '../../shell/presentation/navigation_provider.dart';
import '../../tasks/presentation/tasks_provider.dart';
import 'settings_provider.dart';

class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key});

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  bool _showSavedKey = false;
  bool _encryptBackup = true;
  bool _isExporting = false;
  String? _lastBackupStatusMessage;
  final TextEditingController _customGraceCtrl =
      TextEditingController(text: '5');

  @override
  void dispose() {
    _customGraceCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleToggleShowSavedKey() async {
    if (_showSavedKey) {
      setState(() => _showSavedKey = false);
      return;
    }

    final bioEnrollment = ref.read(biometricEnrollmentProvider).value;
    if (bioEnrollment != null && bioEnrollment.isEnrolled) {
      final verified = await ref
          .read(biometricAuthServiceProvider)
          .verifyIdentityOnly(
            title: 'Revelar Clave Guardada',
            reason:
                'Verifica tu identidad con ${bioEnrollment.methodLabel} para mostrar tu Contraseña Maestra E2EE',
          );
      if (!mounted) return;
      if (verified) {
        setState(() => _showSavedKey = true);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Se requiere ${bioEnrollment.methodLabel} para revelar la clave guardada.',
            ),
            backgroundColor: const Color(0xFFEF4444),
            action: SnackBarAction(
              label: 'Usar Clave',
              textColor: Colors.white,
              onPressed: _showEmergencyRevealKeyDialog,
            ),
          ),
        );
      }
      return;
    }

    setState(() => _showSavedKey = true);
  }

  Future<void> _showEmergencyRevealKeyDialog() async {
    final ctrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'Confirmar Contraseña Maestra',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            labelText: 'Contraseña Maestra E2EE',
            labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
            filled: true,
            fillColor: const Color(0xFF0F172A),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () async {
              final ok = await ref
                  .read(authRepositoryProvider)
                  .verifyMasterPasswordEmergency(ctrl.text);
              if (ctx.mounted) Navigator.of(ctx).pop(ok);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0284C7),
              foregroundColor: Colors.white,
            ),
            child: const Text('Verificar'),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (confirmed == true && mounted) {
      setState(() => _showSavedKey = true);
    }
  }

  Future<void> _showEnrollBiometricsDialog({
    required String methodLabel,
    required String? userEmail,
    required bool hasCachedMaster,
  }) async {
    final accountPwdCtrl = TextEditingController();
    final masterPwdCtrl = TextEditingController();
    bool obscureAcc = true;
    bool obscureMaster = true;
    bool isSubmitting = false;
    String? dialogError;

    final enrolled = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            title: Row(
              children: [
                const Icon(Icons.fingerprint_rounded,
                    color: Color(0xFF38BDF8), size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Vincular $methodLabel',
                    style: const TextStyle(color: Colors.white, fontSize: 17),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Cuenta activa: ${userEmail ?? "Sesión actual"}\n\nConfirma tu contraseña de cuenta para enlazarla de forma cifrada (AES-256-GCM) con tu $methodLabel en este equipo.',
                      style: const TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('enroll_biometric_account_password_input'),
                      controller: accountPwdCtrl,
                      obscureText: obscureAcc,
                      autocorrect: false,
                      enableSuggestions: false,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'Contraseña de Cuenta',
                        labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscureAcc
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: const Color(0xFF64748B),
                          ),
                          onPressed: () =>
                              setModalState(() => obscureAcc = !obscureAcc),
                        ),
                      ),
                    ),
                    if (!hasCachedMaster) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: masterPwdCtrl,
                        obscureText: obscureMaster,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          labelText: 'Contraseña Maestra E2EE',
                          labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          suffixIcon: IconButton(
                            icon: Icon(
                              obscureMaster
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                              color: const Color(0xFF64748B),
                            ),
                            onPressed: () => setModalState(
                                () => obscureMaster = !obscureMaster),
                          ),
                        ),
                      ),
                    ],
                    if (dialogError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        dialogError!,
                        style: const TextStyle(
                          color: Color(0xFFF87171),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed:
                    isSubmitting ? null : () => Navigator.of(ctx).pop(false),
                child: const Text('Cancelar'),
              ),
              ElevatedButton.icon(
                key: const Key('confirm_enroll_biometrics_button'),
                onPressed: isSubmitting
                    ? null
                    : () async {
                        final accPwd = accountPwdCtrl.text;
                        if (accPwd.length < 6) {
                          setModalState(() {
                            dialogError =
                                'Ingresa tu contraseña de cuenta válida.';
                          });
                          return;
                        }
                        setModalState(() {
                          isSubmitting = true;
                          dialogError = null;
                        });
                        try {
                          await ref
                              .read(authRepositoryProvider)
                              .linkBiometricsForCurrentUser(
                                accountPassword: accPwd,
                                fallbackMasterPassword:
                                    masterPwdCtrl.text.trim(),
                              );
                          if (ctx.mounted) Navigator.of(ctx).pop(true);
                        } catch (e) {
                          setModalState(() {
                            isSubmitting = false;
                            dialogError = e.toString();
                          });
                        }
                      },
                icon: const Icon(Icons.fingerprint_rounded, size: 18),
                label: Text(
                    isSubmitting ? 'Verificando...' : 'Escanear y Vincular'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0284C7),
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          );
        },
      ),
    );

    accountPwdCtrl.dispose();
    masterPwdCtrl.dispose();

    if (enrolled == true && mounted) {
      await ref.read(biometricEnrollmentProvider.notifier).refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '✅ $methodLabel vinculado correctamente a tu cuenta.',
          ),
          backgroundColor: const Color(0xFF10B981),
        ),
      );
    }
  }

  Widget _buildKevAiModelsAndQuotaSection(AppSettingsState appSettings) {
    final avail = ref.watch(aiProviderAvailabilityProvider);
    final usage = ref.watch(apiUsageProvider);
    final esp32Cfg = ref.watch(esp32RemoteConfigProvider).publishedConfig;
    final quota = usage.groqFreeQuota;
    final isGroqDefault =
        appSettings.defaultLlmProvider == KevLlmProviderPreference.groq;

    final primaryModelName =
        isGroqDefault ? avail.groqModel : avail.geminiModel;
    final primaryProviderLabel = isGroqDefault
        ? 'Groq Cloud • Gratis'
        : 'Google Gemini • Pagado';
    final fallbackModelName =
        isGroqDefault ? avail.geminiModel : avail.groqModel;
    final fallbackProviderLabel = isGroqDefault
        ? 'Google Gemini • Pagado'
        : 'Groq Cloud • Gratis';

    final Color quotaBarColor = quota.usageFraction >= 0.85
        ? const Color(0xFFEF4444)
        : (quota.usageFraction >= 0.60
            ? const Color(0xFFF59E0B)
            : const Color(0xFF10B981));

    // Construir lista completa de contabilidad por modelo asegurando que aparezcan ambos modelos base
    final Map<String, ModelUsageSummary> breakdownMap = {
      avail.geminiModel: ModelUsageSummary(
        model: avail.geminiModel,
        providerLabel: 'Google Gemini',
        isFreeTier: false,
      ),
      avail.groqModel: ModelUsageSummary(
        model: avail.groqModel,
        providerLabel: 'Groq Cloud',
        isFreeTier: true,
      ),
    };
    for (final item in usage.modelBreakdown) {
      breakdownMap[item.model] = item;
    }
    final modelRows = breakdownMap.values.toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Selector de LLM predeterminado (Móvil + Windows)
        const Text(
          'Motor LLM predeterminado de Kev (App Móvil y Windows)',
          style: TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Elige qué proveedor procesa primero tus órdenes en la app.',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              key: const Key('llm_provider_chip_gemini'),
              label: Text('Google Gemini (${avail.geminiModel}) • Pagado'),
              selected: !isGroqDefault,
              selectedColor: const Color(0xFF0284C7),
              backgroundColor: const Color(0xFF0F172A),
              labelStyle: TextStyle(
                color: !isGroqDefault ? Colors.white : const Color(0xFF94A3B8),
                fontSize: 12,
                fontWeight:
                    !isGroqDefault ? FontWeight.w600 : FontWeight.normal,
              ),
              onSelected: (_) {
                ref
                    .read(appSettingsProvider.notifier)
                    .setDefaultLlmProvider(KevLlmProviderPreference.gemini);
              },
            ),
            ChoiceChip(
              key: const Key('llm_provider_chip_groq'),
              label: Text('Groq Cloud (${avail.groqModel}) • Gratis'),
              selected: isGroqDefault,
              selectedColor: const Color(0xFF059669),
              backgroundColor: const Color(0xFF0F172A),
              labelStyle: TextStyle(
                color: isGroqDefault ? Colors.white : const Color(0xFF94A3B8),
                fontSize: 12,
                fontWeight:
                    isGroqDefault ? FontWeight.w600 : FontWeight.normal,
              ),
              onSelected: (_) {
                ref
                    .read(appSettingsProvider.notifier)
                    .setDefaultLlmProvider(KevLlmProviderPreference.groq);
              },
            ),
          ],
        ),
        const SizedBox(height: 14),

        // 2. Switch de Fallback Automático Bidireccional (Groq <-> Gemini)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Fallback automático de IA (Groq ⇄ Gemini)',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isGroqDefault
                        ? 'Si Groq agota su límite gratuito (429) o falla, salta automáticamente a tu API pagada de Gemini (${avail.geminiModel}).'
                        : 'Si Gemini falla o alcanza límite, salta automáticamente a Groq (${avail.groqModel}, gratis).',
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
              key: const Key('kev_llm_fallback_switch'),
              value: appSettings.llmFallbackEnabled,
              activeTrackColor: const Color(0xFF6366F1),
              onChanged: (enabled) {
                ref
                    .read(appSettingsProvider.notifier)
                    .setLlmFallbackEnabled(enabled);
              },
            ),
          ],
        ),
        const SizedBox(height: 14),

        // 3. Barra visual de cuota gratuita de Groq + Contabilidad por modelo usado
        Container(
          key: const Key('groq_free_quota_bar_card'),
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.speed_rounded,
                        size: 16,
                        color: Color(0xFF34D399),
                      ),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Límite Diario Gratuito de Groq',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: quotaBarColor.withAlpha(140)),
                    ),
                    child: Text(
                      'Disponible: ${quota.remainingPercent}% (${quota.remainingRequestsToday}/${quota.dailyRequestLimit} req)',
                      key: const Key('groq_quota_remaining_badge'),
                      style: TextStyle(
                        color: quotaBarColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  key: const Key('groq_free_quota_progress_bar'),
                  value: quota.usageFraction,
                  minHeight: 8,
                  backgroundColor: const Color(0xFF1E293B),
                  valueColor: AlwaysStoppedAnimation<Color>(quotaBarColor),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Usado hoy: ${quota.usedRequestsToday}/${quota.dailyRequestLimit} peticiones • ${quota.usedTokensToday}/${quota.dailyTokenLimit} tokens'
                '${quota.syncedFromLiveHeaders ? " • Sincronizado con cabeceras de Groq" : ""}',
                style: const TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 11.5,
                ),
              ),
              const SizedBox(height: 12),
              const Divider(color: Color(0xFF1E293B), height: 1),
              const SizedBox(height: 10),
              const Text(
                'Contabilidad de API por Modelo Usado:',
                key: Key('per_model_accounting_section'),
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              for (final m in modelRows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            m.isFreeTier
                                ? Icons.bolt_rounded
                                : Icons.paid_outlined,
                            size: 14,
                            color: m.isFreeTier
                                ? const Color(0xFF34D399)
                                : const Color(0xFFFBBF24),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              m.model,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                        ],
                      ),
                      Text(
                        'Hoy: ${m.todayPosts} POSTs (${m.todayTokens} tok) • Total: ${m.totalPosts} • ${m.formattedTotalCents}',
                        style: TextStyle(
                          color: m.isFreeTier
                              ? const Color(0xFF34D399)
                              : const Color(0xFFFBBF24),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 4. Lista actual no editable (solo lectura) de todos los modelos activos en Life-OS
        Container(
          key: const Key('active_ai_models_readonly_list'),
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.memory_rounded,
                        size: 16,
                        color: Color(0xFF38BDF8),
                      ),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Modelos de IA en Uso (Software y ESP32)',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: const Text(
                      'Solo lectura',
                      style: TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                'APP SOFTWARE (WINDOWS Y ANDROID)',
                style: TextStyle(
                  color: Color(0xFF38BDF8),
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              _buildReadOnlyModelRow(
                role: 'Cerebro Kev (Principal)',
                model: primaryModelName,
                badge: primaryProviderLabel,
                badgeColor: const Color(0xFF38BDF8),
              ),
              _buildReadOnlyModelRow(
                role: 'Cerebro Kev (Fallback)',
                model: fallbackModelName,
                badge: appSettings.llmFallbackEnabled
                    ? 'Activo ($fallbackProviderLabel)'
                    : 'Desactivado',
                badgeColor: appSettings.llmFallbackEnabled
                    ? const Color(0xFF34D399)
                    : const Color(0xFF64748B),
              ),
              const SizedBox(height: 8),
              const Divider(color: Color(0xFF1E293B), height: 1),
              const SizedBox(height: 8),
              const Text(
                'SATÉLITE HARDWARE (ESP32 — CAMINO A)',
                style: TextStyle(
                  color: Color(0xFF818CF8),
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              _buildReadOnlyModelRow(
                role: 'Voz a Texto (STT)',
                model: 'whisper-large-v3-turbo',
                badge: 'Groq Cloud • Gratis',
                badgeColor: const Color(0xFF34D399),
              ),
              _buildReadOnlyModelRow(
                role: 'Cerebro Kev (Principal)',
                model: esp32Cfg.primaryModelName,
                badge: esp32Cfg.isGroqPrimary
                    ? 'Groq Cloud • Gratis'
                    : 'Google Gemini • Pagado',
                badgeColor: esp32Cfg.isGroqPrimary
                    ? const Color(0xFF34D399)
                    : const Color(0xFF38BDF8),
              ),
              _buildReadOnlyModelRow(
                role: 'Cerebro Kev (Fallback)',
                model: esp32Cfg.fallbackModelName,
                badge: esp32Cfg.llmFallbackEnabled
                    ? (esp32Cfg.isGroqPrimary
                        ? 'Activo (Google Gemini)'
                        : 'Activo (Groq Cloud)')
                    : 'Desactivado',
                badgeColor: esp32Cfg.llmFallbackEnabled
                    ? const Color(0xFF38BDF8)
                    : const Color(0xFF64748B),
              ),
              _buildReadOnlyModelRow(
                role: 'Confirmación Voz (TTS)',
                model: esp32Cfg.ttsEnabled
                    ? 'gemini-2.5-flash-preview-tts (${esp32Cfg.ttsVoice})'
                    : 'Desactivado (Solo tonos)',
                badge: esp32Cfg.ttsEnabled
                    ? 'Google Gemini • 24 kHz'
                    : 'Tonos + OLED',
                badgeColor: esp32Cfg.ttsEnabled
                    ? const Color(0xFFFBBF24)
                    : const Color(0xFF94A3B8),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  key: const Key('open_esp32_remote_config_from_settings_btn'),
                  onPressed: () {
                    ref
                        .read(activeSectionProvider.notifier)
                        .select(NavSection.satellite);
                  },
                  icon: const Icon(Icons.developer_board_rounded, size: 15),
                  label: const Text('Abrir Control Remoto ESP32'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF818CF8),
                    side: const BorderSide(color: Color(0xFF334155)),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReadOnlyModelRow({
    required String role,
    required String model,
    required String badge,
    required Color badgeColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 3,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '$role:',
            style: const TextStyle(
              color: Color(0xFFCBD5E1),
              fontSize: 12,
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                model,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _copyToClipboard(String label, String value) {
    Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label copiada al portapapeles'),
        backgroundColor: const Color(0xFF0284C7),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _handleExportBackup() async {
    final vault = ref.read(keyVaultServiceProvider);
    if (!vault.isUnlocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Desbloquea primero la bóveda para exportar tus datos.'),
          backgroundColor: Color(0xFFEF4444),
        ),
      );
      return;
    }

    setState(() => _isExporting = true);
    try {
      final backupService = ref.read(backupServiceProvider);
      final bundle = ref.read(currentAccountBackupBundleProvider);
      final jsonContent = await backupService.exportBackupToJson(
        bundle: bundle,
        encrypt: _encryptBackup,
        customPassword: vault.activeMasterPassword,
      );

      await Clipboard.setData(ClipboardData(text: jsonContent));
      String savedPath = 'Portapapeles';
      try {
        final file = await backupService.saveBackupToFile(jsonContent);
        savedPath = file.path;
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _lastBackupStatusMessage =
            'Respaldo exportado (${bundle.totalRecords} registros, ${_encryptBackup ? "Cifrado AES-256-GCM" : "JSON en claro"}). Guardado en: $savedPath y copiado al portapapeles.';
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Respaldo generado (${bundle.totalRecords} registros) y copiado al portapapeles.',
          ),
          backgroundColor: const Color(0xFF059669),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isExporting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al exportar respaldo: $e'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
    }
  }

  void _showImportBackupDialog() {
    final jsonController = TextEditingController();
    final passwordController = TextEditingController();
    final filePathController = TextEditingController();
    String? dialogError;
    bool isImporting = false;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> runImport() async {
              setDialogState(() {
                dialogError = null;
                isImporting = true;
              });

              try {
                String rawJson = jsonController.text.trim();
                final pathText = filePathController.text.trim();
                if (rawJson.isEmpty && pathText.isNotEmpty) {
                  final file = File(pathText);
                  if (!await file.exists()) {
                    throw const FormatException(
                      'No se encontró ningún archivo en la ruta indicada.',
                    );
                  }
                  rawJson = await file.readAsString();
                }

                if (rawJson.isEmpty) {
                  throw const FormatException(
                    'Pega el contenido JSON del respaldo o indica la ruta del archivo.',
                  );
                }

                final backupService = ref.read(backupServiceProvider);
                final parsedBundle = await backupService.validateAndParseBackup(
                  rawJson: rawJson,
                  customPassword: passwordController.text.trim().isNotEmpty
                      ? passwordController.text.trim()
                      : null,
                );

                final existingBundle =
                    ref.read(currentAccountBackupBundleProvider);
                final summary = await backupService.importBackupToSupabase(
                  incoming: parsedBundle,
                  existingInMemory: existingBundle,
                );

                // Refrescar proveedores para reflejar datos importados
                ref.invalidate(projectListProvider);
                ref.invalidate(taskListProvider);
                ref.invalidate(noteListProvider);
                ref.invalidate(calendarEventListProvider);
                ref.invalidate(financeTransactionListProvider);
                ref.invalidate(dailyBriefingProvider);

                if (!ctx.mounted) return;
                Navigator.of(ctx).pop();

                if (!mounted) return;
                setState(() {
                  _lastBackupStatusMessage =
                      'Importación exitosa: ${summary.totalProcessed} registros procesados (${summary.updatedExistingCount} actualizados sin duplicar).';
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Respaldo importado con éxito (${summary.totalProcessed} registros verificados).',
                    ),
                    backgroundColor: const Color(0xFF059669),
                  ),
                );
              } catch (e) {
                setDialogState(() {
                  isImporting = false;
                  dialogError = e.toString();
                });
              }
            }

            return Dialog(
              backgroundColor: const Color(0xFF1E293B),
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFF334155)),
              ),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 520, maxHeight: 620),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Expanded(
                            child: Text(
                              'Importar Respaldo Verificado',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                size: 18, color: Color(0xFF94A3B8)),
                            onPressed: () => Navigator.of(ctx).pop(),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Se verificará la firma SHA-256 y autenticidad AES-256-GCM antes de fusionar por UUID (sin duplicar registros existentes).',
                        style:
                            TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                      ),
                      const SizedBox(height: 14),
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextField(
                                key: const Key('import_backup_filepath_field'),
                                controller: filePathController,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12),
                                decoration: InputDecoration(
                                  labelText:
                                      'Ruta de archivo local (.lifeos.json) — Opcional',
                                  labelStyle: const TextStyle(
                                      color: Color(0xFF94A3B8), fontSize: 12),
                                  filled: true,
                                  fillColor: const Color(0xFF0F172A),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: const BorderSide(
                                        color: Color(0xFF334155)),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                key: const Key('import_backup_json_field'),
                                controller: jsonController,
                                maxLines: 5,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                ),
                                decoration: InputDecoration(
                                  labelText:
                                      'O pega aquí el contenido JSON del respaldo',
                                  labelStyle: const TextStyle(
                                      color: Color(0xFF94A3B8), fontSize: 12),
                                  filled: true,
                                  fillColor: const Color(0xFF0F172A),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: const BorderSide(
                                        color: Color(0xFF334155)),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                key: const Key('import_backup_password_field'),
                                controller: passwordController,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12),
                                decoration: InputDecoration(
                                  labelText:
                                      'Contraseña del respaldo (si proviene de otra cuenta)',
                                  labelStyle: const TextStyle(
                                      color: Color(0xFF94A3B8), fontSize: 12),
                                  filled: true,
                                  fillColor: const Color(0xFF0F172A),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: const BorderSide(
                                        color: Color(0xFF334155)),
                                  ),
                                ),
                              ),
                              if (dialogError != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  dialogError!,
                                  style: const TextStyle(
                                    color: Color(0xFFEF4444),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          TextButton(
                            onPressed: isImporting
                                ? null
                                : () => Navigator.of(ctx).pop(),
                            child: const Text('Cancelar'),
                          ),
                          ElevatedButton.icon(
                            key: const Key('confirm_import_backup_button'),
                            onPressed: isImporting ? null : runImport,
                            icon: const Icon(Icons.download_done_rounded,
                                size: 16),
                            label: const Text('Validar e Importar'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0284C7),
                              foregroundColor: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(keyVaultServiceProvider);
    final authRepo = ref.watch(authRepositoryProvider);
    final appSettings = ref.watch(appSettingsProvider);
    final bioEnrollmentAsync = ref.watch(biometricEnrollmentProvider);
    final bioEnrollment = bioEnrollmentAsync.value;
    final bioMethodLabel = bioEnrollment?.methodLabel ??
        ref.watch(biometricAuthServiceProvider).platformMethodLabel;
    final currentBundle = ref.watch(currentAccountBackupBundleProvider);
    final notifService = ref.watch(notificationCoordinatorProvider);
    final user = authRepo.currentUser;
    final masterPassword = vault.activeMasterPassword;
    final derivedKeyBase64 = vault.activeDerivedKeyBase64;

    return SingleChildScrollView(
      child: Container(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Ajustes del Sistema',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Configuración de seguridad, asistente Kev, respaldos y sesión',
              style: TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 24),

            // ── 1. BÓVEDA CRIPTOGRÁFICA Y SESIÓN ──
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Bóveda Criptográfica Local (Zero-Knowledge)',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'El cifrado se realiza con AES-256-GCM. Tu clave maestra nunca sale de este dispositivo.',
                    style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: vault.isUnlocked
                              ? const Color(0xFF065F46)
                              : const Color(0xFF7F1D1D),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          vault.isUnlocked
                              ? 'ESTADO: DESBLOQUEADA'
                              : 'ESTADO: BLOQUEADA',
                          style: TextStyle(
                            color: vault.isUnlocked
                                ? const Color(0xFF34D399)
                                : const Color(0xFFF87171),
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Text(
                        'Cuenta: ${user?.email ?? "Desconocido"}',
                        style: const TextStyle(
                            color: Color(0xFF64748B), fontSize: 13),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),

                  // Switch de persistencia segura de sesión (B2)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Mantener sesión y bóveda iniciadas',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Custodia la clave derivada cifrada en el almacén seguro del sistema para no pedirla al reabrir la app.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('persist_session_switch'),
                        value: vault.persistSessionEnabled,
                        activeTrackColor: const Color(0xFF0284C7),
                        onChanged: (enabled) async {
                          await vault.setPersistSessionEnabled(
                            enabled,
                            userEmail: user?.email,
                          );
                          setState(() {});
                        },
                      ),
                    ],
                  ),

                  if (vault.isUnlocked) ...[
                    const SizedBox(height: 16),
                    const Divider(color: Color(0xFF334155), height: 1),
                    const SizedBox(height: 14),

                    // Sección para visualizar la clave guardada (solo para el usuario)
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.vpn_key_outlined,
                              size: 16,
                              color: Color(0xFF38BDF8),
                            ),
                            SizedBox(width: 8),
                            Text(
                              'Clave Criptográfica Guardada',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        OutlinedButton.icon(
                          key: const Key('toggle_show_saved_key_button'),
                          onPressed: _handleToggleShowSavedKey,
                          icon: Icon(
                            _showSavedKey
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 16,
                          ),
                          label: Text(
                            _showSavedKey
                                ? 'Ocultar Clave'
                                : 'Mostrar Clave Guardada',
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF38BDF8),
                            side: const BorderSide(color: Color(0xFF334155)),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            textStyle: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: _showSavedKey
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (masterPassword != null &&
                                    masterPassword.isNotEmpty) ...[
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text(
                                        'Contraseña Maestra E2EE:',
                                        style: TextStyle(
                                          color: Color(0xFF94A3B8),
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Copiar Contraseña Maestra',
                                        icon: const Icon(
                                          Icons.copy_rounded,
                                          size: 15,
                                          color: Color(0xFF38BDF8),
                                        ),
                                        visualDensity: VisualDensity.compact,
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        onPressed: () => _copyToClipboard(
                                          'Contraseña Maestra',
                                          masterPassword,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  SelectableText(
                                    masterPassword,
                                    key: const Key('revealed_master_password'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text(
                                      'Clave Derivada AES-256 (Keystore Base64):',
                                      style: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (derivedKeyBase64 != null &&
                                        derivedKeyBase64.isNotEmpty)
                                      IconButton(
                                        tooltip: 'Copiar Clave Derivada',
                                        icon: const Icon(
                                          Icons.copy_rounded,
                                          size: 15,
                                          color: Color(0xFF38BDF8),
                                        ),
                                        visualDensity: VisualDensity.compact,
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        onPressed: () => _copyToClipboard(
                                          'Clave Derivada AES-256',
                                          derivedKeyBase64,
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                SelectableText(
                                  derivedKeyBase64 ??
                                      'Clave activa en memoria segura',
                                  key: const Key('revealed_derived_key'),
                                  style: const TextStyle(
                                    color: Color(0xFF38BDF8),
                                    fontSize: 12,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ],
                            )
                          : const Text(
                              '••••••••••••••••••••••••••••••••  (Protegida — Pulsa "Mostrar Clave Guardada" para inspeccionarla)',
                              style: TextStyle(
                                color: Color(0xFF64748B),
                                fontSize: 12,
                              ),
                            ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ── 1.5 ACCESO BIOMÉTRICO (HUELLA DIGITAL ANDROID & WINDOWS HELLO) ──
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fingerprint_rounded,
                              size: 20, color: Color(0xFF38BDF8)),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Acceso Biométrico (Huella / Windows Hello)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: (bioEnrollment?.isEnrolled ?? false)
                              ? const Color(0xFF065F46)
                              : const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: (bioEnrollment?.isEnrolled ?? false)
                                ? const Color(0xFF10B981)
                                : const Color(0xFF334155),
                          ),
                        ),
                        child: Text(
                          (bioEnrollment?.isEnrolled ?? false)
                              ? 'VINCULADO: ${bioEnrollment!.enrolledEmail}'
                              : ((bioEnrollment?.isHardwareAvailable ?? false)
                                  ? 'DISPONIBLE ($bioMethodLabel)'
                                  : 'SIN VINCULAR'),
                          style: TextStyle(
                            color: (bioEnrollment?.isEnrolled ?? false)
                                ? const Color(0xFF34D399)
                                : const Color(0xFF94A3B8),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Enlaza tu $bioMethodLabel con tu cuenta y bóveda E2EE para iniciar sesión con un toque cuando cierres sesión, y protege la lectura de tu clave guardada.',
                    style:
                        const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (!(bioEnrollment?.isEnrolled ?? false))
                        ElevatedButton.icon(
                          key: const Key('enroll_biometrics_button'),
                          onPressed: !vault.isUnlocked
                              ? null
                              : () => _showEnrollBiometricsDialog(
                                    methodLabel: bioMethodLabel,
                                    userEmail: user?.email,
                                    hasCachedMaster: masterPassword != null &&
                                        masterPassword.isNotEmpty,
                                  ),
                          icon: const Icon(Icons.fingerprint_rounded, size: 18),
                          label: Text('Vincular $bioMethodLabel a esta cuenta'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
                            foregroundColor: Colors.white,
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        )
                      else ...[
                        OutlinedButton.icon(
                          key: const Key('unlink_biometrics_button'),
                          onPressed: () async {
                            await ref
                                .read(biometricEnrollmentProvider.notifier)
                                .unlink();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Se desvinculó $bioMethodLabel de este equipo.',
                                ),
                                backgroundColor: const Color(0xFF475569),
                              ),
                            );
                          },
                          icon: const Icon(Icons.link_off_rounded, size: 16),
                          label: Text('Desvincular $bioMethodLabel'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFF87171),
                            side: const BorderSide(color: Color(0xFF7F1D1D)),
                            textStyle: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),

                  // Switch opcional: Pedir Huella / Windows Hello al abrir la app
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Pedir $bioMethodLabel al abrir o volver a la app',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            const Text(
                              'Oculta tus pantallas privadas tras estar fuera de la app (por defecto 5 min) sin apagar alarmas ni Kev rápido.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('biometric_app_lock_switch'),
                        value: appSettings.biometricAppLockEnabled,
                        activeTrackColor: const Color(0xFF0284C7),
                        onChanged: (enabled) async {
                          if (enabled && !(bioEnrollment?.isEnrolled ?? false)) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Primero vincula tu $bioMethodLabel con el botón superior.',
                                ),
                                backgroundColor: const Color(0xFFF59E0B),
                              ),
                            );
                            return;
                          }
                          await ref
                              .read(appSettingsProvider.notifier)
                              .setBiometricAppLockEnabled(enabled);
                        },
                      ),
                    ],
                  ),

                  if (appSettings.biometricAppLockEnabled) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Tiempo de gracia antes de bloquear (${appSettings.formattedGracePeriod}):',
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in const [
                          (0, 'Inmediato'),
                          (1, '1 min'),
                          (5, '5 min'),
                          (15, '15 min'),
                          (-1, 'Solo al iniciar app'),
                        ])
                          ChoiceChip(
                            key: Key('biometric_grace_chip_${preset.$1}'),
                            label: Text(preset.$2),
                            selected: appSettings.biometricLockGraceMinutes ==
                                preset.$1,
                            selectedColor: const Color(0xFF0284C7),
                            backgroundColor: const Color(0xFF0F172A),
                            labelStyle: TextStyle(
                              color: appSettings.biometricLockGraceMinutes ==
                                      preset.$1
                                  ? Colors.white
                                  : const Color(0xFF94A3B8),
                              fontSize: 12,
                            ),
                            onSelected: (_) {
                              if (preset.$1 > 0) {
                                _customGraceCtrl.text = preset.$1.toString();
                              }
                              ref
                                  .read(appSettingsProvider.notifier)
                                  .setBiometricLockGraceMinutes(preset.$1);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          'Minutos personalizados:',
                          style:
                              TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                        ),
                        SizedBox(
                          width: 76,
                          child: TextField(
                            key: const Key('biometric_custom_grace_input'),
                            controller: _customGraceCtrl,
                            keyboardType: TextInputType.number,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            onChanged: (val) {
                              final mins = int.tryParse(val.trim());
                              if (mins != null && mins >= 0) {
                                ref
                                    .read(appSettingsProvider.notifier)
                                    .setBiometricLockGraceMinutes(mins);
                              }
                            },
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('lock_app_now_button'),
                          onPressed: () {
                            ref.read(appLockProvider.notifier).lockNow();
                          },
                          icon: const Icon(Icons.lock_outline, size: 15),
                          label: const Text('Bloquear Ahora'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF38BDF8),
                            side: const BorderSide(color: Color(0xFF334155)),
                            textStyle: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ── 2. CONFIGURACIÓN DEL ASISTENTE KEV IA (F1 Parte 1 & A1) ──
            Container(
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
                      Icon(Icons.auto_awesome,
                          size: 18, color: Color(0xFF818CF8)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Asistente Inteligente Kev',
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Botón flotante de Kev siempre disponible (24/7)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Mantiene visible el botón rápido de Kev en las vistas móviles.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('kev_fab_visible_switch'),
                        value: appSettings.kevFabVisible,
                        activeTrackColor: const Color(0xFF6366F1),
                        onChanged: (val) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .setKevFabVisible(val);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),

                  // Switch: Notificación Permanente de Kev en el Sistema (Android)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Notificación permanente de Kev en el sistema',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Mantiene a Kev en el panel de notificaciones de Android con botones para hablar por micrófono, escribir desde la notificación o activar el botón flotante.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('kev_persistent_notif_switch'),
                        value: appSettings.kevPersistentNotificationEnabled,
                        activeTrackColor: const Color(0xFF6366F1),
                        onChanged: (val) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .setKevPersistentNotificationEnabled(val);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),

                  // Switch: Botón Flotante de Kev sobre otras apps (Android Overlay / Windows Always-on-Top)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Modo Flotante de Kev sobre otras apps (Android y Windows)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'En Android muestra la burbuja lateral estilo grabadora; en Windows transforma la app en una Mini-Barra Always-on-Top siempre visible sobre otros programas.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('kev_floating_bubble_switch'),
                        value: appSettings.kevFloatingBubbleEnabled,
                        activeTrackColor: const Color(0xFF6366F1),
                        onChanged: (val) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .setKevFloatingBubbleEnabled(val);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('grant_overlay_permission_button'),
                    onPressed: () async {
                      await AndroidSystemBridge.instance
                          .requestOverlayPermission();
                    },
                    icon: const Icon(Icons.layers_outlined, size: 16),
                    label: const Text(
                        'Configurar Permiso "Mostrar sobre otras apps"'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF38BDF8),
                      side: const BorderSide(color: Color(0xFF334155)),
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'Volver a mostrar la guía de sugerencias al abrir Kev',
                        style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 13),
                      ),
                      OutlinedButton.icon(
                        key: const Key('reset_kev_onboarding_button'),
                        onPressed: () async {
                          await ref
                              .read(kevCommandBarProvider.notifier)
                              .resetOnboarding();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Guía de sugerencias de Kev restablecida.',
                              ),
                              backgroundColor: Color(0xFF6366F1),
                            ),
                          );
                        },
                        icon: const Icon(Icons.restore_rounded, size: 16),
                        label: const Text('Restablecer Sugerencias'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF818CF8),
                          side: const BorderSide(color: Color(0xFF334155)),
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 16),

                  // ── Subsección: Motor LLM Predeterminado, Fallback, Barra de Cuota Groq y Catálogo ──
                  _buildKevAiModelsAndQuotaSection(appSettings),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ── 3. NOTIFICACIONES Y RECORDATORIOS (E1 + F1 Parte 2) ──
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.notifications_active_outlined,
                              size: 18, color: Color(0xFF38BDF8)),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Notificaciones y Recordatorios Locales',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF334155)),
                        ),
                        child: Text(
                          '${notifService.scheduledReminders.length} recordatorios programados',
                          style: const TextStyle(
                            color: Color(0xFF38BDF8),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Activar notificaciones de tareas y eventos',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Programa alertas locales sin exponer tus títulos cifrados a servidores externos.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('notifications_enabled_switch'),
                        value: appSettings.notificationsEnabled,
                        activeTrackColor: const Color(0xFF0284C7),
                        onChanged: (enabled) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .setNotificationsEnabled(enabled);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(color: Color(0xFF334155), height: 1),
                  const SizedBox(height: 12),

                  // Hora del recordatorio / resumen diario
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Horario de aviso y resumen diario de tareas',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Hora a la que recibirás el recordatorio matutino de tus pendientes.',
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      OutlinedButton.icon(
                        key: const Key('daily_reminder_time_button'),
                        onPressed: !appSettings.notificationsEnabled
                            ? null
                            : () async {
                                final picked = await showTimePicker(
                                  context: context,
                                  initialTime: TimeOfDay(
                                    hour: appSettings.dailyReminderHour,
                                    minute: appSettings.dailyReminderMinute,
                                  ),
                                );
                                if (picked != null) {
                                  await ref
                                      .read(appSettingsProvider.notifier)
                                      .setDailyReminderTime(
                                        picked.hour,
                                        picked.minute,
                                      );
                                }
                              },
                        icon: const Icon(Icons.access_time_rounded, size: 16),
                        label: Text(appSettings.formattedReminderTime),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF38BDF8),
                          side: const BorderSide(color: Color(0xFF334155)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Selección de tono de notificación
                  const Text(
                    'Tono de notificación:',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final entry in const [
                        ('default', 'Estándar'),
                        ('chime', 'Campana Suave'),
                        ('urgent', 'Alerta Prioritaria'),
                        ('silent', 'Silencioso'),
                      ])
                        ChoiceChip(
                          key: Key('tone_chip_${entry.$1}'),
                          label: Text(entry.$2),
                          selected: appSettings.notificationTone == entry.$1,
                          selectedColor: const Color(0xFF0284C7),
                          backgroundColor: const Color(0xFF0F172A),
                          labelStyle: TextStyle(
                            color: appSettings.notificationTone == entry.$1
                                ? Colors.white
                                : const Color(0xFF94A3B8),
                            fontSize: 12,
                          ),
                          onSelected: !appSettings.notificationsEnabled
                              ? null
                              : (_) {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setNotificationTone(entry.$1);
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    key: const Key('test_notification_button'),
                    onPressed: !appSettings.notificationsEnabled
                        ? null
                        : () {
                            final triggered =
                                notifService.triggerTestNotification();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                    '${triggered.title}: ${triggered.body}'),
                                backgroundColor: const Color(0xFF0284C7),
                              ),
                            );
                          },
                    icon: const Icon(Icons.notifications_none_rounded, size: 16),
                    label: const Text('Probar Notificación Ahora'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF38BDF8),
                      side: const BorderSide(color: Color(0xFF334155)),
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ── 4. RESPALDO, EXPORTACIÓN E IMPORTACIÓN DE DATOS (G1) ──
            Container(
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
                      Icon(Icons.cloud_download_outlined,
                          size: 18, color: Color(0xFF38BDF8)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Respaldo y Soberanía de Datos',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Descarga o restaura tus datos con verificación de integridad SHA-256. Registros actuales en sesión: ${currentBundle.totalRecords} (${currentBundle.projects.length} proyectos, ${currentBundle.tasks.length} tareas, ${currentBundle.notes.length} notas, ${currentBundle.calendarEvents.length} eventos, ${currentBundle.financeTransactions.length} finanzas).',
                    style:
                        const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cifrar archivo de respaldo con AES-256-GCM (Recomendado)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Protege el archivo con tu contraseña maestra para que nadie pueda leerlo fuera de Life-OS.',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        key: const Key('encrypt_backup_switch'),
                        value: _encryptBackup,
                        activeTrackColor: const Color(0xFF059669),
                        onChanged: (val) =>
                            setState(() => _encryptBackup = val),
                      ),
                    ],
                  ),
                  if (!_encryptBackup) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0x22F59E0B),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0x66F59E0B)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.warning_amber_rounded,
                              size: 16, color: Color(0xFFFBBF24)),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Advertencia: Al desactivar el cifrado, el archivo JSON contendrá tu información personal en texto legible.',
                              style: TextStyle(
                                  color: Color(0xFFFBBF24), fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      ElevatedButton.icon(
                        key: const Key('export_backup_button'),
                        onPressed: _isExporting ? null : _handleExportBackup,
                        icon: const Icon(Icons.upload_file_rounded, size: 17),
                        label: Text(
                          _isExporting
                              ? 'Exportando...'
                              : 'Exportar Respaldo de Cuenta',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0284C7),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('open_import_backup_dialog_button'),
                        onPressed: _showImportBackupDialog,
                        icon: const Icon(Icons.restore_page_outlined, size: 17),
                        label: const Text('Importar Respaldo'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF38BDF8),
                          side: const BorderSide(color: Color(0xFF334155)),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                        ),
                      ),
                    ],
                  ),
                  if (_lastBackupStatusMessage != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _lastBackupStatusMessage!,
                      key: const Key('backup_status_message'),
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ── 5. BASE DE DATOS LOCAL (.DB) Y SINCRONIZACIÓN OFFLINE-FIRST ──
            Builder(
              builder: (context) {
                final syncStatus = ref.watch(offlineSyncStatusProvider);
                final pending = syncStatus.pendingChangesCount;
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
                      Row(
                        children: [
                          Icon(
                            syncStatus.isOnline
                                ? Icons.storage_rounded
                                : Icons.cloud_off_rounded,
                            size: 18,
                            color: syncStatus.isOnline
                                ? const Color(0xFF34D399)
                                : const Color(0xFFF59E0B),
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Base de Datos Local (.db) y Modo Offline',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Persistencia híbrida Offline-First: todos tus proyectos, tareas, notas, eventos y finanzas se guardan cifrados con AES-256-GCM en archivos .db locales y se sincronizan automáticamente con Supabase. Si editas una misma nota sin internet en dos dispositivos, Life-OS conserva ambas creando una "(Copia en conflicto)".',
                        style: TextStyle(
                          color: Color(0xFF94A3B8),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8),
                              border:
                                  Border.all(color: const Color(0xFF334155)),
                            ),
                            child: Text(
                              syncStatus.isSyncing
                                  ? '🔄 Sincronizando con Supabase...'
                                  : (syncStatus.isOnline
                                      ? '🟢 Conectado • Cola local: $pending pendiente(s)'
                                      : '🟠 Modo Offline • Cola local: $pending pendiente(s)'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            key: const Key('manual_offline_sync_button'),
                            onPressed: syncStatus.isSyncing
                                ? null
                                : () async {
                                    final net =
                                        ref.read(networkStatusServiceProvider);
                                    final engine =
                                        ref.read(offlineSyncEngineProvider);
                                    final client =
                                        ref.read(supabaseClientProvider);
                                    final uid =
                                        client?.auth.currentUser?.id ??
                                            vault.activeUserId;
                                    await net.checkConnectivityNow();
                                    if (uid != null && uid.isNotEmpty) {
                                      await engine.syncAll(uid);
                                    }
                                  },
                            icon: const Icon(Icons.sync_rounded, size: 16),
                            label: const Text('Sincronizar Ahora'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF38BDF8),
                              side: const BorderSide(color: Color(0xFF334155)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 20),

            ElevatedButton.icon(
              onPressed: () {
                ref.read(authControllerProvider.notifier).signOut();
              },
              icon: const Icon(Icons.lock_outline, size: 18),
              label: const Text('Bloquear Bóveda y Cerrar Sesión'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
