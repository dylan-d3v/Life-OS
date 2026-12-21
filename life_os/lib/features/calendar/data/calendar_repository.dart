import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/offline/local_database_engine.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/offline/uuid_generator.dart';
import '../domain/calendar_event_item.dart';

/// Repositorio encargado de la persistencia de eventos de calendario con cifrado E2EE
/// y soporte Offline-First bidireccional (`calendar_events.db` + `sync_outbox.db`).
class CalendarRepository {
  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final LocalDatabaseEngine? localDb;
  final OfflineSyncEngine? syncEngine;

  static const _table = 'calendar_events';

  CalendarRepository({
    this.client,
    required this.encryptionService,
    required this.vault,
    this.localDb,
    this.syncEngine,
  });

  bool get _isOfflineFirst => localDb != null && syncEngine != null;

  /// Crea un nuevo evento cifrando título, descripción y ubicación antes de guardar.
  Future<CalendarEventItem> createEvent({
    required String title,
    required DateTime startTime,
    required DateTime endTime,
    bool isAllDay = false,
    String description = '',
    String location = '',
    String category = 'Personal',
  }) async {
    if (endTime.isBefore(startTime)) {
      throw ArgumentError('La hora de fin no puede ser anterior a la hora de inicio.');
    }

    final userId = _requireUserId();

    final sensitiveData = <String, dynamic>{
      'title': title,
      'description': description,
      'location': location,
    };
    if (category.isNotEmpty && category != 'Personal') {
      sensitiveData['category'] = category;
    }

    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );

    if (_isOfflineFirst) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final row = <String, dynamic>{
        'id': UuidV4Generator.generate(),
        'user_id': userId,
        'start_time': startTime.toIso8601String(),
        'end_time': endTime.toIso8601String(),
        'is_all_day': isAllDay,
        'encrypted_data': payload.serialize(),
        'created_at': nowIso,
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );

      return CalendarEventItem.fromDecryptedMap(
        row: row,
        decryptedFields: sensitiveData,
      );
    }

    final supabase = _requireClient();
    final row = <String, dynamic>{
      'user_id': userId,
      'start_time': startTime.toIso8601String(),
      'end_time': endTime.toIso8601String(),
      'is_all_day': isAllDay,
      'encrypted_data': payload.serialize(),
    };

    final response = await supabase
        .from(_table)
        .insert(row)
        .select()
        .single();

    return CalendarEventItem.fromDecryptedMap(
      row: response,
      decryptedFields: sensitiveData,
    );
  }

  /// Obtiene los eventos activos ordenados cronológicamente y los descifra localmente.
  Future<List<CalendarEventItem>> fetchEvents() async {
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
        final aStart = DateTime.tryParse(a['start_time']?.toString() ?? '');
        final bStart = DateTime.tryParse(b['start_time']?.toString() ?? '');
        if (aStart != null && bStart != null) {
          return aStart.compareTo(bStart);
        }
        return (a['start_time']?.toString() ?? '')
            .compareTo(b['start_time']?.toString() ?? '');
      });
    } else {
      final supabase = _requireClient();
      final res = await supabase
          .from(_table)
          .select()
          .isFilter('deleted_at', null)
          .order('start_time', ascending: true);
      rows = res.map((r) => Map<String, dynamic>.from(r)).toList();
    }

    final events = <CalendarEventItem>[];
    Object? lastDecryptError;

    for (final row in rows) {
      try {
        final encryptedString = row['encrypted_data'] as String;
        final payload = EncryptedPayload.deserialize(encryptedString);
        final decryptedFields = await encryptionService.decryptJson(
          payload,
          vault.activeKey,
        );
        events.add(CalendarEventItem.fromDecryptedMap(
          row: row,
          decryptedFields: decryptedFields,
        ));
      } catch (e) {
        lastDecryptError = e;
      }
    }

    if (rows.isNotEmpty && events.isEmpty && lastDecryptError != null) {
      throw lastDecryptError;
    }

    return events;
  }

  /// Actualiza un evento existente re-cifrando la información confidencial.
  Future<void> updateEvent(CalendarEventItem event) async {
    if (event.endTime.isBefore(event.startTime)) {
      throw ArgumentError('La hora de fin no puede ser anterior a la hora de inicio.');
    }

    final sensitiveData = event.toEncryptedFieldsMap();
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
        id: event.id,
      );
      final row = <String, dynamic>{
        ...?existing,
        'id': event.id,
        'user_id': existing?['user_id'] ?? userId,
        'start_time': event.startTime.toIso8601String(),
        'end_time': event.endTime.toIso8601String(),
        'is_all_day': event.isAllDay,
        'encrypted_data': payload.serialize(),
        'created_at':
            existing?['created_at'] ?? event.createdAt.toUtc().toIso8601String(),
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
      'start_time': event.startTime.toIso8601String(),
      'end_time': event.endTime.toIso8601String(),
      'is_all_day': event.isAllDay,
      'encrypted_data': payload.serialize(),
      'updated_at': nowIso,
    };

    await supabase.from(_table).update(updates).eq('id', event.id);
  }

  /// Elimina un evento de forma suave (soft delete).
  Future<void> softDeleteEvent(String eventId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: eventId,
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
        .eq('id', eventId);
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
