import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/core/crypto/crypto.dart';
import 'package:life_os/core/offline/local_database_engine.dart';
import 'package:life_os/core/offline/network_status_service.dart';
import 'package:life_os/core/offline/offline_sync_engine.dart';
import 'package:life_os/features/calendar/data/calendar_repository.dart';
import 'package:life_os/features/finance/data/finance_repository.dart';
import 'package:life_os/features/finance/domain/finance_transaction_item.dart';
import 'package:life_os/features/notes/data/note_repository.dart';
import 'package:life_os/features/projects/data/project_repository.dart';
import 'package:life_os/features/tasks/data/task_repository.dart';
import 'package:life_os/features/tasks/domain/task_item.dart';

/// Nube simulada en memoria que emula las 5 tablas PostgreSQL de Supabase
/// con registro del orden exacto de operaciones `UPSERT` para verificar FKs.
class FakeCloudTableGateway implements CloudTableGateway {
  bool online = true;
  final List<String> upsertOrderLog = [];
  final Map<String, Map<String, Map<String, dynamic>>> tables = {
    'projects': {},
    'tasks': {},
    'notes': {},
    'calendar_events': {},
    'finance_transactions': {},
  };

  @override
  bool get isConfigured => true;

  @override
  Future<Map<String, dynamic>> upsertRow(
    String table,
    Map<String, dynamic> row,
  ) async {
    if (!online) {
      throw const SocketException('Simulated offline network error');
    }
    final id = row['id'] as String;
    final copy = Map<String, dynamic>.from(row);
    tables[table]![id] = copy;
    upsertOrderLog.add('$table:$id');
    return Map<String, dynamic>.from(copy);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchRows(
    String table, {
    String? updatedSinceIso,
  }) async {
    if (!online) {
      throw const SocketException('Simulated offline network error');
    }
    final map = tables[table] ?? {};
    var rows = map.values.map((r) => Map<String, dynamic>.from(r)).toList();

    if (updatedSinceIso != null && updatedSinceIso.isNotEmpty) {
      rows = rows.where((r) {
        final u = r['updated_at']?.toString() ?? '';
        return u.compareTo(updatedSinceIso) >= 0;
      }).toList();
      rows.sort((a, b) => (a['updated_at']?.toString() ?? '')
          .compareTo(b['updated_at']?.toString() ?? ''));
    } else {
      rows = rows.where((r) => r['deleted_at'] == null).toList();
    }
    return rows;
  }
}

void main() {
  group('Offline-First Mode & Bidirectional Sync Engine Tests', () {
    const userId = 'user-offline-e2ee-001';
    late EncryptionService encryption;
    late SecretKey sharedMasterKey;
    late Directory tempDirA;
    late Directory tempDirB;

    setUp(() async {
      encryption = EncryptionService();
      sharedMasterKey = await AesGcm.with256bits().newSecretKey();
      tempDirA = await Directory.systemTemp.createTemp('life_os_dev_a_');
      tempDirB = await Directory.systemTemp.createTemp('life_os_dev_b_');
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      try {
        if (await tempDirA.exists()) {
          await tempDirA.delete(recursive: true);
        }
      } catch (_) {}
      try {
        if (await tempDirB.exists()) {
          await tempDirB.delete(recursive: true);
        }
      } catch (_) {}
    });

    test(
        '1. Crea Proyecto, Tarea vinculada, Nota, Evento y Finanza 100% OFFLINE en archivos .db cifrados (Zero-Knowledge) y sincroniza en orden FK al reconectar',
        () async {
      final cloud = FakeCloudTableGateway()..online = false;
      bool probeOnline = false;
      final net = NetworkStatusService(customProbe: () async => probeOnline);
      await net.checkConnectivity();

      final vault = KeyVaultService();
      vault.setActiveKey(
        sharedMasterKey,
        userId: userId,
        userEmail: 'dylan@lifeos.local',
      );

      final localDb = LocalDatabaseEngine(baseDirectoryOverride: tempDirA);
      final syncEngine = OfflineSyncEngine(
        localDb: localDb,
        cloud: cloud,
        network: net,
        encryptionService: encryption,
        vault: vault,
      );
      addTearDown(() {
        syncEngine.dispose();
        net.dispose();
      });

      final projectRepo = ProjectRepository(
        encryptionService: encryption,
        vault: vault,
        localDb: localDb,
        syncEngine: syncEngine,
      );
      final taskRepo = TaskRepository(
        encryptionService: encryption,
        vault: vault,
        localDb: localDb,
        syncEngine: syncEngine,
      );
      final noteRepo = NoteRepository(
        encryptionService: encryption,
        vault: vault,
        localDb: localDb,
        syncEngine: syncEngine,
      );
      final calendarRepo = CalendarRepository(
        encryptionService: encryption,
        vault: vault,
        localDb: localDb,
        syncEngine: syncEngine,
      );
      final financeRepo = FinanceRepository(
        encryptionService: encryption,
        vault: vault,
        localDb: localDb,
        syncEngine: syncEngine,
      );

      // Crear primero una tarea y luego un proyecto + otra tarea vinculada mientras estamos 100% offline
      final standaloneTask = await taskRepo.createTask(
        title: 'Comprar suplementos secreto',
        notes: 'Magnesio y Omega 3',
        priority: 3,
      );
      final createdProject = await projectRepo.createProject(
        name: 'Arquitectura Offline Life-OS',
        description: 'Persistencia híbrida E2EE',
      );
      final linkedTask = await taskRepo.createTask(
        title: 'Probar cola Outbox',
        projectId: createdProject.id,
      );
      // Editar la tarea offline dos veces -> debe fusionarse (coalescing) en 1 sola operación en Outbox
      await taskRepo.updateStatus(standaloneTask.id, TaskStatus.done);

      final createdNote = await noteRepo.createNote(
        title: 'Clave WiFi Hotel Secreta',
        content: 'SuperSecretWifi2026!',
        projectId: createdProject.id,
        isPinned: true,
      );
      await calendarRepo.createEvent(
        title: 'Vuelo sin conexión',
        startTime: DateTime.utc(2026, 12, 20, 14, 0),
        endTime: DateTime.utc(2026, 12, 20, 17, 0),
      );
      await financeRepo.createTransaction(
        type: TransactionType.expense,
        amount: 48.75,
        transactionDate: DateTime.utc(2026, 12, 15, 12, 0),
        category: 'Viajes',
        notes: 'Taxi aeropuerto privado',
      );

      // Verificar que la nube sigue vacía (estamos offline) y hay 6 registros únicos en Outbox
      expect(cloud.tables['projects']!, isEmpty);
      expect(cloud.tables['tasks']!, isEmpty);
      expect(await localDb.getPendingOutboxCount(userId), equals(6));

      // Verificar lectura local instantánea y descifrada mientras seguimos 100% OFFLINE
      final offlineProjects = await projectRepo.fetchProjects();
      final offlineTasks = await taskRepo.fetchTasks();
      final offlineNotes = await noteRepo.fetchNotes();
      final offlineEvents = await calendarRepo.fetchEvents();
      final offlineFinances = await financeRepo.fetchTransactions();

      expect(offlineProjects.single.name, 'Arquitectura Offline Life-OS');
      expect(offlineTasks.length, 2);
      expect(
        offlineTasks.firstWhere((t) => t.id == standaloneTask.id).status,
        TaskStatus.done,
      );
      expect(
        offlineTasks.firstWhere((t) => t.id == linkedTask.id).projectId,
        createdProject.id,
      );
      expect(offlineNotes.single.title, 'Clave WiFi Hotel Secreta');
      expect(offlineEvents.single.title, 'Vuelo sin conexión');
      expect(offlineFinances.single.amount, 48.75);

      // Verificar Zero-Knowledge en reposo sobre los archivos .db en disco
      final notesDbFile =
          File('${tempDirA.path}${Platform.pathSeparator}$userId${Platform.pathSeparator}notes.db');
      final financesDbFile = File(
          '${tempDirA.path}${Platform.pathSeparator}$userId${Platform.pathSeparator}finance_transactions.db');
      expect(await notesDbFile.exists(), isTrue);
      expect(await financesDbFile.exists(), isTrue);

      final rawNotesDisk = await notesDbFile.readAsString();
      final rawFinancesDisk = await financesDbFile.readAsString();
      expect(rawNotesDisk.contains('Clave WiFi Hotel Secreta'), isFalse);
      expect(rawNotesDisk.contains('SuperSecretWifi2026!'), isFalse);
      expect(rawFinancesDisk.contains('48.75'), isFalse);
      expect(rawFinancesDisk.contains('Taxi aeropuerto privado'), isFalse);

      // Simular frío reinicio de la app (nueva instancia de LocalDatabaseEngine leyendo del disco)
      final restartedLocalDb =
          LocalDatabaseEngine(baseDirectoryOverride: tempDirA);
      expect(await restartedLocalDb.getPendingOutboxCount(userId), equals(6));

      // Reconectar a internet: `projects` DEBE subirse antes que `tasks` y `notes`
      cloud.online = true;
      probeOnline = true;
      await syncEngine.syncAll(userId);

      expect(await localDb.getPendingOutboxCount(userId), equals(0));
      expect(cloud.tables['projects']!.length, 1);
      expect(cloud.tables['tasks']!.length, 2);
      expect(cloud.tables['notes']!.length, 1);
      expect(cloud.tables['calendar_events']!.length, 1);
      expect(cloud.tables['finance_transactions']!.length, 1);

      // Verificar orden jerárquico FK: el primer UPSERT enviado fue `projects:<createdProject.id>`
      expect(
        cloud.upsertOrderLog.first,
        equals('projects:${createdProject.id}'),
      );
      expect(
        cloud.tables[' notes'.trim()]![createdNote.id]!['project_id'],
        equals(createdProject.id),
      );
    });

    test(
        '2. Resolución de conflictos en Notas entre Celular (Dispositivo A) y Laptop (Dispositivo B): crea automáticamente "(Copia en conflicto)" sin perder texto',
        () async {
      final cloud = FakeCloudTableGateway()..online = true;

      // Configurar Dispositivo A (Celular)
      bool onlineA = true;
      final netA = NetworkStatusService(customProbe: () async => onlineA);
      final vaultA = KeyVaultService()
        ..setActiveKey(sharedMasterKey, userId: userId);
      final dbA = LocalDatabaseEngine(baseDirectoryOverride: tempDirA);
      final syncA = OfflineSyncEngine(
        localDb: dbA,
        cloud: cloud,
        network: netA,
        encryptionService: encryption,
        vault: vaultA,
      );
      final notesRepoA = NoteRepository(
        encryptionService: encryption,
        vault: vaultA,
        localDb: dbA,
        syncEngine: syncA,
      );

      // Configurar Dispositivo B (Laptop)
      bool onlineB = true;
      final netB = NetworkStatusService(customProbe: () async => onlineB);
      final vaultB = KeyVaultService()
        ..setActiveKey(sharedMasterKey, userId: userId);
      final dbB = LocalDatabaseEngine(baseDirectoryOverride: tempDirB);
      final syncB = OfflineSyncEngine(
        localDb: dbB,
        cloud: cloud,
        network: netB,
        encryptionService: encryption,
        vault: vaultB,
      );
      final notesRepoB = NoteRepository(
        encryptionService: encryption,
        vault: vaultB,
        localDb: dbB,
        syncEngine: syncB,
      );

      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
        netA.dispose();
        netB.dispose();
      });

      // 1. Dispositivo A crea una nota estando online y sincroniza con Supabase
      final initialNote = await notesRepoA.createNote(
        title: 'Ideas Tesis IA',
        content: 'Borrador inicial compartido.',
      );
      await syncA.syncAll(userId);
      expect(cloud.tables['notes']!.containsKey(initialNote.id), isTrue);

      // 2. Dispositivo B descarga la nota estando online
      await syncB.syncAll(userId);
      final notesOnB = await notesRepoB.fetchNotes();
      expect(notesOnB.single.content, 'Borrador inicial compartido.');

      // 3. AMBOS dispositivos quedan sin internet (Modo Avión)
      onlineA = false;
      onlineB = false;
      await netA.checkConnectivity();
      await netB.checkConnectivity();
      cloud.online = false;

      // Dispositivo A edita la nota offline primero
      await notesRepoA.updateNote(
        initialNote.copyWith(
          content: 'Párrafo escrito en el avión desde el Celular A.',
        ),
      );

      // Pequeña pausa para garantizar timestamp estrictamente posterior en Laptop B
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Dispositivo B edita LA MISMA nota offline con otro texto distinto
      await notesRepoB.updateNote(
        notesOnB.single.copyWith(
          content: 'Análisis extenso escrito sin WiFi en la Laptop B.',
        ),
      );

      // 4. Vuelve el internet: primero sincroniza Celular A y luego Laptop B
      cloud.online = true;
      onlineA = true;
      onlineB = true;
      await netA.checkConnectivity();
      await syncA.syncAll(userId);

      await netB.checkConnectivity();
      await syncB.syncAll(userId);

      // Y Celular A recibe la fusión final
      await syncA.syncAll(userId);

      final finalNotesOnB = await notesRepoB.fetchNotes();
      final finalNotesOnA = await notesRepoA.fetchNotes();

      expect(finalNotesOnB.length, equals(2));
      expect(finalNotesOnA.length, equals(2));

      final primaryNote = finalNotesOnA.firstWhere(
        (n) => !n.title.contains('(Copia en conflicto)'),
      );
      final conflictCopyNote = finalNotesOnA.firstWhere(
        (n) => n.title.contains('(Copia en conflicto)'),
      );

      expect(primaryNote.title, equals('Ideas Tesis IA'));
      expect(
        primaryNote.content,
        equals('Análisis extenso escrito sin WiFi en la Laptop B.'),
      );

      expect(
        conflictCopyNote.title,
        equals('Ideas Tesis IA (Copia en conflicto)'),
      );
      expect(
        conflictCopyNote.content,
        equals('Párrafo escrito en el avión desde el Celular A.'),
      );
    });

    test(
        '3. Propaga borrados suaves (soft-delete deleted_at != null) entre dispositivos al sincronizar incrementalmente',
        () async {
      final cloud = FakeCloudTableGateway()..online = true;

      final netA = NetworkStatusService(customProbe: () async => true);
      final vaultA = KeyVaultService()
        ..setActiveKey(sharedMasterKey, userId: userId);
      final dbA = LocalDatabaseEngine(baseDirectoryOverride: tempDirA);
      final syncA = OfflineSyncEngine(
        localDb: dbA,
        cloud: cloud,
        network: netA,
        encryptionService: encryption,
        vault: vaultA,
      );
      final taskRepoA = TaskRepository(
        encryptionService: encryption,
        vault: vaultA,
        localDb: dbA,
        syncEngine: syncA,
      );

      final netB = NetworkStatusService(customProbe: () async => true);
      final vaultB = KeyVaultService()
        ..setActiveKey(sharedMasterKey, userId: userId);
      final dbB = LocalDatabaseEngine(baseDirectoryOverride: tempDirB);
      final syncB = OfflineSyncEngine(
        localDb: dbB,
        cloud: cloud,
        network: netB,
        encryptionService: encryption,
        vault: vaultB,
      );
      final taskRepoB = TaskRepository(
        encryptionService: encryption,
        vault: vaultB,
        localDb: dbB,
        syncEngine: syncB,
      );

      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
        netA.dispose();
        netB.dispose();
      });

      // Dispositivo A crea 2 tareas y sincroniza
      final t1 = await taskRepoA.createTask(title: 'Tarea temporal 1');
      final t2 = await taskRepoA.createTask(title: 'Tarea permanente 2');
      await syncA.syncAll(userId);

      // Dispositivo B las descarga
      await syncB.syncAll(userId);
      expect((await taskRepoB.fetchTasks()).length, equals(2));

      // Dispositivo A elimina suavemente t1
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await taskRepoA.softDeleteTask(t1.id);
      await syncA.syncAll(userId);

      // Dispositivo B ejecuta PULL incremental y t1 desaparece de sus tareas activas
      await syncB.syncAll(userId);
      final remainingOnB = await taskRepoB.fetchTasks();
      expect(remainingOnB.length, equals(1));
      expect(remainingOnB.single.id, equals(t2.id));
    });
  });
}
