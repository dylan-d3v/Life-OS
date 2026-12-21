import 'dart:async';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../crypto/crypto.dart';
import '../providers/crypto_providers.dart';
import '../providers/supabase_providers.dart';
import 'local_database_engine.dart';
import 'network_status_service.dart';
import 'uuid_generator.dart';

/// Adaptador abstracto hacia las tablas remotas en la nube (Supabase PostgREST),
/// inyectable para pruebas deterministas multi-dispositivo sin red.
abstract class CloudTableGateway {
  bool get isConfigured;

  Future<Map<String, dynamic>> upsertRow(
    String table,
    Map<String, dynamic> row,
  );

  Future<List<Map<String, dynamic>>> fetchRows(
    String table, {
    String? updatedSinceIso,
  });
}

/// Implementación productiva sobre `SupabaseClient`.
class SupabaseCloudTableGateway implements CloudTableGateway {
  final SupabaseClient? client;

  const SupabaseCloudTableGateway(this.client);

  @override
  bool get isConfigured =>
      client != null && client!.auth.currentUser != null;

  @override
  Future<Map<String, dynamic>> upsertRow(
    String table,
    Map<String, dynamic> row,
  ) async {
    final supabase = client;
    if (supabase == null) {
      throw const SocketException('Supabase client no disponible (Modo Offline).');
    }
    final res = await supabase
        .from(table)
        .upsert(row, onConflict: 'id')
        .select()
        .single();
    return Map<String, dynamic>.from(res);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchRows(
    String table, {
    String? updatedSinceIso,
  }) async {
    final supabase = client;
    if (supabase == null) {
      throw const SocketException('Supabase client no disponible (Modo Offline).');
    }

    if (updatedSinceIso != null && updatedSinceIso.isNotEmpty) {
      // PULL incremental: incluye registros con `deleted_at != null` para propagar borrados
      final rows = await supabase
          .from(table)
          .select()
          .gte('updated_at', updatedSinceIso)
          .order('updated_at', ascending: true);
      return rows.map((r) => Map<String, dynamic>.from(r)).toList();
    } else {
      // Hidratación inicial completa de registros activos
      final rows = await supabase
          .from(table)
          .select()
          .isFilter('deleted_at', null);
      return rows.map((r) => Map<String, dynamic>.from(r)).toList();
    }
  }
}

/// Estado reactivo de conectividad y cola de sincronización para la barra superior de la UI.
class OfflineSyncStatus {
  final bool isOnline;
  final bool isSyncing;
  final int pendingChangesCount;
  final DateTime? lastSyncedAt;
  final String? lastError;

  const OfflineSyncStatus({
    this.isOnline = true,
    this.isSyncing = false,
    this.pendingChangesCount = 0,
    this.lastSyncedAt,
    this.lastError,
  });

  OfflineSyncStatus copyWith({
    bool? isOnline,
    bool? isSyncing,
    int? pendingChangesCount,
    DateTime? lastSyncedAt,
    String? lastError,
    bool clearError = false,
  }) {
    return OfflineSyncStatus(
      isOnline: isOnline ?? this.isOnline,
      isSyncing: isSyncing ?? this.isSyncing,
      pendingChangesCount: pendingChangesCount ?? this.pendingChangesCount,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Motor central de Sincronización Bidireccional Offline-First (`PUSH` Outbox + `PULL` Incremental).
///
/// Garantías:
/// 1. Escritura local instantánea + cola persistente `sync_outbox.db`.
/// 2. `PUSH` jerárquico (`projects` antes que `tasks` y `notes`) mediante `UPSERT` por `UUID`.
/// 3. Protección especial en **Notas**: ante ediciones offline concurrentes en dos dispositivos,
///    genera automáticamente una nota `"(Copia en conflicto)"` cifrada en E2EE para no perder texto.
class OfflineSyncEngine {
  final LocalDatabaseEngine localDb;
  final CloudTableGateway cloud;
  final NetworkStatusService network;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final void Function(OfflineSyncStatus status)? onStatusUpdated;
  final void Function(Set<String> updatedTables)? onRemoteTablesMerged;

  OfflineSyncStatus _currentStatus = const OfflineSyncStatus();
  Future<void> _syncQueue = Future<void>.value();
  StreamSubscription<bool>? _netSub;
  bool _disposed = false;
  final StreamController<Set<String>> _tablesMergedController =
      StreamController<Set<String>>.broadcast();

  /// Stream reactivo que emite los nombres de las tablas locales fusionadas con cambios remotos.
  Stream<Set<String>> get onTablesMergedStream =>
      _tablesMergedController.stream;

  OfflineSyncEngine({
    required this.localDb,
    required this.cloud,
    required this.network,
    required this.encryptionService,
    required this.vault,
    this.onStatusUpdated,
    this.onRemoteTablesMerged,
  }) {
    _currentStatus = OfflineSyncStatus(isOnline: network.isOnline);
    final initialUid = _resolveActiveUserId();
    if (initialUid != null) {
      refreshPendingCount(initialUid).ignore();
    }
    _netSub = network.onConnectivityChanged.listen((online) {
      _emitStatus(_currentStatus.copyWith(isOnline: online));
      if (online) {
        final uid = _resolveActiveUserId();
        if (uid != null) {
          syncAll(uid).ignore();
        }
      }
    });
  }

  /// Actualiza el contador de operaciones pendientes en el estado reactivo.
  Future<void> refreshPendingCount(String userId) async {
    final count = await localDb.getPendingOutboxCount(userId);
    _emitStatus(
      _currentStatus.copyWith(
        isOnline: network.isOnline,
        pendingChangesCount: count,
      ),
    );
  }

  void _notifyMergedTables(Set<String> tables) {
    if (tables.isEmpty) return;
    onRemoteTablesMerged?.call(tables);
    if (!_tablesMergedController.isClosed) {
      _tablesMergedController.add(tables);
    }
  }

  OfflineSyncStatus get currentStatus => _currentStatus;

  String? _resolveActiveUserId() {
    return vault.activeUserId;
  }

  void _emitStatus(OfflineSyncStatus next) {
    _currentStatus = next;
    onStatusUpdated?.call(next);
  }

  /// Registra localmente una creación, edición o borrado suave y lo encola en `sync_outbox.db`.
  /// Si hay conexión disponible, dispara el envío en segundo plano sin bloquear la UI.
  Future<void> saveLocalAndEnqueue({
    required String userId,
    required String table,
    required Map<String, dynamic> row,
    bool triggerImmediateFlush = true,
  }) async {
    final recordId = row['id']?.toString() ?? '';
    if (recordId.isEmpty) {
      throw ArgumentError('El registro debe contener un UUID en "id".');
    }

    final existingRow = await localDb.getRowById(
      userId: userId,
      table: table,
      id: recordId,
    );
    final wasAlreadySynced = existingRow != null &&
        existingRow['_sync_status'] == 'synced' &&
        existingRow['updated_at'] != null;
    final previousServerUpdatedAt =
        wasAlreadySynced ? existingRow['updated_at'].toString() : '';

    final localRow = <String, dynamic>{
      ...row,
      '_sync_status': 'pending',
    };

    await localDb.upsertLocalRow(
      userId: userId,
      table: table,
      row: localRow,
    );

    await localDb.enqueueOutboxOperation(
      userId: userId,
      table: table,
      recordId: recordId,
      rowData: localRow,
      previousServerUpdatedAt: previousServerUpdatedAt,
    );

    final pendingCount = await localDb.getPendingOutboxCount(userId);
    _emitStatus(_currentStatus.copyWith(pendingChangesCount: pendingCount));

    if (triggerImmediateFlush && network.isOnline && cloud.isConfigured) {
      flushOutbox(userId).ignore();
    }
  }

  Future<T> _enqueueSyncTask<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _syncQueue = _syncQueue.then((_) async {
      try {
        final res = await task();
        completer.complete(res);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Sincroniza primero `PULL` incremental (detectando conflictos antes de sobreescribir)
  /// y luego `PUSH` de la cola `sync_outbox.db` en orden jerárquico.
  Future<Set<String>> syncAll(String userId) {
    return _enqueueSyncTask(() async {
      final pendingBefore = await localDb.getPendingOutboxCount(userId);

      if (!cloud.isConfigured) {
        _emitStatus(
          _currentStatus.copyWith(
            isOnline: network.isOnline,
            isSyncing: false,
            pendingChangesCount: pendingBefore,
          ),
        );
        return const <String>{};
      }

      _emitStatus(
        _currentStatus.copyWith(
          isSyncing: true,
          pendingChangesCount: pendingBefore,
          clearError: true,
        ),
      );

      final changedTables = <String>{};

      try {
        // 1. PULL incremental de todas las tablas para detectar cambios remotos y conflictos
        for (final table in LocalDatabaseEngine.allTables) {
          final changed = await pullTable(userId: userId, table: table);
          if (changed) {
            changedTables.add(table);
          }
        }

        // 2. PUSH de toda la cola Outbox (con `projects` primero)
        final pushedTables = await _flushOutboxInternal(userId);
        changedTables.addAll(pushedTables);

        network.reportNetworkSuccess();
        final pendingAfter = await localDb.getPendingOutboxCount(userId);
        _emitStatus(
          _currentStatus.copyWith(
            isOnline: true,
            isSyncing: false,
            pendingChangesCount: pendingAfter,
            lastSyncedAt: DateTime.now(),
            clearError: true,
          ),
        );

        if (changedTables.isNotEmpty) {
          _notifyMergedTables(changedTables);
        }
        return changedTables;
      } catch (e) {
        final isNetErr = _isLikelyNetworkError(e);
        if (isNetErr) {
          network.reportNetworkFailure();
        }
        final pendingNow = await localDb.getPendingOutboxCount(userId);
        _emitStatus(
          _currentStatus.copyWith(
            isOnline: isNetErr ? false : _currentStatus.isOnline,
            isSyncing: false,
            pendingChangesCount: pendingNow,
            lastError: e.toString(),
          ),
        );
        return changedTables;
      }
    });
  }

  /// Procesa únicamente la cola de salida (`sync_outbox.db`) hacia Supabase.
  Future<Set<String>> flushOutbox(String userId) {
    return _enqueueSyncTask(() async {
      if (!cloud.isConfigured) return const <String>{};
      final pendingStart = await localDb.getPendingOutboxCount(userId);
      if (pendingStart == 0) return const <String>{};

      _emitStatus(
        _currentStatus.copyWith(
          isSyncing: true,
          pendingChangesCount: pendingStart,
        ),
      );

      try {
        // Si hay notas pendientes de actualizar, hacemos pull rápido de `notes` primero
        // para asegurar que nunca pisemos una edición concurrente hecha en otro equipo.
        final ops = await localDb.getPendingOutboxOperations(userId);
        final hasEditedNotes = ops.any(
          (op) => op.table == 'notes' && op.baseUpdatedAt.isNotEmpty,
        );
        final changed = <String>{};
        if (hasEditedNotes) {
          final notesPulled = await pullTable(userId: userId, table: 'notes');
          if (notesPulled) changed.add('notes');
        }

        final pushed = await _flushOutboxInternal(userId);
        changed.addAll(pushed);

        network.reportNetworkSuccess();
        final pendingAfter = await localDb.getPendingOutboxCount(userId);
        _emitStatus(
          _currentStatus.copyWith(
            isOnline: true,
            isSyncing: false,
            pendingChangesCount: pendingAfter,
            lastSyncedAt: DateTime.now(),
            clearError: true,
          ),
        );
        if (changed.contains('notes')) {
          _notifyMergedTables(const {'notes'});
        }
        return changed;
      } catch (e) {
        final isNetErr = _isLikelyNetworkError(e);
        if (isNetErr) {
          network.reportNetworkFailure();
        }
        final pendingNow = await localDb.getPendingOutboxCount(userId);
        _emitStatus(
          _currentStatus.copyWith(
            isOnline: isNetErr ? false : _currentStatus.isOnline,
            isSyncing: false,
            pendingChangesCount: pendingNow,
            lastError: e.toString(),
          ),
        );
        return const <String>{};
      }
    });
  }

  Future<Set<String>> _flushOutboxInternal(String userId) async {
    final ops = await localDb.getPendingOutboxOperations(userId);
    final pushedTables = <String>{};

    for (final op in ops) {
      final cleanPayload = Map<String, dynamic>.from(op.rowData)
        ..remove('_sync_status');

      final serverRow = await cloud.upsertRow(op.table, cleanPayload);
      final syncedLocalRow = <String, dynamic>{
        ...serverRow,
        '_sync_status': 'synced',
      };

      await localDb.upsertLocalRow(
        userId: userId,
        table: op.table,
        row: syncedLocalRow,
      );
      await localDb.removeOutboxOperation(
        userId: userId,
        table: op.table,
        recordId: op.recordId,
      );
      pushedTables.add(op.table);
    }

    // Si durante la detección de conflictos se creó una nueva "(Copia en conflicto)", subirla también
    final remaining = await localDb.getPendingOutboxOperations(userId);
    for (final extraOp in remaining) {
      final cleanPayload = Map<String, dynamic>.from(extraOp.rowData)
        ..remove('_sync_status');
      final serverRow = await cloud.upsertRow(extraOp.table, cleanPayload);
      await localDb.upsertLocalRow(
        userId: userId,
        table: extraOp.table,
        row: {...serverRow, '_sync_status': 'synced'},
      );
      await localDb.removeOutboxOperation(
        userId: userId,
        table: extraOp.table,
        recordId: extraOp.recordId,
      );
      pushedTables.add(extraOp.table);
    }

    return pushedTables;
  }

  /// Descarga filas nuevas o modificadas de una tabla desde Supabase y las fusiona en `<tableName>.db`.
  /// Retorna `true` si al menos una fila local cambió o si se creó una copia en conflicto.
  Future<bool> pullTable({
    required String userId,
    required String table,
    bool forceFullPull = false,
    bool notifyListeners = false,
  }) async {
    if (_disposed || !cloud.isConfigured) return false;

    final isHydrated = await localDb.isTableHydrated(
      userId: userId,
      table: table,
    );
    final cursor = (!forceFullPull && isHydrated)
        ? await localDb.getLastPulledCursor(userId: userId, table: table)
        : null;

    final remoteRows = await cloud.fetchRows(
      table,
      updatedSinceIso: cursor,
    );

    network.reportNetworkSuccess();

    if (remoteRows.isEmpty) {
      if (!isHydrated) {
        await localDb.markTableHydrated(
          userId: userId,
          table: table,
          lastPulledAtIso: DateTime.now().toUtc().toIso8601String(),
        );
      }
      return false;
    }

    String? maxRemoteUpdatedIso = cursor;
    final rowsToBatchSave = <Map<String, dynamic>>[];
    bool anyLocalChange = false;

    for (final remoteRow in remoteRows) {
      final id = remoteRow['id']?.toString();
      if (id == null || id.isEmpty) continue;

      final remoteUpdatedStr = remoteRow['updated_at']?.toString() ?? '';
      if (remoteUpdatedStr.isNotEmpty) {
        if (maxRemoteUpdatedIso == null ||
            remoteUpdatedStr.compareTo(maxRemoteUpdatedIso) > 0) {
          maxRemoteUpdatedIso = remoteUpdatedStr;
        }
      }

      final pendingOp = await localDb.getPendingOperation(
        userId: userId,
        table: table,
        recordId: id,
      );

      if (pendingOp != null) {
        // Existe un cambio local pendiente para este mismo UUID
        if (table == 'notes') {
          final conflictHandled = await _resolveNoteConflictWithCopy(
            userId: userId,
            pendingOp: pendingOp,
            remoteRow: remoteRow,
          );
          if (conflictHandled) {
            anyLocalChange = true;
            continue;
          }
        }

        // Last-Write-Wins por timestamp para las demás tablas
        final localUpdated = DateTime.tryParse(
          pendingOp.rowData['updated_at']?.toString() ?? '',
        );
        final remoteUpdated = DateTime.tryParse(remoteUpdatedStr);

        if (localUpdated != null &&
            remoteUpdated != null &&
            remoteUpdated.isAfter(localUpdated)) {
          // El servidor tiene un cambio estrictamente más reciente
          rowsToBatchSave.add({
            ...remoteRow,
            '_sync_status': 'synced',
          });
          await localDb.removeOutboxOperation(
            userId: userId,
            table: table,
            recordId: id,
          );
          anyLocalChange = true;
        }
        // Si el cambio local es más reciente, se conserva en Outbox para el siguiente PUSH
        continue;
      }

      final existingLocal = await localDb.getRowById(
        userId: userId,
        table: table,
        id: id,
      );

      if (existingLocal == null ||
          existingLocal['updated_at']?.toString() != remoteUpdatedStr ||
          existingLocal['deleted_at']?.toString() !=
              remoteRow['deleted_at']?.toString() ||
          existingLocal['encrypted_data']?.toString() !=
              remoteRow['encrypted_data']?.toString() ||
          existingLocal['status']?.toString() !=
              remoteRow['status']?.toString() ||
          existingLocal['is_pinned']?.toString() !=
              remoteRow['is_pinned']?.toString() ||
          existingLocal['project_id']?.toString() !=
              remoteRow['project_id']?.toString()) {
        rowsToBatchSave.add({
          ...remoteRow,
          '_sync_status': 'synced',
        });
        anyLocalChange = true;
      }
    }

    if (rowsToBatchSave.isNotEmpty) {
      await localDb.upsertLocalBatch(
        userId: userId,
        table: table,
        rows: rowsToBatchSave,
      );
    }

    if (!isHydrated || anyLocalChange || maxRemoteUpdatedIso != cursor) {
      await localDb.markTableHydrated(
        userId: userId,
        table: table,
        lastPulledAtIso:
            maxRemoteUpdatedIso ?? DateTime.now().toUtc().toIso8601String(),
      );
    }

    final pendingCount = await localDb.getPendingOutboxCount(userId);
    _emitStatus(
      _currentStatus.copyWith(
        isOnline: true,
        pendingChangesCount: pendingCount,
      ),
    );

    if (anyLocalChange && notifyListeners) {
      _notifyMergedTables({table});
    }

    return anyLocalChange;
  }

  /// Si una Nota fue editada offline localmente y también fue modificada en otro dispositivo
  /// (`remoteUpdatedAt != pendingOp.baseUpdatedAt`), conserva la versión más reciente como
  /// nota principal y guarda automáticamente la otra versión como `"(Copia en conflicto)"`.
  Future<bool> _resolveNoteConflictWithCopy({
    required String userId,
    required OutboxOperation pendingOp,
    required Map<String, dynamic> remoteRow,
  }) async {
    final remoteUpdatedStr = remoteRow['updated_at']?.toString() ?? '';
    if (pendingOp.baseUpdatedAt.isNotEmpty &&
        remoteUpdatedStr == pendingOp.baseUpdatedAt) {
      // El servidor sigue teniendo la misma versión base sobre la que editamos -> sin conflicto
      return false;
    }

    if (!vault.isUnlocked) return false;

    try {
      final localEnc = pendingOp.rowData['encrypted_data']?.toString() ?? '';
      final remoteEnc = remoteRow['encrypted_data']?.toString() ?? '';
      if (localEnc.isEmpty || remoteEnc.isEmpty || localEnc == remoteEnc) {
        return false;
      }

      final localDecrypted = await encryptionService.decryptJson(
        EncryptedPayload.deserialize(localEnc),
        vault.activeKey,
      );
      final remoteDecrypted = await encryptionService.decryptJson(
        EncryptedPayload.deserialize(remoteEnc),
        vault.activeKey,
      );

      final localTitle = localDecrypted['title']?.toString() ?? '';
      final localContent = localDecrypted['content']?.toString() ?? '';
      final remoteTitle = remoteDecrypted['title']?.toString() ?? '';
      final remoteContent = remoteDecrypted['content']?.toString() ?? '';

      if (localTitle == remoteTitle && localContent == remoteContent) {
        return false;
      }

      final localTime = DateTime.tryParse(
            pendingOp.rowData['updated_at']?.toString() ?? '',
          ) ??
          DateTime.now().toUtc();
      final remoteTime =
          DateTime.tryParse(remoteUpdatedStr) ?? DateTime.now().toUtc();

      final remoteIsNewer = remoteTime.isAfter(localTime);

      // La versión alternativa que habría sido sobreescrita se convierte en "(Copia en conflicto)"
      final backupFields = remoteIsNewer ? localDecrypted : remoteDecrypted;
      final backupBaseRow = remoteIsNewer ? pendingOp.rowData : remoteRow;
      final baseTitle = (backupFields['title']?.toString() ?? 'Nota').trim();
      final conflictTitle = baseTitle.contains('(Copia en conflicto)')
          ? baseTitle
          : '$baseTitle (Copia en conflicto)';

      final conflictEncrypted = await encryptionService.encryptJson(
        {
          ...backupFields,
          'title': conflictTitle,
        },
        vault.activeKey,
      );

      final conflictId = UuidV4Generator.generate();
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final conflictRow = <String, dynamic>{
        'id': conflictId,
        'user_id': userId,
        'project_id': backupBaseRow['project_id'],
        'is_pinned': false,
        'encrypted_data': conflictEncrypted.serialize(),
        'created_at': nowIso,
        'updated_at': nowIso,
        'deleted_at': null,
        '_sync_status': 'pending',
      };

      // 1. Guardar la copia en conflicto localmente y encolarla para subir a Supabase
      await localDb.upsertLocalRow(
        userId: userId,
        table: 'notes',
        row: conflictRow,
      );
      await localDb.enqueueOutboxOperation(
        userId: userId,
        table: 'notes',
        recordId: conflictId,
        rowData: conflictRow,
        previousServerUpdatedAt: '',
      );

      // 2. Si la nota del servidor era la más reciente, adoptarla como principal y quitar N1 de Outbox
      if (remoteIsNewer) {
        await localDb.upsertLocalRow(
          userId: userId,
          table: 'notes',
          row: {
            ...remoteRow,
            '_sync_status': 'synced',
          },
        );
        await localDb.removeOutboxOperation(
          userId: userId,
          table: 'notes',
          recordId: pendingOp.recordId,
        );
      }

      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _isLikelyNetworkError(Object error) {
    if (error is SocketException || error is TimeoutException) return true;
    final msg = error.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('clientexception') ||
        msg.contains('network is unreachable') ||
        msg.contains('connection refused') ||
        msg.contains('connection closed') ||
        msg.contains('timed out');
  }

  void dispose() {
    _disposed = true;
    _netSub?.cancel();
    _tablesMergedController.close();
  }
}

// =============================================================================
// Proveedores Riverpod del Subsistema Offline-First
// =============================================================================

final localDatabaseEngineProvider = Provider<LocalDatabaseEngine>((ref) {
  return LocalDatabaseEngine();
});

final networkStatusServiceProvider = Provider<NetworkStatusService>((ref) {
  final service = NetworkStatusService();
  service.startMonitoring();
  ref.onDispose(service.dispose);
  return service;
});

class OfflineSyncStatusNotifier extends Notifier<OfflineSyncStatus> {
  @override
  OfflineSyncStatus build() {
    final net = ref.watch(networkStatusServiceProvider);
    return OfflineSyncStatus(isOnline: net.isOnline);
  }

  void updateFromEngine(OfflineSyncStatus next) {
    state = next;
  }
}

final offlineSyncStatusProvider =
    NotifierProvider<OfflineSyncStatusNotifier, OfflineSyncStatus>(
  OfflineSyncStatusNotifier.new,
);

final offlineSyncEngineProvider = Provider<OfflineSyncEngine>((ref) {
  final localDb = ref.watch(localDatabaseEngineProvider);
  final supabase = ref.watch(supabaseClientProvider);
  final network = ref.watch(networkStatusServiceProvider);
  final encryption = ref.watch(encryptionServiceProvider);
  final vault = ref.watch(keyVaultServiceProvider);

  final engine = OfflineSyncEngine(
    localDb: localDb,
    cloud: SupabaseCloudTableGateway(supabase),
    network: network,
    encryptionService: encryption,
    vault: vault,
    onStatusUpdated: (status) {
      Future.microtask(() {
        ref.read(offlineSyncStatusProvider.notifier).updateFromEngine(status);
      });
    },
  );

  ref.onDispose(engine.dispose);
  return engine;
});
