import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../notifications/android_system_bridge.dart';

/// Operación pendiente almacenada en `sync_outbox.db`.
class OutboxOperation {
  final String table;
  final String recordId;
  final Map<String, dynamic> rowData;
  final String baseUpdatedAt; // `updated_at` previo conocido del servidor (para detectar conflictos en Notas)
  final int enqueuedAtMs;

  const OutboxOperation({
    required this.table,
    required this.recordId,
    required this.rowData,
    required this.baseUpdatedAt,
    required this.enqueuedAtMs,
  });

  String get compositeKey => '$table:$recordId';

  Map<String, dynamic> toJson() => {
        'table': table,
        'id': recordId,
        'row': rowData,
        'base_u': baseUpdatedAt,
        'ts': enqueuedAtMs,
      };

  factory OutboxOperation.fromJson(Map<String, dynamic> json) {
    final rawRow = json['row'];
    final parsedRow = rawRow is Map<String, dynamic>
        ? Map<String, dynamic>.from(rawRow)
        : (rawRow is Map
            ? rawRow.map((k, v) => MapEntry(k.toString(), v))
            : <String, dynamic>{});

    return OutboxOperation(
      table: json['table'] as String? ?? '',
      recordId: json['id'] as String? ?? '',
      rowData: parsedRow,
      baseUpdatedAt: json['base_u'] as String? ?? '',
      enqueuedAtMs: (json['ts'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Motor de Base de Datos Documental Local Atómica Cifrada (`.db`).
///
/// Características:
/// - Almacena en disco un archivo `.db` por tabla (`projects.db`, `tasks.db`,
///   `notes.db`, `calendar_events.db`, `finance_transactions.db`), además de
///   `sync_outbox.db` y `sync_meta.db`, aislados por `userId`.
/// - Las filas guardadas en disco conservan `encrypted_data` cifrada con AES-256-GCM
///   (Zero-Knowledge en reposo).
/// - Escritura atómica (`write to .tmp -> rename`) para evitar cualquier corrupción
///   ante apagados repentinos en Windows o Android.
class LocalDatabaseEngine {
  static const List<String> allTables = [
    'projects',
    'tasks',
    'notes',
    'calendar_events',
    'finance_transactions',
  ];

  final Directory? baseDirectoryOverride;
  String? _resolvedRootPath;

  // Caché en memoria por `<userId>:<tableName>` -> `<recordId, rowMap>`
  final Map<String, Map<String, Map<String, dynamic>>> _tableCache = {};
  final Map<String, Map<String, OutboxOperation>> _outboxCache = {};
  final Map<String, Map<String, dynamic>> _metaCache = {};

  // Cola secuencial de escritura por archivo para evitar condiciones de carrera en I/O
  Future<void> _writeLock = Future<void>.value();

  LocalDatabaseEngine({this.baseDirectoryOverride});

  /// Espera a que concluyan todas las escrituras atómicas pendientes en disco.
  Future<void> flushPendingWrites() => _writeLock;

  /// Resuelve el directorio raíz seguro donde viven las bases de datos `.db`.
  Future<Directory> _resolveUserDirectory(String userId) async {
    final cleanUser = userId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    if (baseDirectoryOverride != null) {
      final dir = Directory(
        '${baseDirectoryOverride!.path}${Platform.pathSeparator}$cleanUser',
      );
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }

    if (_resolvedRootPath == null) {
      if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
        final tempTestDir = await Directory.systemTemp.createTemp('life_os_test_db_');
        _resolvedRootPath = tempTestDir.path;
      } else if (!kIsWeb && Platform.isWindows) {
        final localAppData =
            Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
        _resolvedRootPath =
            '$localAppData${Platform.pathSeparator}LifeOS${Platform.pathSeparator}offline_db';
      } else if (!kIsWeb && Platform.isAndroid) {
        final androidDir =
            await AndroidSystemBridge.instance.getAppDataDirectory();
        final base = androidDir ?? Directory.systemTemp.path;
        _resolvedRootPath = '$base${Platform.pathSeparator}offline_db';
      } else {
        final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
        _resolvedRootPath =
            '$home${Platform.pathSeparator}.life_os${Platform.pathSeparator}offline_db';
      }
    }

    final userDir = Directory(
      '$_resolvedRootPath${Platform.pathSeparator}$cleanUser',
    );
    if (!await userDir.exists()) {
      await userDir.create(recursive: true);
    }
    return userDir;
  }

  Future<File> _tableFile(String userId, String table) async {
    final dir = await _resolveUserDirectory(userId);
    return File('${dir.path}${Platform.pathSeparator}$table.db');
  }

  Future<File> _outboxFile(String userId) async {
    final dir = await _resolveUserDirectory(userId);
    return File('${dir.path}${Platform.pathSeparator}sync_outbox.db');
  }

  Future<File> _metaFile(String userId) async {
    final dir = await _resolveUserDirectory(userId);
    return File('${dir.path}${Platform.pathSeparator}sync_meta.db');
  }

  Future<void> _atomicWriteJson(File targetFile, Object jsonPayload) {
    _writeLock = _writeLock.then((_) async {
      try {
        final encoded = jsonEncode(jsonPayload);
        final tmpFile = File('${targetFile.path}.tmp');
        await tmpFile.writeAsString(encoded, flush: true);
        if (await targetFile.exists()) {
          try {
            await tmpFile.rename(targetFile.path);
          } catch (_) {
            // En algunos sistemas de archivos de Windows si rename sobre archivo existente falla:
            await targetFile.writeAsString(encoded, flush: true);
            if (await tmpFile.exists()) {
              await tmpFile.delete();
            }
          }
        } else {
          await tmpFile.rename(targetFile.path);
        }
      } catch (_) {}
    });
    return _writeLock;
  }

  // ===========================================================================
  // Operaciones CRUD sobre Tablas Locales (`.db`)
  // ===========================================================================

  Future<Map<String, Map<String, dynamic>>> _ensureTableLoaded(
    String userId,
    String table,
  ) async {
    final cacheKey = '$userId:$table';
    final existing = _tableCache[cacheKey];
    if (existing != null) return existing;

    final file = await _tableFile(userId, table);
    final loaded = <String, Map<String, dynamic>>{};

    if (await file.exists()) {
      try {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          final decoded = jsonDecode(content);
          if (decoded is Map) {
            final rowsList = decoded['rows'];
            if (rowsList is List) {
              for (final item in rowsList) {
                if (item is Map) {
                  final rowMap =
                      item.map((k, v) => MapEntry(k.toString(), v));
                  final id = rowMap['id']?.toString();
                  if (id != null && id.isNotEmpty) {
                    loaded[id] = rowMap;
                  }
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    _tableCache[cacheKey] = loaded;
    return loaded;
  }

  Future<void> _persistTable(String userId, String table) async {
    final cacheKey = '$userId:$table';
    final map = _tableCache[cacheKey] ?? const {};
    final file = await _tableFile(userId, table);
    await _atomicWriteJson(file, {
      'schema': 1,
      'table': table,
      'rows': map.values.toList(),
    });
  }

  /// Obtiene todas las filas activas (`deleted_at == null`) de una tabla local.
  Future<List<Map<String, dynamic>>> getActiveRows({
    required String userId,
    required String table,
  }) async {
    final map = await _ensureTableLoaded(userId, table);
    return map.values
        .where((row) => row['deleted_at'] == null)
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  /// Obtiene una fila específica por `id` (incluso si tiene `deleted_at`).
  Future<Map<String, dynamic>?> getRowById({
    required String userId,
    required String table,
    required String id,
  }) async {
    final map = await _ensureTableLoaded(userId, table);
    final row = map[id];
    return row != null ? Map<String, dynamic>.from(row) : null;
  }

  /// Inserta o actualiza una fila local en `<tableName>.db`.
  Future<void> upsertLocalRow({
    required String userId,
    required String table,
    required Map<String, dynamic> row,
  }) async {
    final id = row['id']?.toString();
    if (id == null || id.isEmpty) {
      throw ArgumentError('La fila local debe incluir un UUID en "id".');
    }
    final map = await _ensureTableLoaded(userId, table);
    map[id] = Map<String, dynamic>.from(row);
    await _persistTable(userId, table);
  }

  /// Inserta o actualiza un lote de filas provenientes de Supabase en una sola escritura atómica.
  Future<void> upsertLocalBatch({
    required String userId,
    required String table,
    required List<Map<String, dynamic>> rows,
  }) async {
    final map = await _ensureTableLoaded(userId, table);
    for (final r in rows) {
      final id = r['id']?.toString();
      if (id == null || id.isEmpty) continue;
      map[id] = Map<String, dynamic>.from(r);
    }
    await _persistTable(userId, table);
  }

  /// Indica si una tabla ya fue sincronizada inicialmente desde la nube al menos una vez.
  Future<bool> isTableHydrated({
    required String userId,
    required String table,
  }) async {
    final meta = await _ensureMetaLoaded(userId);
    final hydratedMap = meta['hydrated_tables'];
    if (hydratedMap is Map) {
      return hydratedMap[table] == true;
    }
    return false;
  }

  Future<void> markTableHydrated({
    required String userId,
    required String table,
    String? lastPulledAtIso,
  }) async {
    final meta = await _ensureMetaLoaded(userId);
    final hydrated = <String, dynamic>{
      if (meta['hydrated_tables'] is Map)
        ...(meta['hydrated_tables'] as Map)
            .map((k, v) => MapEntry(k.toString(), v)),
      table: true,
    };
    meta['hydrated_tables'] = hydrated;

    if (lastPulledAtIso != null) {
      final cursors = <String, dynamic>{
        if (meta['cursors'] is Map)
          ...(meta['cursors'] as Map)
              .map((k, v) => MapEntry(k.toString(), v)),
        table: lastPulledAtIso,
      };
      meta['cursors'] = cursors;
    }

    await _persistMeta(userId);
  }

  Future<String?> getLastPulledCursor({
    required String userId,
    required String table,
  }) async {
    final meta = await _ensureMetaLoaded(userId);
    final cursors = meta['cursors'];
    if (cursors is Map) {
      return cursors[table]?.toString();
    }
    return null;
  }

  // ===========================================================================
  // Cola Transaccional Persistente (`sync_outbox.db`) con Coalescing
  // ===========================================================================

  Future<Map<String, OutboxOperation>> _ensureOutboxLoaded(
    String userId,
  ) async {
    final existing = _outboxCache[userId];
    if (existing != null) return existing;

    final file = await _outboxFile(userId);
    final loaded = <String, OutboxOperation>{};

    if (await file.exists()) {
      try {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          final decoded = jsonDecode(content);
          if (decoded is Map && decoded['ops'] is List) {
            for (final item in (decoded['ops'] as List)) {
              if (item is Map) {
                final op = OutboxOperation.fromJson(
                  item.map((k, v) => MapEntry(k.toString(), v)),
                );
                if (op.table.isNotEmpty && op.recordId.isNotEmpty) {
                  loaded[op.compositeKey] = op;
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    _outboxCache[userId] = loaded;
    return loaded;
  }

  Future<void> _persistOutbox(String userId) async {
    final map = _outboxCache[userId] ?? const {};
    final file = await _outboxFile(userId);
    await _atomicWriteJson(file, {
      'schema': 1,
      'ops': map.values.map((e) => e.toJson()).toList(),
    });
  }

  /// Encola o fusiona (coalesce) una mutación pendiente para un `UUID`.
  /// Si ya había una operación pendiente para ese mismo `table:recordId`,
  /// conserva el `baseUpdatedAt` original para detectar conflictos al reconectar.
  Future<void> enqueueOutboxOperation({
    required String userId,
    required String table,
    required String recordId,
    required Map<String, dynamic> rowData,
    required String previousServerUpdatedAt,
  }) async {
    final outbox = await _ensureOutboxLoaded(userId);
    final key = '$table:$recordId';
    final existing = outbox[key];

    final cleanRow = Map<String, dynamic>.from(rowData)..remove('_sync_status');

    outbox[key] = OutboxOperation(
      table: table,
      recordId: recordId,
      rowData: cleanRow,
      baseUpdatedAt: existing?.baseUpdatedAt ?? previousServerUpdatedAt,
      enqueuedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persistOutbox(userId);
  }

  Future<List<OutboxOperation>> getPendingOutboxOperations(
    String userId,
  ) async {
    final outbox = await _ensureOutboxLoaded(userId);
    final list = outbox.values.toList();
    // Orden jerárquico estricto: `projects` siempre primero para respetar FK `project_id`
    list.sort((a, b) {
      final aPrio = a.table == 'projects' ? 0 : 1;
      final bPrio = b.table == 'projects' ? 0 : 1;
      if (aPrio != bPrio) return aPrio.compareTo(bPrio);
      return a.enqueuedAtMs.compareTo(b.enqueuedAtMs);
    });
    return list;
  }

  Future<OutboxOperation?> getPendingOperation({
    required String userId,
    required String table,
    required String recordId,
  }) async {
    final outbox = await _ensureOutboxLoaded(userId);
    return outbox['$table:$recordId'];
  }

  Future<void> removeOutboxOperation({
    required String userId,
    required String table,
    required String recordId,
  }) async {
    final outbox = await _ensureOutboxLoaded(userId);
    if (outbox.remove('$table:$recordId') != null) {
      await _persistOutbox(userId);
    }
  }

  Future<int> getPendingOutboxCount(String userId) async {
    final outbox = await _ensureOutboxLoaded(userId);
    return outbox.length;
  }

  Future<Map<String, dynamic>> _ensureMetaLoaded(String userId) async {
    final existing = _metaCache[userId];
    if (existing != null) return existing;

    final file = await _metaFile(userId);
    Map<String, dynamic> loaded = {};
    if (await file.exists()) {
      try {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            loaded = decoded.map((k, v) => MapEntry(k.toString(), v));
          }
        }
      } catch (_) {}
    }
    _metaCache[userId] = loaded;
    return loaded;
  }

  Future<void> _persistMeta(String userId) async {
    final meta = _metaCache[userId] ?? const {};
    final file = await _metaFile(userId);
    await _atomicWriteJson(file, meta);
  }
}
