import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/task_item.dart';
import 'tasks_provider.dart';

enum ScheduleFilter {
  today,
  all,
  pendingToday,
  completedToday,
}

/// Módulo de "Horario Diario" (Rutinas y Actividades Diarias con Alarma,
/// Notificación Repetitiva Anti-Distracción y Reinicio Automático cada día).
class DailyScheduleView extends ConsumerStatefulWidget {
  const DailyScheduleView({super.key});

  @override
  ConsumerState<DailyScheduleView> createState() => _DailyScheduleViewState();
}

class _DailyScheduleViewState extends ConsumerState<DailyScheduleView> {
  ScheduleFilter _activeFilter = ScheduleFilter.today;

  static const List<(int, String)> _weekdayLabels = [
    (1, 'L'),
    (2, 'M'),
    (3, 'X'),
    (4, 'J'),
    (5, 'V'),
    (6, 'S'),
    (7, 'D'),
  ];

  void _openActivityDialog(BuildContext context, {TaskItem? activity}) {
    showDialog(
      context: context,
      builder: (_) => ScheduleActivityEditorDialog(initialActivity: activity),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tasksAsync = ref.watch(taskListProvider);
    final now = DateTime.now();

    return Container(
      color: const Color(0xFF0F172A),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Encabezado del Módulo de Horario Diario
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Horario Diario y Rutinas',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  SizedBox(height: 3),
                  Text(
                    'Actividades que debes hacer todos los días con alarma y repetición anti-distracción',
                    style: TextStyle(
                      color: Color(0xFF94A3B8),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              ElevatedButton.icon(
                key: const Key('new_schedule_activity_button'),
                onPressed: () => _openActivityDialog(context),
                icon: const Icon(Icons.add_alarm_rounded, size: 18),
                label: const Text('Nueva Actividad'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0284C7),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 2. Contenido del Horario Diario
          Expanded(
            child: tasksAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: Color(0xFF38BDF8)),
              ),
              error: (err, _) => Center(
                child: Text(
                  'Error al cargar el horario diario: $err',
                  style: const TextStyle(color: Color(0xFFF87171)),
                ),
              ),
              data: (allTasks) {
                final routines = allTasks
                    .where((t) => t.isDailyRoutine && t.deletedAt == null)
                    .toList()
                  ..sort((a, b) {
                    final aMin = a.scheduledHour * 60 + a.scheduledMinute;
                    final bMin = b.scheduledHour * 60 + b.scheduledMinute;
                    return aMin.compareTo(bMin);
                  });

                final todayRoutines = routines
                    .where((r) => r.appliesToWeekday(now.weekday))
                    .toList();
                final completedTodayCount = todayRoutines
                    .where((r) => r.isCompletedOnDate(now))
                    .length;
                final progress = todayRoutines.isEmpty
                    ? 0.0
                    : (completedTodayCount / todayRoutines.length)
                        .clamp(0.0, 1.0);

                final filtered = routines.where((r) {
                  switch (_activeFilter) {
                    case ScheduleFilter.today:
                      return r.appliesToWeekday(now.weekday);
                    case ScheduleFilter.all:
                      return true;
                    case ScheduleFilter.pendingToday:
                      return r.appliesToWeekday(now.weekday) &&
                          !r.isCompletedOnDate(now);
                    case ScheduleFilter.completedToday:
                      return r.appliesToWeekday(now.weekday) &&
                          r.isCompletedOnDate(now);
                  }
                }).toList();

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Tarjeta de progreso diario
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 12,
                            runSpacing: 6,
                            alignment: WrapAlignment.spaceBetween,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.today_rounded,
                                      size: 18, color: Color(0xFFF59E0B)),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      'Cumplimiento de Hoy: $completedTodayCount de ${todayRoutines.length} actividades (${(progress * 100).round()}%)',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const Text(
                                'Se reinician automáticamente cada nuevo día',
                                style: TextStyle(
                                  color: Color(0xFF38BDF8),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 7,
                              backgroundColor: const Color(0xFF0F172A),
                              valueColor: AlwaysStoppedAnimation<Color>(
                                progress >= 1.0
                                    ? const Color(0xFF22C55E)
                                    : const Color(0xFF38BDF8),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Chips de filtro
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final entry in const [
                          (ScheduleFilter.today, 'Horario de Hoy'),
                          (ScheduleFilter.pendingToday, 'Pendientes Hoy'),
                          (ScheduleFilter.completedToday, 'Completadas Hoy'),
                          (ScheduleFilter.all, 'Todas las Actividades'),
                        ])
                          ChoiceChip(
                            label: Text(entry.$2),
                            selected: _activeFilter == entry.$1,
                            selectedColor: const Color(0xFF0284C7),
                            backgroundColor: const Color(0xFF1E293B),
                            labelStyle: TextStyle(
                              color: _activeFilter == entry.$1
                                  ? Colors.white
                                  : const Color(0xFF94A3B8),
                              fontSize: 12,
                              fontWeight: _activeFilter == entry.$1
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                            onSelected: (_) {
                              setState(() => _activeFilter = entry.$1);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Lista cronológica de bloques del horario
                    Expanded(
                      child: filtered.isEmpty
                          ? _buildEmptySchedule(context)
                          : ListView.separated(
                              itemCount: filtered.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final item = filtered[index];
                                return _buildScheduleCard(context, item, now);
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptySchedule(BuildContext context) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF334155)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.schedule_rounded,
              size: 48,
              color: Color(0xFFF59E0B),
            ),
            const SizedBox(height: 14),
            const Text(
              'Tu Horario Diario está vacío',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Agrega las tareas o hábitos que debes hacer todos los días con hora fija, alarma y notificación repetitiva cada X minutos si te distraes.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => _openActivityDialog(context),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Crear Primera Actividad del Horario'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScheduleCard(
    BuildContext context,
    TaskItem activity,
    DateTime now,
  ) {
    final isDoneToday = activity.isCompletedOnDate(now);
    final isAllDays = activity.routineDaysOfWeek.length >= 7;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDoneToday
              ? const Color(0xFF22C55E).withValues(alpha: 0.45)
              : (activity.alarmEnabled
                  ? const Color(0xFFF59E0B).withValues(alpha: 0.55)
                  : const Color(0xFF334155)),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Bloque de Hora grande (HH:mm)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDoneToday
                        ? const Color(0xFF22C55E)
                        : const Color(0xFF38BDF8),
                  ),
                ),
                child: Text(
                  activity.formattedTime,
                  style: TextStyle(
                    color: isDoneToday
                        ? const Color(0xFF4ADE80)
                        : const Color(0xFF38BDF8),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Título y Notas
              Expanded(
                child: InkWell(
                  onTap: () => _openActivityDialog(context, activity: activity),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activity.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDoneToday
                              ? const Color(0xFF94A3B8)
                              : Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          decoration:
                              isDoneToday ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      if (activity.notes.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          activity.notes,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),

              // Botón de Check Diario (Completar Hoy)
              IconButton(
                key: Key('schedule_complete_btn_${activity.id}'),
                tooltip: isDoneToday
                    ? 'Completada hoy (Toca para desmarcar)'
                    : 'Marcar como completada hoy',
                onPressed: () {
                  ref.read(taskListProvider.notifier).toggleStatus(activity.id);
                },
                icon: Icon(
                  isDoneToday
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 28,
                  color: isDoneToday
                      ? const Color(0xFF22C55E)
                      : const Color(0xFF38BDF8),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Divider(color: Color(0xFF334155), height: 1),
          const SizedBox(height: 8),

          // Fila inferior: Switch rápido de Alarma + Badges de Repetición y Días + Acciones
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Switch directo de Alarma en la tarjeta
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    activity.alarmEnabled
                        ? Icons.alarm_on_rounded
                        : Icons.alarm_off_rounded,
                    size: 16,
                    color: activity.alarmEnabled
                        ? const Color(0xFFF59E0B)
                        : const Color(0xFF64748B),
                  ),
                  const SizedBox(width: 4),
                  const Text(
                    'Alarma',
                    style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12),
                  ),
                  SizedBox(
                    height: 28,
                    child: Switch(
                      key: Key('card_alarm_switch_${activity.id}'),
                      value: activity.alarmEnabled,
                      activeTrackColor: const Color(0xFFF59E0B),
                      onChanged: (enabled) {
                        final updated = activity.copyWith(
                          alarmEnabled: enabled,
                          updatedAt: DateTime.now(),
                        );
                        ref
                            .read(taskListProvider.notifier)
                            .updateTask(updated);
                      },
                    ),
                  ),
                ],
              ),

              // Badge de Repetición cada X minutos/horas
              if (activity.repeatIfPending)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0x22818CF8),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0x66818CF8)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.repeat_rounded,
                          size: 13, color: Color(0xFF818CF8)),
                      const SizedBox(width: 4),
                      Text(
                        'Insiste cada ${activity.formattedRepeatInterval}',
                        style: const TextStyle(
                          color: Color(0xFF818CF8),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),

              // Badge de días activos
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF334155)),
                ),
                child: Text(
                  isAllDays
                      ? 'Todos los días'
                      : _weekdayLabels
                          .where(
                              (w) => activity.routineDaysOfWeek.contains(w.$1))
                          .map((w) => w.$2)
                          .join(' • '),
                  style: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 11,
                  ),
                ),
              ),

              // Botones Editar / Eliminar
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Editar actividad',
                    icon: const Icon(Icons.edit_outlined,
                        size: 18, color: Color(0xFF94A3B8)),
                    onPressed: () =>
                        _openActivityDialog(context, activity: activity),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Eliminar del horario',
                    icon: const Icon(Icons.delete_outline,
                        size: 18, color: Color(0xFFEF4444)),
                    onPressed: () {
                      ref
                          .read(taskListProvider.notifier)
                          .deleteTask(activity.id);
                    },
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Diálogo de Creación / Edición de Actividad del Horario Diario
// =============================================================================

class ScheduleActivityEditorDialog extends ConsumerStatefulWidget {
  final TaskItem? initialActivity;

  const ScheduleActivityEditorDialog({
    super.key,
    this.initialActivity,
  });

  @override
  ConsumerState<ScheduleActivityEditorDialog> createState() =>
      _ScheduleActivityEditorDialogState();
}

class _ScheduleActivityEditorDialogState
    extends ConsumerState<ScheduleActivityEditorDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _notesCtrl;
  late final TextEditingController _customIntervalCtrl;
  late TimeOfDay _selectedTime;
  late Set<int> _selectedDays;
  late bool _notificationEnabled;
  late bool _alarmEnabled;
  late bool _repeatIfPending;
  late int _repeatIntervalMinutes;
  bool _customUnitIsHours = false;
  bool _isSaving = false;

  bool get _isEditing => widget.initialActivity != null;

  static const List<(int, String)> _weekdayOptions = [
    (1, 'L'),
    (2, 'M'),
    (3, 'X'),
    (4, 'J'),
    (5, 'V'),
    (6, 'S'),
    (7, 'D'),
  ];

  @override
  void initState() {
    super.initState();
    final init = widget.initialActivity;
    _titleCtrl = TextEditingController(text: init?.title ?? '');
    _notesCtrl = TextEditingController(text: init?.notes ?? '');
    _selectedTime = TimeOfDay(
      hour: init?.scheduledHour ?? 8,
      minute: init?.scheduledMinute ?? 0,
    );
    _selectedDays = Set<int>.from(
      init?.routineDaysOfWeek ?? const [1, 2, 3, 4, 5, 6, 7],
    );
    _notificationEnabled = init?.notificationEnabled ?? true;
    _alarmEnabled = init?.alarmEnabled ?? true;
    _repeatIfPending = init?.repeatIfPending ?? true;
    _repeatIntervalMinutes = init?.repeatIntervalMinutes ?? 15;

    if (_repeatIntervalMinutes >= 60 && _repeatIntervalMinutes % 60 == 0) {
      _customUnitIsHours = true;
      _customIntervalCtrl = TextEditingController(
        text: (_repeatIntervalMinutes ~/ 60).toString(),
      );
    } else {
      _customUnitIsHours = false;
      _customIntervalCtrl = TextEditingController(
        text: _repeatIntervalMinutes.toString(),
      );
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _notesCtrl.dispose();
    _customIntervalCtrl.dispose();
    super.dispose();
  }

  void _applyCustomIntervalFromInput(String rawValue) {
    final parsed = int.tryParse(rawValue.trim());
    if (parsed != null && parsed > 0) {
      setState(() {
        _repeatIntervalMinutes =
            _customUnitIsHours ? (parsed * 60) : parsed;
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (picked != null) {
      setState(() => _selectedTime = picked);
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) return;

    _applyCustomIntervalFromInput(_customIntervalCtrl.text);

    setState(() => _isSaving = true);
    final now = DateTime.now();
    final scheduledDateTime = DateTime(
      now.year,
      now.month,
      now.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );
    final sortedDays = _selectedDays.isEmpty
        ? [1, 2, 3, 4, 5, 6, 7]
        : (_selectedDays.toList()..sort());

    try {
      if (_isEditing) {
        final updated = widget.initialActivity!.copyWith(
          title: title,
          notes: _notesCtrl.text.trim(),
          dueDate: scheduledDateTime,
          isDailyRoutine: true,
          routineDaysOfWeek: sortedDays,
          notificationEnabled: _notificationEnabled,
          alarmEnabled: _alarmEnabled,
          repeatIfPending: _repeatIfPending,
          repeatIntervalMinutes:
              _repeatIntervalMinutes < 1 ? 15 : _repeatIntervalMinutes,
          updatedAt: DateTime.now(),
        );
        await ref.read(taskListProvider.notifier).updateTask(updated);
      } else {
        await ref.read(taskListProvider.notifier).addTask(
              title: title,
              notes: _notesCtrl.text.trim(),
              dueDate: scheduledDateTime,
              isDailyRoutine: true,
              routineDaysOfWeek: sortedDays,
              notificationEnabled: _notificationEnabled,
              alarmEnabled: _alarmEnabled,
              repeatIfPending: _repeatIfPending,
              repeatIntervalMinutes:
                  _repeatIntervalMinutes < 1 ? 15 : _repeatIntervalMinutes,
            );
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final timeStr =
        '${_selectedTime.hour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}';

    return AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          const Icon(Icons.schedule_rounded,
              color: Color(0xFFF59E0B), size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _isEditing
                  ? 'Editar Actividad del Horario'
                  : 'Nueva Actividad del Horario Diario',
              style: const TextStyle(color: Colors.white, fontSize: 17),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Título
              TextField(
                key: const Key('schedule_title_input'),
                controller: _titleCtrl,
                autofocus: !_isEditing,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  labelText: 'Actividad / Hábito diario',
                  hintText: 'Ej: Tomar suplementos, Estudiar inglés, Ejercicio',
                  labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                  hintStyle: const TextStyle(color: Color(0xFF475569)),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Notas
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Notas o instrucciones (opcional)',
                  labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Selector de Hora
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Hora programada:',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('schedule_time_picker_button'),
                    onPressed: _pickTime,
                    icon: const Icon(Icons.access_time_rounded, size: 18),
                    label: Text(
                      timeStr,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF38BDF8),
                      side: const BorderSide(color: Color(0xFF38BDF8)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Selector de Días de la Semana
              const Text(
                'Días de la semana:',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final day in _weekdayOptions)
                    FilterChip(
                      label: Text(day.$2),
                      selected: _selectedDays.contains(day.$1),
                      selectedColor: const Color(0xFF0284C7),
                      backgroundColor: const Color(0xFF0F172A),
                      labelStyle: TextStyle(
                        color: _selectedDays.contains(day.$1)
                            ? Colors.white
                            : const Color(0xFF94A3B8),
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                      onSelected: (sel) {
                        setState(() {
                          if (sel) {
                            _selectedDays.add(day.$1);
                          } else if (_selectedDays.length > 1) {
                            _selectedDays.remove(day.$1);
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              const Divider(color: Color(0xFF334155), height: 1),
              const SizedBox(height: 10),

              // Switch 1: Sonar Alarma
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '🔊 Sonar Alarma a esta hora',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Reproduce tono de alarma de alta prioridad para recordarte la actividad.',
                          style:
                              TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const Key('schedule_alarm_switch'),
                    value: _alarmEnabled,
                    activeTrackColor: const Color(0xFFF59E0B),
                    onChanged: (v) => setState(() => _alarmEnabled = v),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Switch 2: Notificación del sistema
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      '🔔 Enviar Notificación del Sistema',
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  Switch(
                    key: const Key('schedule_notification_switch'),
                    value: _notificationEnabled,
                    activeTrackColor: const Color(0xFF0284C7),
                    onChanged: (v) => setState(() => _notificationEnabled = v),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Switch 3: Repetir si no se marca como completada
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '🔁 Repetir si no se marca como completada',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Vuelve a enviar la notificación cada X minutos u horas hasta que la completes.',
                          style:
                              TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const Key('schedule_repeat_switch'),
                    value: _repeatIfPending,
                    activeTrackColor: const Color(0xFF6366F1),
                    onChanged: (v) => setState(() => _repeatIfPending = v),
                  ),
                ],
              ),

              if (_repeatIfPending) ...[
                const SizedBox(height: 10),
                const Text(
                  'Repetir aviso cada:',
                  style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final preset in const [
                      (5, '5 min', false),
                      (15, '15 min', false),
                      (30, '30 min', false),
                      (60, '1 hora', true),
                      (120, '2 horas', true),
                    ])
                      ChoiceChip(
                        label: Text(preset.$2),
                        selected: _repeatIntervalMinutes == preset.$1,
                        selectedColor: const Color(0xFF6366F1),
                        backgroundColor: const Color(0xFF0F172A),
                        labelStyle: TextStyle(
                          color: _repeatIntervalMinutes == preset.$1
                              ? Colors.white
                              : const Color(0xFF94A3B8),
                          fontSize: 11,
                        ),
                        onSelected: (_) {
                          setState(() {
                            _repeatIntervalMinutes = preset.$1;
                            _customUnitIsHours = preset.$3;
                            _customIntervalCtrl.text = preset.$3
                                ? (preset.$1 ~/ 60).toString()
                                : preset.$1.toString();
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                // Campo libre para escribir cualquier cantidad personalizada de minutos u horas
                Row(
                  children: [
                    const Text(
                      'Personalizado:',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 76,
                      child: TextField(
                        key: const Key('schedule_custom_interval_input'),
                        controller: _customIntervalCtrl,
                        keyboardType: TextInputType.number,
                        onChanged: _applyCustomIntervalFromInput,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<bool>(
                      value: _customUnitIsHours,
                      dropdownColor: const Color(0xFF1E293B),
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      items: const [
                        DropdownMenuItem(
                          value: false,
                          child: Text('Minutos'),
                        ),
                        DropdownMenuItem(
                          value: true,
                          child: Text('Horas'),
                        ),
                      ],
                      onChanged: (isHours) {
                        if (isHours == null) return;
                        setState(() => _customUnitIsHours = isHours);
                        _applyCustomIntervalFromInput(_customIntervalCtrl.text);
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          key: const Key('save_schedule_activity_button'),
          onPressed: _isSaving ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF0284C7),
            foregroundColor: Colors.white,
          ),
          child: Text(_isEditing ? 'Guardar Cambios' : 'Crear Actividad'),
        ),
      ],
    );
  }
}
