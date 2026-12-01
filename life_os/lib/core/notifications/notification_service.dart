import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/calendar/domain/calendar_event_item.dart';
import '../../features/calendar/presentation/calendar_provider.dart';
import '../../features/settings/presentation/settings_provider.dart';
import '../../features/tasks/domain/task_item.dart';
import '../../features/tasks/presentation/tasks_provider.dart';
import '../providers/crypto_providers.dart';
import 'android_system_bridge.dart';

/// Tipo de origen de un recordatorio programado.
enum ReminderKind {
  task,
  dailyRoutine,
  calendarEvent,
  dailySummary,
}

/// Representa un recordatorio o alarma programado localmente en el dispositivo.
class ScheduledReminder {
  final int notificationId;
  final String entityKey;
  final ReminderKind kind;
  final String title;
  final String body;
  final DateTime scheduledAt;
  final String signature;
  final bool isAlarm;
  final bool repeatIfPending;
  final int repeatIntervalMinutes;

  const ScheduledReminder({
    required this.notificationId,
    required this.entityKey,
    required this.kind,
    required this.title,
    required this.body,
    required this.scheduledAt,
    required this.signature,
    this.isAlarm = false,
    this.repeatIfPending = false,
    this.repeatIntervalMinutes = 0,
  });
}

/// Evento emitido cuando llega la fecha y hora de un recordatorio o alarma.
class TriggeredNotification {
  final int notificationId;
  final String entityKey;
  final ReminderKind kind;
  final String title;
  final String body;
  final DateTime triggeredAt;
  final String tone;
  final bool isAlarm;
  final bool isRepeatReminder;

  const TriggeredNotification({
    required this.notificationId,
    required this.entityKey,
    required this.kind,
    required this.title,
    required this.body,
    required this.triggeredAt,
    required this.tone,
    this.isAlarm = false,
    this.isRepeatReminder = false,
  });
}

/// Servicio Multiplataforma de Notificaciones del Sistema, Alarmas y Repetición
/// Anti-Distracción (Fase 5 - E1 + Horario Diario).
///
/// Garantías:
/// 1. Deduplicación estricta mediante firmas deterministas.
/// 2. Cancelación inmediata cuando una tarea o actividad del horario se marca como completada.
/// 3. Soporte de **Alarma Sonora (`isAlarm: true`)** con sonido de alarma del sistema.
/// 4. Soporte de **Repetición Persistente (`repeatIfPending: true`)**: si la tarea sigue
///    sin completarse, vuelve a lanzar la notificación cada `repeatIntervalMinutes`
///    hasta que el usuario la marque como completada.
class NotificationService {
  final Map<String, ScheduledReminder> _scheduled = {};
  final Map<String, Timer> _timers = {};
  final Set<String> _firedSignatures = {};
  final List<TriggeredNotification> _triggeredHistory = [];
  final StreamController<TriggeredNotification> _controller =
      StreamController<TriggeredNotification>.broadcast();

  bool _enabled = true;
  String _tone = 'default';
  final DateTime Function() _nowProvider;
  final void Function(TriggeredNotification)? onNotificationTriggered;

  NotificationService({
    DateTime Function()? nowProvider,
    this.onNotificationTriggered,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  /// Flujo reactivo de notificaciones/alarmas disparadas para mostrar alertas en la UI / OS.
  Stream<TriggeredNotification> get onNotificationStream => _controller.stream;

  /// Lista inmutable de recordatorios actualmente pendientes de disparo.
  List<ScheduledReminder> get scheduledReminders =>
      List.unmodifiable(_scheduled.values);

  /// Historial de notificaciones disparadas durante la sesión.
  List<TriggeredNotification> get triggeredHistory =>
      List.unmodifiable(_triggeredHistory);

  bool get isEnabled => _enabled;
  String get currentTone => _tone;

  /// Genera un ID entero positivo determinista de 31 bits a partir de una clave única.
  static int computeDeterministicId(String key) {
    int hash = 0x811c9dc5;
    for (int i = 0; i < key.length; i++) {
      hash ^= key.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash == 0 ? 1 : hash;
  }

  /// Actualiza la configuración global de notificaciones desde Ajustes (F1 Parte 2).
  void configure({
    required bool enabled,
    required String tone,
  }) {
    _tone = tone;
    if (_enabled != enabled) {
      _enabled = enabled;
      if (!_enabled) {
        cancelAll();
      }
    }
  }

  /// Programa o actualiza un recordatorio individual evitando duplicados.
  /// Retorna `true` si el recordatorio quedó programado, o `false` si fue omitido.
  bool scheduleReminder({
    required String entityKey,
    required ReminderKind kind,
    required String title,
    required String body,
    required DateTime scheduledAt,
    bool isAlarm = false,
    bool repeatIfPending = false,
    int repeatIntervalMinutes = 0,
    Duration? customRepeatDelay,
  }) {
    if (!_enabled) {
      cancelReminder(entityKey);
      return false;
    }

    final now = _nowProvider();
    DateTime effectiveTarget = scheduledAt;

    // Si la fecha original ya pasó PERO tiene "Repetir si sigue pendiente" activo,
    // calculamos el siguiente ciclo futuro (scheduledAt + N * intervalo).
    if (!effectiveTarget.isAfter(now)) {
      if (repeatIfPending && repeatIntervalMinutes > 0) {
        final intervalMs = repeatIntervalMinutes * 60 * 1000;
        final elapsedMs =
            now.millisecondsSinceEpoch - effectiveTarget.millisecondsSinceEpoch;
        final cycles = (elapsedMs ~/ intervalMs) + 1;
        effectiveTarget = DateTime.fromMillisecondsSinceEpoch(
          effectiveTarget.millisecondsSinceEpoch + (cycles * intervalMs),
        );
      } else {
        cancelReminder(entityKey);
        return false;
      }
    }

    final signature =
        '$entityKey|${effectiveTarget.toUtc().toIso8601String()}|$title|$body|$isAlarm|$repeatIfPending|$repeatIntervalMinutes';

    // Si ya se disparó exactamente esta instancia y no es repetitiva, no duplicar
    if (!repeatIfPending && _firedSignatures.contains(signature)) {
      return false;
    }

    // Si ya está programado con exactamente la misma firma, conservar el timer actual sin duplicar
    final existing = _scheduled[entityKey];
    if (existing != null && existing.signature == signature) {
      return true;
    }

    // Si existía con otra fecha o título, cancelar el anterior antes de reprogramar
    cancelReminder(entityKey);

    final notificationId = computeDeterministicId(entityKey);
    final reminder = ScheduledReminder(
      notificationId: notificationId,
      entityKey: entityKey,
      kind: kind,
      title: title,
      body: body,
      scheduledAt: effectiveTarget,
      signature: signature,
      isAlarm: isAlarm,
      repeatIfPending: repeatIfPending,
      repeatIntervalMinutes: repeatIntervalMinutes,
    );

    _scheduled[entityKey] = reminder;
    final delay = customRepeatDelay ?? effectiveTarget.difference(now);
    _timers[entityKey] = Timer(delay, () {
      _fireReminder(entityKey);
    });

    final effectiveTone = isAlarm ? 'alarm' : _tone;

    // Programar también en el AlarmManager del sistema Android para que suene incluso en segundo plano
    AndroidSystemBridge.instance
        .scheduleSystemReminder(
          notificationId: notificationId,
          title: title,
          body: body,
          scheduledAt: effectiveTarget,
          tone: effectiveTone,
        )
        .ignore();

    return true;
  }

  /// Sincroniza la lista completa de tareas y actividades del Horario Diario:
  /// - Cancela tareas completadas hoy, canceladas, eliminadas o con avisos desactivados.
  /// - Programa alarmas, notificaciones puntuales y ciclos de repetición cada X min/h.
  void syncTaskReminders(List<TaskItem> tasks) {
    if (!_enabled) {
      cancelByKind(ReminderKind.task);
      cancelByKind(ReminderKind.dailyRoutine);
      return;
    }

    final now = _nowProvider();
    final activeKeys = <String>{};

    for (final task in tasks) {
      final key = 'task:${task.id}';
      final isDoneToday = task.isCompletedOnDate(now);
      final isCancelled = task.status == TaskStatus.cancelled;
      final wantsAlert = task.notificationEnabled || task.alarmEnabled;

      if (task.deletedAt != null || isCancelled || isDoneToday || !wantsAlert) {
        cancelReminder(key);
        continue;
      }

      DateTime? targetDateTime;
      if (task.isDailyRoutine) {
        // Para actividades del Horario Diario: calcular la ocurrencia de hoy (o el próximo día activo)
        for (int offset = 0; offset < 7; offset++) {
          final candidateDay = now.add(Duration(days: offset));
          if (!task.appliesToWeekday(candidateDay.weekday)) continue;

          final candidateTime = DateTime(
            candidateDay.year,
            candidateDay.month,
            candidateDay.day,
            task.scheduledHour,
            task.scheduledMinute,
          );

          if (offset == 0) {
            // Hoy: si aún no llega la hora, o si tiene repetición activa si no se ha completado
            if (candidateTime.isAfter(now) ||
                (task.repeatIfPending && task.repeatIntervalMinutes > 0)) {
              targetDateTime = candidateTime;
              break;
            }
          } else {
            targetDateTime = candidateTime;
            break;
          }
        }
      } else {
        targetDateTime = task.dueDate;
      }

      if (targetDateTime != null) {
        final prefix = task.alarmEnabled
            ? '🔊 ALARMA'
            : (task.isDailyRoutine ? '⏰ Horario Diario' : 'Recordatorio de Tarea');
        final repeatSuffix = task.repeatIfPending
            ? ' (Se repite cada ${task.formattedRepeatInterval} hasta completarla)'
            : '';

        final scheduled = scheduleReminder(
          entityKey: key,
          kind: task.isDailyRoutine
              ? ReminderKind.dailyRoutine
              : ReminderKind.task,
          title: '$prefix: ${task.title}',
          body: (task.notes.isNotEmpty
                  ? task.notes
                  : 'Tienes esta actividad pendiente en Life-OS.') +
              repeatSuffix,
          scheduledAt: targetDateTime,
          isAlarm: task.alarmEnabled,
          repeatIfPending: task.repeatIfPending,
          repeatIntervalMinutes: task.repeatIntervalMinutes,
        );
        if (scheduled) {
          activeKeys.add(key);
        }
      } else {
        cancelReminder(key);
      }
    }

    // Cancelar recordatorios de tareas que hayan sido eliminadas o completadas
    final staleKeys = _scheduled.values
        .where((r) =>
            (r.kind == ReminderKind.task ||
                r.kind == ReminderKind.dailyRoutine) &&
            !activeKeys.contains(r.entityKey))
        .map((r) => r.entityKey)
        .toList();

    for (final k in staleKeys) {
      cancelReminder(k);
    }
  }

  /// Sincroniza la lista de eventos de calendario con los recordatorios activos.
  void syncCalendarReminders(List<CalendarEventItem> events) {
    if (!_enabled) {
      cancelByKind(ReminderKind.calendarEvent);
      return;
    }

    final activeKeys = <String>{};

    for (final event in events) {
      final key = 'event:${event.id}';
      if (event.deletedAt == null) {
        final scheduled = scheduleReminder(
          entityKey: key,
          kind: ReminderKind.calendarEvent,
          title: 'Evento: ${event.title}',
          body: event.location.isNotEmpty
              ? 'Ubicación: ${event.location}'
              : (event.description.isNotEmpty
                  ? event.description
                  : 'Tu evento programado está por comenzar.'),
          scheduledAt: event.startTime,
        );
        if (scheduled) {
          activeKeys.add(key);
        }
      } else {
        cancelReminder(key);
      }
    }

    final staleKeys = _scheduled.values
        .where((r) =>
            r.kind == ReminderKind.calendarEvent &&
            !activeKeys.contains(r.entityKey))
        .map((r) => r.entityKey)
        .toList();

    for (final k in staleKeys) {
      cancelReminder(k);
    }
  }

  /// Programa el aviso de resumen diario a la hora configurada por el usuario en Ajustes.
  bool scheduleDailySummary({
    required int hour,
    required int minute,
    required int pendingTasksCount,
  }) {
    const key = 'daily:summary';
    if (!_enabled) {
      cancelReminder(key);
      return false;
    }

    final now = _nowProvider();
    var target = DateTime(now.year, now.month, now.day, hour, minute);
    if (!target.isAfter(now)) {
      target = target.add(const Duration(days: 1));
    }

    return scheduleReminder(
      entityKey: key,
      kind: ReminderKind.dailySummary,
      title: 'Resumen Diario de Life-OS',
      body: pendingTasksCount > 0
          ? 'Tienes $pendingTasksCount tareas pendientes en tu bóveda para hoy.'
          : 'No tienes tareas pendientes acumuladas. ¡Excelente día!',
      scheduledAt: target,
    );
  }

  /// Dispara inmediatamente una notificación de prueba (para verificar tono y alerta desde Ajustes).
  TriggeredNotification triggerTestNotification() {
    final notification = TriggeredNotification(
      notificationId: computeDeterministicId('test:notification'),
      entityKey: 'test:notification',
      kind: ReminderKind.task,
      title: 'Notificación de Prueba — Life-OS',
      body: 'Los recordatorios del sistema E2EE están activos (Tono: $_tone).',
      triggeredAt: _nowProvider(),
      tone: _tone,
    );
    _deliverNotification(notification);
    return notification;
  }

  void _fireReminder(String entityKey) {
    final reminder = _scheduled.remove(entityKey);
    _timers.remove(entityKey)?.cancel();
    if (reminder == null || !_enabled) return;

    _firedSignatures.add(reminder.signature);

    final effectiveTone = reminder.isAlarm ? 'alarm' : _tone;
    final notification = TriggeredNotification(
      notificationId: reminder.notificationId,
      entityKey: reminder.entityKey,
      kind: reminder.kind,
      title: reminder.title,
      body: reminder.body,
      triggeredAt: _nowProvider(),
      tone: effectiveTone,
      isAlarm: reminder.isAlarm,
      isRepeatReminder: reminder.repeatIfPending,
    );

    _deliverNotification(notification);

    // Si tiene activa la repetición por tarea no completada ("cada X minutos u horas"),
    // programamos automáticamente el siguiente aviso hasta que el usuario la complete.
    if (reminder.repeatIfPending && reminder.repeatIntervalMinutes > 0) {
      final nextRepeatAt = _nowProvider().add(
        Duration(minutes: reminder.repeatIntervalMinutes),
      );
      final cleanTitle = reminder.title.startsWith('🔁 ')
          ? reminder.title
          : '🔁 Pendiente aún: ${reminder.title}';

      scheduleReminder(
        entityKey: reminder.entityKey,
        kind: reminder.kind,
        title: cleanTitle,
        body: reminder.body,
        scheduledAt: nextRepeatAt,
        isAlarm: reminder.isAlarm,
        repeatIfPending: true,
        repeatIntervalMinutes: reminder.repeatIntervalMinutes,
      );
    }
  }

  void _deliverNotification(TriggeredNotification notification) {
    _triggeredHistory.add(notification);
    _playConfiguredTone(notification.tone, isAlarm: notification.isAlarm);
    // Publicar notificación nativa real en el panel del sistema operativo (Android / Windows Toast)
    AndroidSystemBridge.instance
        .showSystemNotification(
          notificationId: notification.notificationId,
          title: notification.title,
          body: notification.body,
          tone: notification.isAlarm ? 'alarm' : notification.tone,
        )
        .ignore();
    onNotificationTriggered?.call(notification);
    if (!_controller.isClosed) {
      _controller.add(notification);
    }
  }

  void _playConfiguredTone(String tone, {bool isAlarm = false}) {
    if (tone == 'silent' && !isAlarm) return;
    try {
      if (isAlarm || tone == 'alarm' || tone == 'urgent' || tone == 'default') {
        SystemSound.play(SystemSoundType.alert).ignore();
      } else {
        SystemSound.play(SystemSoundType.click).ignore();
      }
    } catch (_) {}
  }

  /// Cancela un recordatorio específico por su `entityKey` (ej. `'task:123'`).
  bool cancelReminder(String entityKey) {
    _timers.remove(entityKey)?.cancel();
    final removed = _scheduled.remove(entityKey);
    final notificationId =
        removed?.notificationId ?? computeDeterministicId(entityKey);
    AndroidSystemBridge.instance.cancelSystemReminder(notificationId).ignore();
    return removed != null;
  }

  /// Cancela todos los recordatorios de un tipo determinado.
  void cancelByKind(ReminderKind kind) {
    final keys = _scheduled.values
        .where((r) => r.kind == kind)
        .map((r) => r.entityKey)
        .toList();
    for (final k in keys) {
      cancelReminder(k);
    }
  }

  /// Cancela absolutamente todos los recordatorios pendientes.
  void cancelAll() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _scheduled.clear();
    AndroidSystemBridge.instance.cancelAllSystemReminders().ignore();
  }

  void dispose() {
    cancelAll();
    _controller.close();
  }
}

/// Proveedor singleton para el motor de notificaciones locales.
final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService();
  ref.onDispose(service.dispose);
  return service;
});

/// Coordinador reactivo que sincroniza automáticamente las tareas, horario diario, eventos y
/// preferencias de Ajustes con [NotificationService] cuando la bóveda está desbloqueada.
final notificationCoordinatorProvider = Provider<NotificationService>((ref) {
  final service = ref.watch(notificationServiceProvider);
  final vault = ref.watch(keyVaultServiceProvider);
  final settings = ref.watch(appSettingsProvider);
  final tasksAsync = ref.watch(taskListProvider);
  final eventsAsync = ref.watch(calendarEventListProvider);

  service.configure(
    enabled: settings.notificationsEnabled,
    tone: settings.notificationTone,
  );

  // Sincronizar el servicio en primer plano de Kev (Notificación Permanente + Botón Flotante sobre otras apps)
  AndroidSystemBridge.instance
      .configureKevSystemService(
        persistentEnabled:
            vault.isUnlocked && settings.kevPersistentNotificationEnabled,
        bubbleEnabled: vault.isUnlocked && settings.kevFloatingBubbleEnabled,
      )
      .ignore();

  if (!vault.isUnlocked || !settings.notificationsEnabled) {
    service.cancelAll();
    return service;
  }

  final tasks = tasksAsync.value ?? const [];
  final events = eventsAsync.value ?? const [];

  service.syncTaskReminders(tasks);
  service.syncCalendarReminders(events);

  final now = DateTime.now();
  final pendingCount =
      tasks.where((t) => !t.isCompletedOnDate(now) && t.deletedAt == null).length;
  service.scheduleDailySummary(
    hour: settings.dailyReminderHour,
    minute: settings.dailyReminderMinute,
    pendingTasksCount: pendingCount,
  );

  return service;
});
