import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/api_usage_tracker_service.dart';
import '../../domain/api_usage_models.dart';
import '../ai_providers.dart';

/// Bloque numérico compacto de "Gasto de la API:" integrado dentro de [DailyBriefingCard],
/// justo debajo del cuadro de resumen narrativo del día.
///
/// Prioriza la visualización exacta en centavos (`¢`) actualizada en vivo tras cada `POST`
/// y unificada entre celular Android y laptop Windows, sin gráficas innecesarias.
class ApiUsageInlineSection extends ConsumerWidget {
  const ApiUsageInlineSection({super.key});

  String _extractModelLabel(String providerName, String? lastModel) {
    if (lastModel != null && lastModel.trim().isNotEmpty) {
      return lastModel.trim();
    }
    final start = providerName.indexOf('(');
    final end = providerName.indexOf(')');
    if (start != -1 && end > start + 1) {
      return providerName.substring(start + 1, end).trim();
    }
    return providerName;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = ref.watch(apiUsageProvider);
    final providerName = ref.watch(activeLlmProviderNameProvider);
    final modelLabel = _extractModelLabel(providerName, usage.lastPostModel);

    return Container(
      key: const Key('api_usage_inline_section'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Fila Principal: "Gasto de la API: X.XX ¢ ($0.XXXX USD)" + Botón Calibrar
          Wrap(
            spacing: 10,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Icon(
                    Icons.toll_rounded,
                    size: 17,
                    color: Color(0xFFFBBF24),
                  ),
                  const Text(
                    'Gasto de la API:',
                    style: TextStyle(
                      color: Color(0xFFE2E8F0),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    usage.formattedTotalCents,
                    key: const Key('api_usage_total_cents_text'),
                    style: const TextStyle(
                      color: Color(0xFFFBBF24),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                  Text(
                    '(${usage.formattedTotalUsd})',
                    style: const TextStyle(
                      color: Color(0xFF94A3B8),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              InkWell(
                key: const Key('open_api_calibration_button'),
                borderRadius: BorderRadius.circular(6),
                onTap: () => _showCalibrationDialog(
                  context,
                  ref,
                  usage: usage,
                  modelLabel: modelLabel,
                ),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFF334155)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 13,
                        color: Color(0xFF94A3B8),
                      ),
                      SizedBox(width: 4),
                      Text(
                        'Calibrar',
                        style: TextStyle(
                          color: Color(0xFFCBD5E1),
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 8),

          // 2. Desglose compacto sin gráficas: Hoy • Este mes • Modelo • Sincronización
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Hoy: ${usage.formattedTodayCents} (${usage.todayPosts} POSTs)',
                style: const TextStyle(
                  color: Color(0xFF38BDF8),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                'Mes: ${usage.formattedMonthCents} (${usage.monthPosts} POSTs)',
                style: const TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 12,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  modelLabel,
                  style: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              if (usage.isCloudSynced || usage.syncedDevicesCount > 1)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.sync_rounded,
                      size: 12,
                      color: Color(0xFF34D399),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      usage.syncedDevicesCount > 1
                          ? 'Celular + PC (${usage.syncedDevicesCount})'
                          : 'Sincronizado',
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
            ],
          ),

          // 3. Delta en vivo del último POST
          if (usage.formattedLastPostCents != null) ...[
            const SizedBox(height: 6),
            Text(
              '⚡ Último POST: ${usage.formattedLastPostCents}  (${usage.lastPostPromptTokens ?? 0} in / ${usage.lastPostCompletionTokens ?? 0} out tokens)',
              style: const TextStyle(
                color: Color(0xFF4ADE80),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],

          // 4. Mini-barra de cuota gratuita diaria de Groq si se ha usado Groq hoy o es el activo
          if (usage.groqFreeQuota.usedRequestsToday > 0 ||
              providerName.toLowerCase().contains('groq')) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final q = usage.groqFreeQuota;
                final barColor = q.usageFraction >= 0.85
                    ? const Color(0xFFEF4444)
                    : (q.usageFraction >= 0.60
                        ? const Color(0xFFF59E0B)
                        : const Color(0xFF10B981));
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Text(
                          'Cuota gratuita Groq hoy: ${q.usedRequestsToday}/${q.dailyRequestLimit} req (queda ${q.remainingPercent}%)',
                          style: const TextStyle(
                            color: Color(0xFFCBD5E1),
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: q.usageFraction,
                        minHeight: 5,
                        backgroundColor: const Color(0xFF1E293B),
                        valueColor: AlwaysStoppedAnimation<Color>(barColor),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showCalibrationDialog(
    BuildContext context,
    WidgetRef ref, {
    required ApiUsageSnapshot usage,
    required String modelLabel,
  }) async {
    final defaultRate = ModelPricingCatalog.forModel(modelLabel);
    final currentBaseCents =
        ApiUsageUnits.nanoToCents(usage.calibrationBaseNanoUsd);

    final baseCentsCtrl = TextEditingController(
      text: currentBaseCents == 0
          ? '0'
          : currentBaseCents.toStringAsFixed(2),
    );
    final inputRateCtrl = TextEditingController(
      text: (usage.customInputUsdPerMillion ?? defaultRate.inputUsdPerMillion)
          .toString(),
    );
    final outputRateCtrl = TextEditingController(
      text: (usage.customOutputUsdPerMillion ?? defaultRate.outputUsdPerMillion)
          .toString(),
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: const Row(
          children: [
            Icon(Icons.toll_rounded, color: Color(0xFFFBBF24), size: 20),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Calibrar Gasto de la API (¢)',
                style: TextStyle(color: Colors.white, fontSize: 17),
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
                  'Modelo activo: $modelLabel\nCada POST que haces a Kev en tu celular o laptop suma automáticamente sus centavos exactos leyendo los tokens devueltos por la API.',
                  style: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  key: const Key('api_calibration_cents_input'),
                  controller: baseCentsCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'Saldo base / Ajuste inicial en centavos (¢)',
                    helperText:
                        'Ej: Si ya llevabas 12.5 ¢ gastados antes, escribe 12.5',
                    helperMaxLines: 2,
                    helperStyle: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 11,
                    ),
                    labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: inputRateCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Input (\$ / 1M tok)',
                          labelStyle: const TextStyle(
                              color: Color(0xFF94A3B8), fontSize: 12),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: outputRateCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Output (\$ / 1M tok)',
                          labelStyle: const TextStyle(
                              color: Color(0xFF94A3B8), fontSize: 12),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        await ref
                            .read(apiUsageProvider.notifier)
                            .syncWithCloud();
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                      icon: const Icon(Icons.sync_rounded, size: 15),
                      label: const Text('Sincronizar Celular + PC'),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFF38BDF8),
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        await ref
                            .read(apiUsageProvider.notifier)
                            .resetCounter();
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                      icon: const Icon(Icons.restart_alt_rounded, size: 15),
                      label: const Text('Reiniciar a 0 ¢'),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFF87171),
                        textStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            key: const Key('save_api_calibration_button'),
            onPressed: () async {
              final cents =
                  double.tryParse(baseCentsCtrl.text.replaceAll(',', '.')) ??
                      0.0;
              final inRate =
                  double.tryParse(inputRateCtrl.text.replaceAll(',', '.'));
              final outRate =
                  double.tryParse(outputRateCtrl.text.replaceAll(',', '.'));

              final isDefaultRate = inRate == defaultRate.inputUsdPerMillion &&
                  outRate == defaultRate.outputUsdPerMillion;

              await ref.read(apiUsageProvider.notifier).calibrate(
                    calibrationBaseCents: cents,
                    customInputUsdPerMillion: isDefaultRate ? null : inRate,
                    customOutputUsdPerMillion: isDefaultRate ? null : outRate,
                    clearCustomRates: isDefaultRate,
                  );
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0284C7),
              foregroundColor: Colors.white,
            ),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    baseCentsCtrl.dispose();
    inputRateCtrl.dispose();
    outputRateCtrl.dispose();
  }
}
