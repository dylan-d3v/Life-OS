import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/offline/local_database_engine.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/offline/uuid_generator.dart';
import '../domain/note_item.dart';

/// Repositorio encargado de la persistencia de notas con cifrado E2EE
/// y soporte Offline-First con resolución automática de copias en conflicto
/// (`notes.db` + `sync_outbox.db`).
class NoteRepository {
  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final LocalDatabaseEngine? localDb;
  final OfflineSyncEngine? syncEngine;

  static const _table = 'notes';

  NoteRepository({
    this.client,
    required this.encryptionService,
    required this.vault,
    this.localDb,
    this.syncEngine,
  });

  bool get _isOfflineFirst => localDb != null && syncEngine != null;

  /// Crea una nueva nota cifrando los campos sensibles localmente.
  Future<NoteItem> createNote({
    required String title,
    String content = '',
    List<String> tags = const [],
    bool isPinned = false,
    String? projectId,
  }) async {
    final userId = _requireUserId();

    final sensitiveData = {
      'title': title,
      'content': content,
      'tags': tags,
    };
    final payload = await encryptionService.encryptJson(
      sensitiveData,
      vault.activeKey,
    );

    if (_isOfflineFirst) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final row = <String, dynamic>{
        'id': UuidV4Generator.generate(),
        'user_id': userId,
        'encrypted_data': payload.serialize(),
        'is_pinned': isPinned,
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

      return NoteItem.fromDecryptedMap(
        row: row,
        decryptedFields: sensitiveData,
      );
    }

    final supabase = _requireClient();
    final row = <String, dynamic>{
      'user_id': userId,
      'encrypted_data': payload.serialize(),
      'is_pinned': isPinned,
      'project_id': ?projectId,
    };

    final response = await supabase
        .from(_table)
        .insert(row)
        .select()
        .single();

    return NoteItem.fromDecryptedMap(
      row: response,
      decryptedFields: sensitiveData,
    );
  }

  /// Obtiene las notas activas del usuario, ordenadas con las fijadas primero
  /// y luego por fecha de actualización descendente.
  Future<List<NoteItem>> fetchNotes() async {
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
        final aPin = a['is_pinned'] == true;
        final bPin = b['is_pinned'] == true;
        if (aPin != bPin) return aPin ? -1 : 1;
        final aUpdated = a['updated_at']?.toString() ?? '';
        final bUpdated = b['updated_at']?.toString() ?? '';
        return bUpdated.compareTo(aUpdated);
      });
    } else {
      final supabase = _requireClient();
      final res = await supabase
          .from(_table)
          .select()
          .isFilter('deleted_at', null)
          .order('is_pinned', ascending: false)
          .order('updated_at', ascending: false);
      rows = res.map((r) => Map<String, dynamic>.from(r)).toList();
    }

    final notes = <NoteItem>[];
    Object? lastDecryptError;

    for (final row in rows) {
      try {
        final encryptedString = row['encrypted_data'] as String;
        final payload = EncryptedPayload.deserialize(encryptedString);
        final decryptedFields = await encryptionService.decryptJson(
          payload,
          vault.activeKey,
        );
        notes.add(NoteItem.fromDecryptedMap(
          row: row,
          decryptedFields: decryptedFields,
        ));
      } catch (e) {
        lastDecryptError = e;
      }
    }

    if (rows.isNotEmpty && notes.isEmpty && lastDecryptError != null) {
      throw lastDecryptError;
    }

    return notes;
  }

  /// Actualiza los campos sensibles y metadatos de una nota existente.
  Future<void> updateNote(NoteItem note) async {
    final sensitiveData = note.toEncryptedFieldsMap();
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
        id: note.id,
      );
      final row = <String, dynamic>{
        ...?existing,
        'id': note.id,
        'user_id': existing?['user_id'] ?? userId,
        'encrypted_data': payload.serialize(),
        'is_pinned': note.isPinned,
        'project_id': note.projectId,
        'created_at':
            existing?['created_at'] ?? note.createdAt.toUtc().toIso8601String(),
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
      'is_pinned': note.isPinned,
      'project_id': note.projectId,
      'updated_at': nowIso,
    };

    await supabase.from(_table).update(updates).eq('id', note.id);
  }

  /// Alterna el estado de fijado (pinned) sin necesidad de re-cifrar datos.
  Future<void> togglePin(String noteId, bool currentPinState) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: noteId,
      );
      if (existing != null) {
        await syncEngine!.saveLocalAndEnqueue(
          userId: userId,
          table: _table,
          row: {
            ...existing,
            'is_pinned': !currentPinState,
            'updated_at': nowIso,
          },
        );
        return;
      }
    }

    final supabase = _requireClient();
    await supabase
        .from(_table)
        .update({'is_pinned': !currentPinState, 'updated_at': nowIso})
        .eq('id', noteId);
  }

  /// Elimina una nota de forma suave (soft delete).
  Future<void> softDeleteNote(String noteId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: noteId,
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
        .eq('id', noteId);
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
