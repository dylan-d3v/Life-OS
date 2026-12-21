import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/crypto/crypto.dart';
import '../../../core/offline/local_database_engine.dart';
import '../../../core/offline/offline_sync_engine.dart';
import '../../../core/offline/uuid_generator.dart';
import '../domain/project_item.dart';

/// Repositorio encargado de la persistencia de proyectos con cifrado E2EE
/// y soporte Offline-First bidireccional (`projects.db` + `sync_outbox.db`).
class ProjectRepository {
  final SupabaseClient? client;
  final EncryptionService encryptionService;
  final KeyVaultService vault;
  final LocalDatabaseEngine? localDb;
  final OfflineSyncEngine? syncEngine;

  static const _table = 'projects';

  ProjectRepository({
    this.client,
    required this.encryptionService,
    required this.vault,
    this.localDb,
    this.syncEngine,
  });

  bool get _isOfflineFirst => localDb != null && syncEngine != null;

  /// Crea un nuevo proyecto cifrando nombre, descripción y color antes de persistir.
  Future<ProjectItem> createProject({
    required String name,
    String description = '',
    String colorHex = '#0284C7',
    ProjectStatus status = ProjectStatus.active,
  }) async {
    final userId = _requireUserId();

    final sensitiveData = {
      'name': name,
      'description': description,
      'color_hex': colorHex,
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
        'status': status.value,
        'created_at': nowIso,
        'updated_at': nowIso,
        'deleted_at': null,
      };

      await syncEngine!.saveLocalAndEnqueue(
        userId: userId,
        table: _table,
        row: row,
      );

      return ProjectItem.fromDecryptedMap(
        row: row,
        decryptedFields: sensitiveData,
      );
    }

    final supabase = _requireClient();
    final row = <String, dynamic>{
      'user_id': userId,
      'encrypted_data': payload.serialize(),
      'status': status.value,
    };

    final response = await supabase
        .from(_table)
        .insert(row)
        .select()
        .single();

    return ProjectItem.fromDecryptedMap(
      row: response,
      decryptedFields: sensitiveData,
    );
  }

  /// Obtiene los proyectos activos del usuario y los descifra localmente.
  Future<List<ProjectItem>> fetchProjects() async {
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

    final projects = <ProjectItem>[];
    Object? lastDecryptError;

    for (final row in rows) {
      try {
        final encryptedString = row['encrypted_data'] as String;
        final payload = EncryptedPayload.deserialize(encryptedString);
        final decryptedFields = await encryptionService.decryptJson(
          payload,
          vault.activeKey,
        );
        projects.add(ProjectItem.fromDecryptedMap(
          row: row,
          decryptedFields: decryptedFields,
        ));
      } catch (e) {
        lastDecryptError = e;
      }
    }

    if (rows.isNotEmpty && projects.isEmpty && lastDecryptError != null) {
      throw lastDecryptError;
    }

    return projects;
  }

  /// Actualiza un proyecto existente re-cifrando los campos confidenciales.
  Future<void> updateProject(ProjectItem project) async {
    final sensitiveData = project.toEncryptedFieldsMap();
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
        id: project.id,
      );
      final row = <String, dynamic>{
        ...?existing,
        'id': project.id,
        'user_id': existing?['user_id'] ?? userId,
        'encrypted_data': payload.serialize(),
        'status': project.status.value,
        'created_at':
            existing?['created_at'] ?? project.createdAt.toUtc().toIso8601String(),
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
      'status': project.status.value,
      'updated_at': nowIso,
    };

    await supabase.from(_table).update(updates).eq('id', project.id);
  }

  /// Cambia el estado operativo del proyecto directamente en el metadato en claro.
  Future<void> updateStatus(String projectId, ProjectStatus newStatus) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: projectId,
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
        .eq('id', projectId);
  }

  /// Elimina un proyecto de forma suave (soft delete).
  Future<void> softDeleteProject(String projectId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (_isOfflineFirst) {
      final userId = _requireUserId();
      final existing = await localDb!.getRowById(
        userId: userId,
        table: _table,
        id: projectId,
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
        .eq('id', projectId);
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
