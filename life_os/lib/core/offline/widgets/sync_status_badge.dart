import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../providers/crypto_providers.dart';
import '../../providers/supabase_providers.dart';
import '../offline_sync_engine.dart';

/// Insignia interactiva en tiempo real del estado de conexión y sincronización Offline-First.
///
/// Muestra:
/// - `🟢 Conectado • Sincronizado` (o `🟢 E2EE` en modo compacto móvil) cuando todo está al día.
/// - `🔄 Sincronizando...` durante el intercambio `PULL`/`PUSH` con Supabase.
/// - `🟠 Offline • X pendientes` (o `🟠 Offline`) cuando no hay red o quedan mutaciones en `sync_outbox.db`.
///
/// Al pulsarla, fuerza una sincronización bidireccional inmediata (`syncAll`).
class SyncStatusBadge extends ConsumerWidget {
  final bool compact;

  const SyncStatusBadge({
    super.key,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(offlineSyncStatusProvider);
    final pending = status.pendingChangesCount;

    final Color accentColor;
    final IconData iconData;
    final String labelText;
    final String tooltipText;

    if (status.isSyncing) {
      accentColor = const Color(0xFF38BDF8); // Sky 400
      iconData = Icons.sync_rounded;
      labelText = compact ? 'Sync...' : 'Sincronizando...';
      tooltipText =
          'Sincronizando base de datos local (.db) con Supabase E2EE...';
    } else if (!status.isOnline) {
      accentColor = const Color(0xFFF59E0B); // Amber 500
      iconData = Icons.cloud_off_rounded;
      if (pending > 0) {
        labelText = compact
            ? 'Offline • $pending'
            : 'Offline • $pending ${pending == 1 ? "pendiente" : "pendientes"}';
        tooltipText =
            'Modo Offline activo. $pending cambio(s) guardados en base local cifrada (.db) listos para subir al reconectar. Pulsa para reintentar.';
      } else {
        labelText = 'Modo Offline';
        tooltipText =
            'Sin conexión a internet. Tus datos están disponibles localmente (.db E2EE). Pulsa para verificar conexión.';
      }
    } else if (pending > 0) {
      accentColor = const Color(0xFFF59E0B);
      iconData = Icons.cloud_upload_outlined;
      labelText = compact
          ? '$pending pend.'
          : 'Pendientes: $pending • Sincronizar';
      tooltipText =
          'Hay $pending cambio(s) en cola local listos para subir a Supabase. Pulsa para sincronizar ahora.';
    } else {
      accentColor = const Color(0xFF34D399); // Emerald 400
      iconData = compact ? Icons.shield_outlined : Icons.cloud_done_outlined;
      labelText = compact ? 'E2EE' : 'Conectado • Sincronizado';
      tooltipText =
          'Base local (.db) y nube Supabase sincronizadas con cifrado AES-256-GCM. Pulsa para sincronizar manualmente.';
    }

    return Padding(
      padding: EdgeInsets.only(right: compact ? 14 : 0),
      child: Tooltip(
        message: tooltipText,
        child: InkWell(
          key: Key(compact
              ? 'mobile_sync_status_badge'
              : 'desktop_sync_status_badge'),
          borderRadius: BorderRadius.circular(compact ? 20 : 8),
          onTap: () async {
            final engine = ref.read(offlineSyncEngineProvider);
            final net = ref.read(networkStatusServiceProvider);
            final client = ref.read(supabaseClientProvider);
            final vault = ref.read(keyVaultServiceProvider);
            final uid = client?.auth.currentUser?.id ?? vault.activeUserId;

            await net.checkConnectivityNow();
            if (uid != null && uid.isNotEmpty) {
              await engine.syncAll(uid);
            }

            if (!context.mounted) return;
            final updated = ref.read(offlineSyncStatusProvider);
            final messenger = ScaffoldMessenger.maybeOf(context);
            messenger?.hideCurrentSnackBar();
            messenger?.showSnackBar(
              SnackBar(
                duration: const Duration(seconds: 2),
                behavior: SnackBarBehavior.floating,
                backgroundColor: const Color(0xFF1E293B),
                content: Text(
                  updated.isOnline
                      ? (updated.pendingChangesCount == 0
                          ? '✅ Base local (.db) y nube Supabase sincronizadas.'
                          : '⚠️ Quedan ${updated.pendingChangesCount} cambio(s) pendientes por sincronizar.')
                      : '🟠 Modo Offline activo: tus datos están protegidos localmente (.db E2EE) y se subirán al reconectar.',
                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                ),
              ),
            );
          },
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 12,
              vertical: compact ? 4 : 6,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(compact ? 20 : 8),
              border: Border.all(
                color: (!status.isOnline || pending > 0)
                    ? accentColor.withValues(alpha: 0.6)
                    : const Color(0xFF334155),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  iconData,
                  size: compact ? 13 : 16,
                  color: accentColor,
                ),
                SizedBox(width: compact ? 5 : 8),
                Text(
                  labelText,
                  style: TextStyle(
                    color: (!status.isOnline || pending > 0)
                        ? Colors.white
                        : const Color(0xFF94A3B8),
                    fontSize: compact ? 11 : 12,
                    fontWeight: compact || !status.isOnline || pending > 0
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
