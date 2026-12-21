import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/offline/local_database_engine.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/offline/uuid_generator.dart';
import '../domain/task_item.dart';

/// Repositorio que gestiona la persistencia de tareas con cifrado E2EE
/// y soporte Offline-First bidireccional (`tasks.db` + `sync_outbox.db`).
///
/// Los metadatos operativos (status, priority, due_date) se almacenan
/// en claro para permitir filtrado y ordenamiento.
class TaskRepository {
  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final LocalDatabaseEngine? localDb;
  final OfflineSyncEngine? syncEngine;

  static const _table = 'tasks';

  TaskRepository({
    this.client,
    required this.encryptionService,
    required this.vault,
    this.localDb,
    this.syncEngine,
  });

  bool get _isOfflineFirst => localDb != null && syncEngine != null;

  /// Crea una nueva tarea cifrando los campos sensibles localmente (Offline-First)
  /// y sincronizándola con Supabase.
  Future<TaskItem> createTask({
    required String title,
    String notes = '',
    int priority = 2,
    DateTime? dueDate,
    String? projectId,
    bool isDailyRoutine = false,
    List<int> routineDaysOfWeek = const [1, 2, 3, 4, 5, 6, 7],
    String? lastCompletedDate,
    bool notificationEnabled = true,
    bool alarmEnabled = false,
    bool repeatIfPending = false,
    int repeatIntervalMinutes = 15,
  }) async {
    final userId = _requireUserId();
    final now = DateTime.now();

    final tempItem = TaskItem(
      id: 'temp',
      title: title,
      notes: notes,
      priority: priority,
      dueDate: dueDate,
      projectId: projectId,
      createdAt: now,
      updatedAt: now,
      isDailyRoutine: isDailyRoutine,
      routineDaysOfWeek: routineDaysOfWeek,
      lastCompletedDate: lastCompletedDate,
      notificationEnabled: notificationEnabled,
      alarmEnabled: alarmEnabled,
      repeatIfPending: repeatIfPending,
      repeatIntervalMinutes: repeatIntervalMinutes,
    );

    // 1. Cifrar campos sensibles y metadatos de horario/alarma/repetición
    final sensitiveData = tempItem.toEncryptedFieldsMap();
    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );

    if (_isOfflineFirst) {
      final nowIso = now.toUtc().toIso8601String();
      final row = <String, dynamic>{
        'id': UuidV4Generator.generate(),
        'user_id': userId,
        'encrypted_data': payload.serialize(),
        'status': TaskStatus.todo.value,
        'priority': priority,
        'due_date': dueDate?.toIso8601String(),
        'project_id': projectId,
        'created_at': nowIso,
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );

      return TaskItem.fromDecryptedMap(
        row: row,
        decryptedFields: sensitiveData,
      );
    }

    final supabase = _requireClient();
    final row = <String, dynamic>{
      'user_id': userId,
      'encrypted_data': payload.serialize(),
      'status': TaskStatus.todo.value,
      'priority': priority,
      'due_date': ?dueDate?.toIso8601String(),
      'project_id': ?projectId,
    };

    final response = await supabase
        .from(_table)
        .insert(row)
        .select()
        .single();

    return TaskItem.fromDecryptedMap(
      row: response,
      decryptedFields: sensitiveData,
    );
  }

  /// Obtiene todas las tareas activas (no eliminadas) del usuario autenticado,
  /// descifrando los campos sensibles localmente.
  Future<List<TaskItem>> fetchTasks() async {
    List<Map<String, dynamic>> rows;

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final hydrated = await localDb!.isTableHydrated(
        userId: userId,
        table: _table,
      );
      if (!hydrated) {
        try {
          await syncEngine!.pullTable(userId: userId, table: _table);
        } catch (_) {}
      } else {
        syncEngine!
            .pullTable(
              userId: userId,
              table: _table,
              notifyListeners: true,
            )
            .ignore();
      }

      rows = await localDb!.getActiveRows(userId: userId, table: _table);
      rows.sort((a, b) {
        final aCreated = a['created_at']?.toString() ?? '';
        final bCreated = b['created_at']?.toString() ?? '';
        return bCreated.compareTo(aCreated);
      });
    } else {
      final supabase = _requireClient();
      final res = await supabase
          .from(_table)
          .select()
          .isFilter('deleted_at', null)
          .order('created_at', ascending: false);
      rows = res.map((r) => Map<String, dynamic>.from(r)).toList();
    }

    final tasks = <TaskItem>[];
    Object? lastDecryptError;

    for (final row in rows) {
      try {
        final encryptedString = row['encrypted_data'] as String;
        final payload = EncryptedPayload.deserialize(encryptedString);
        final decryptedFields = await encryptionService.decryptJson(
          payload,
          vault.activeKey,
        );
        tasks.add(TaskItem.fromDecryptedMap(
          row: row,
          decryptedFields: decryptedFields,
        ));
      } catch (e) {
        // B1: Omitir fila incompatible sin bloquear las filas válidas.
        lastDecryptError = e;
      }
    }

    if (rows.isNotEmpty && tasks.isEmpty && lastDecryptError != null) {
      throw lastDecryptError;
    }

    return tasks;
  }

  /// Actualiza los campos de una tarea existente re-cifrando `encrypted_data`.
  Future<void> updateTask(TaskItem task) async {
    final sensitiveData = task.toEncryptedFieldsMap();
    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: task.id,
      );
      final row = <String, dynamic>{
        ...?existing,
        'id': task.id,
        'user_id': existing?['user_id'] ?? userId,
        'encrypted_data': payload.serialize(),
        'status': task.status.value,
        'priority': task.priority,
        'due_date': task.dueDate?.toIso8601String(),
        'project_id': task.projectId,
        'created_at':
            existing?['created_at'] ?? task.createdAt.toUtc().toIso8601String(),
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );
      return;
    }

    final supabase = _requireClient();
    final updates = <String, dynamic>{
      'encrypted_data': payload.serialize(),
      'status': task.status.value,
      'priority': task.priority,
      'due_date': task.dueDate?.toIso8601String(),
      'project_id': task.projectId,
      'updated_at': nowIso,
    };

    await supabase.from(_table).update(updates).eq('id', task.id);
  }

  /// Cambia el estado de una tarea sin necesidad de re-cifrar datos sensibles.
  Future<void> updateStatus(String taskId, TaskStatus newStatus) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: taskId,
      );
      if (existing != null) {
        await syncEngine!.saveLocalAndEnqueue(
          userId: userId,
          table: _table,
          row: {
            ...existing,
            'status': newStatus.value,
            'updated_at': nowIso,
          },
        );
        return;
      }
    }

    final supabase = _requireClient();
    await supabase
        .from(_table)
        .update({'status': newStatus.value, 'updated_at': nowIso})
        .eq('id', taskId);
  }

  /// Elimina una tarea de forma suave (soft delete) estableciendo `deleted_at`.
  Future<void> softDeleteTask(String taskId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: taskId,
      );
      if (existing != null) {
        await syncEngine!.saveLocalAndEnqueue(
          userId: userId,
          table: _table,
          row: {
            ...existing,
            'deleted_at': nowIso,
            'updated_at': nowIso,
          },
        );
        return;
      }
    }

    final supabase = _requireClient();
    await supabase
        .from(_table)
        .update({'deleted_at': nowIso, 'updated_at': nowIso})
        .eq('id', taskId);
  }

  // ---------------------------------------------------------------------------
  // Helpers internos
  // ---------------------------------------------------------------------------

  SupabaseClient _requireClient() {
    final c = client;
    if (c == null) {
      throw StateError('El cliente de Supabase no está inicializado.');
    }
    return c;
  }

  String _requireUserId() {
    final uid = client?.auth.currentUser?.id ?? vault.activeUserId;
    if (uid == null || uid.isEmpty) {
      throw StateError('No hay usuario autenticado.');
    }
    return uid;
  }
}
