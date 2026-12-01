/// Modelo de dominio que representa una tarea o actividad de horario diario en Life-OS.
///
/// Los campos sensibles ([title], [notes]) y la configuración avanzada de
/// horario diario, alarma y repetición ([isDailyRoutine], [routineDaysOfWeek],
/// [lastCompletedDate], [notificationEnabled], [alarmEnabled], [repeatIfPending],
/// [repeatIntervalMinutes]) se cifran localmente con AES-256-GCM antes de
/// persistirse en Supabase; los metadatos operativos ([status], [priority],
/// [dueDate]) se almacenan en claro para permitir filtros y ordenamiento.
class TaskItem {
  final String id;
  final String? projectId;
  final String title;
  final String notes;
  final TaskStatus status;
  final int priority; // 1=Baja, 2=Media, 3=Alta, 4=Urgente
  final DateTime? dueDate;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  // ── Nuevos atributos de Horario Diario, Alarma y Repetición Anti-Distracción ──
  final bool isDailyRoutine;
  final List<int> routineDaysOfWeek; // 1 = Lunes ... 7 = Domingo
  final String? lastCompletedDate; // Formato 'YYYY-MM-DD'
  final bool notificationEnabled;
  final bool alarmEnabled;
  final bool repeatIfPending;
  final int repeatIntervalMinutes;

  const TaskItem({
    required this.id,
    this.projectId,
    required this.title,
    this.notes = '',
    this.status = TaskStatus.todo,
    this.priority = 2,
    this.dueDate,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.isDailyRoutine = false,
    this.routineDaysOfWeek = const [1, 2, 3, 4, 5, 6, 7],
    this.lastCompletedDate,
    this.notificationEnabled = true,
    this.alarmEnabled = false,
    this.repeatIfPending = false,
    this.repeatIntervalMinutes = 15,
  });

  /// Formatea una fecha local como clave `'YYYY-MM-DD'` para control de reinicio diario.
  static String formatDateKey(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Indica si la tarea o actividad del horario diario ya fue completada en la fecha [referenceDate] (por defecto hoy).
  ///
  /// Para actividades de `isDailyRoutine == true`, verifica si `lastCompletedDate` coincide con hoy,
  /// de modo que al día siguiente amanece automáticamente pendiente otra vez.
  bool isCompletedOnDate([DateTime? referenceDate]) {
    final target = referenceDate ?? DateTime.now();
    if (isDailyRoutine) {
      return lastCompletedDate == formatDateKey(target);
    }
    return status == TaskStatus.done;
  }

  /// Indica si la actividad del horario diario aplica para el día de la semana dado (1=Lunes..7=Domingo).
  bool appliesToWeekday(int weekday) {
    if (!isDailyRoutine) return true;
    if (routineDaysOfWeek.isEmpty) return true;
    return routineDaysOfWeek.contains(weekday);
  }

  /// Hora programada del día (extraída de [dueDate], o 09:00 por defecto en rutinas).
  int get scheduledHour => dueDate?.hour ?? 9;
  int get scheduledMinute => dueDate?.minute ?? 0;

  String get formattedTime {
    final h = scheduledHour.toString().padLeft(2, '0');
    final m = scheduledMinute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Etiqueta legible del intervalo de repetición (ej. "15 min", "1 h", "2 h").
  String get formattedRepeatInterval {
    if (repeatIntervalMinutes >= 60 && repeatIntervalMinutes % 60 == 0) {
      final hours = repeatIntervalMinutes ~/ 60;
      return hours == 1 ? '1 hora' : '$hours horas';
    }
    return '$repeatIntervalMinutes min';
  }

  /// Crea una copia de la tarea con los campos proporcionados reemplazados.
  TaskItem copyWith({
    String? id,
    String? projectId,
    String? title,
    String? notes,
    TaskStatus? status,
    int? priority,
    DateTime? dueDate,
    bool clearDueDate = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool? isDailyRoutine,
    List<int>? routineDaysOfWeek,
    String? lastCompletedDate,
    bool clearLastCompletedDate = false,
    bool? notificationEnabled,
    bool? alarmEnabled,
    bool? repeatIfPending,
    int? repeatIntervalMinutes,
  }) {
    return TaskItem(
      id: id ?? this.id,
      projectId: projectId ?? this.projectId,
      title: title ?? this.title,
      notes: notes ?? this.notes,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      dueDate: clearDueDate ? null : (dueDate ?? this.dueDate),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      isDailyRoutine: isDailyRoutine ?? this.isDailyRoutine,
      routineDaysOfWeek: routineDaysOfWeek ?? this.routineDaysOfWeek,
      lastCompletedDate: clearLastCompletedDate
          ? null
          : (lastCompletedDate ?? this.lastCompletedDate),
      notificationEnabled: notificationEnabled ?? this.notificationEnabled,
      alarmEnabled: alarmEnabled ?? this.alarmEnabled,
      repeatIfPending: repeatIfPending ?? this.repeatIfPending,
      repeatIntervalMinutes:
          repeatIntervalMinutes ?? this.repeatIntervalMinutes,
    );
  }

  /// Retorna un mapa con los campos sensibles que deben cifrarse antes de
  /// ser enviados a Supabase. **Nunca** salen en claro del dispositivo.
  ///
  /// Para preservar compatibilidad estricta con tests y ahorrar espacio,
  /// los campos opcionales de horario/alarma solo se serializan cuando
  /// difieren de sus valores por defecto.
  Map<String, dynamic> toEncryptedFieldsMap() {
    final map = <String, dynamic>{
      'title': title,
      'notes': notes,
    };
    if (isDailyRoutine) {
      map['is_daily_routine'] = true;
      map['routine_days'] = routineDaysOfWeek;
    }
    if (lastCompletedDate != null && lastCompletedDate!.isNotEmpty) {
      map['last_completed_date'] = lastCompletedDate;
    }
    if (!notificationEnabled) {
      map['notification_enabled'] = false;
    }
    if (alarmEnabled) {
      map['alarm_enabled'] = true;
    }
    if (repeatIfPending) {
      map['repeat_if_pending'] = true;
      map['repeat_interval_minutes'] = repeatIntervalMinutes;
    } else if (repeatIntervalMinutes != 15) {
      map['repeat_interval_minutes'] = repeatIntervalMinutes;
    }
    return map;
  }

  /// Reconstruye un [TaskItem] combinando los metadatos en claro de la fila
  /// de Supabase con los campos sensibles ya descifrados.
  factory TaskItem.fromDecryptedMap({
    required Map<String, dynamic> row,
    required Map<String, dynamic> decryptedFields,
  }) {
    final rawDays = decryptedFields['routine_days'];
    final List<int> parsedDays = rawDays is List
        ? rawDays
            .map((e) => (e is num) ? e.toInt() : int.tryParse(e.toString()) ?? 1)
            .where((d) => d >= 1 && d <= 7)
            .toList()
        : const [1, 2, 3, 4, 5, 6, 7];

    return TaskItem(
      id: row['id'] as String,
      projectId: row['project_id'] as String?,
      title: decryptedFields['title'] as String? ?? '',
      notes: decryptedFields['notes'] as String? ?? '',
      status: TaskStatus.fromString(row['status'] as String),
      priority: row['priority'] as int? ?? 2,
      dueDate: row['due_date'] != null
          ? DateTime.parse(row['due_date'] as String)
          : null,
      createdAt: DateTime.parse(row['created_at'] as String),
      updatedAt: DateTime.parse(row['updated_at'] as String),
      deletedAt: row['deleted_at'] != null
          ? DateTime.parse(row['deleted_at'] as String)
          : null,
      isDailyRoutine: decryptedFields['is_daily_routine'] as bool? ?? false,
      routineDaysOfWeek:
          parsedDays.isEmpty ? const [1, 2, 3, 4, 5, 6, 7] : parsedDays,
      lastCompletedDate: decryptedFields['last_completed_date'] as String?,
      notificationEnabled:
          decryptedFields['notification_enabled'] as bool? ?? true,
      alarmEnabled: decryptedFields['alarm_enabled'] as bool? ?? false,
      repeatIfPending: decryptedFields['repeat_if_pending'] as bool? ?? false,
      repeatIntervalMinutes:
          (decryptedFields['repeat_interval_minutes'] as num?)?.toInt() ?? 15,
    );
  }
}

/// Estados posibles de una tarea, alineados con el CHECK constraint de la
/// columna `status` en la tabla `tasks` de Supabase.
enum TaskStatus {
  todo('todo', 'Pendiente'),
  inProgress('in_progress', 'En progreso'),
  done('done', 'Completada'),
  cancelled('cancelled', 'Cancelada');

  const TaskStatus(this.value, this.label);

  /// Valor almacenado en la columna `status` de la base de datos.
  final String value;

  /// Etiqueta legible para la interfaz de usuario.
  final String label;

  /// Parsea el valor de la base de datos al enum correspondiente.
  factory TaskStatus.fromString(String value) {
    return TaskStatus.values.firstWhere(
      (s) => s.value == value,
      orElse: () => TaskStatus.todo,
    );
  }
}
