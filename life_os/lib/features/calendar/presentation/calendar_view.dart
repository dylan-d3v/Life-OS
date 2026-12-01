import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../tasks/presentation/tasks_provider.dart';
import '../domain/calendar_event_item.dart';
import 'calendar_provider.dart';
import 'calendar_theme.dart';
import 'widgets/calendar_agenda_panel.dart';
import 'widgets/calendar_day_view.dart';
import 'widgets/calendar_event_dialog.dart';
import 'widgets/calendar_month_view.dart';
import 'widgets/calendar_sidebar.dart';
import 'widgets/calendar_toolbar.dart';
import 'widgets/calendar_week_view.dart';

/// Vista principal del Workspace de Calendario en Dark Mode (Life-OS).
///
/// Implementa una arquitectura moderna de 3 columnas de escritorio:
/// 1. Columna Izquierda (Sidebar): Mini calendario, filtros por categoría y estado temporal.
/// 2. Columna Central (Workspace): Toolbar de navegación y cuadrícula interactiva (Mes, Semana, Día).
/// 3. Columna Derecha (Agenda Panel): Información del día seleccionado, línea de tiempo y próximos eventos.
class CalendarView extends ConsumerWidget {
  const CalendarView({super.key});

  void _openEventDialog(
    BuildContext context, {
    WidgetRef? ref,
    CalendarEventItem? eventToEdit,
    DateTime? initialDate,
  }) {
    if (eventToEdit != null &&
        eventToEdit.id.startsWith('task:') &&
        ref != null) {
      final taskId = eventToEdit.id.substring('task:'.length);
      _showTaskFromCalendarDialog(context, ref, taskId, eventToEdit);
      return;
    }

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (ctx) => CalendarEventDialog(
        eventToEdit: eventToEdit,
        initialDate: initialDate,
      ),
    );
  }

  void _showTaskFromCalendarDialog(
    BuildContext context,
    WidgetRef ref,
    String taskId,
    CalendarEventItem projectedEvent,
  ) {
    final tasks = ref.read(taskListProvider).value ?? const [];
    final task = tasks.where((t) => t.id == taskId).firstOrNull;
    final isDone = task?.isCompletedOnDate(projectedEvent.startTime) ?? false;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: CalendarTheme.panelBg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(
          children: [
            Icon(
              isDone ? Icons.check_circle_rounded : Icons.task_alt_rounded,
              color: isDone ? const Color(0xFF22C55E) : const Color(0xFF38BDF8),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                task?.title ?? projectedEvent.title,
                style: const TextStyle(
                  color: CalendarTheme.textPrimary,
                  fontSize: 17,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Programada: ${CalendarTheme.formatDayMonthYearShort(projectedEvent.startTime)} a las ${CalendarTheme.formatTime(projectedEvent.startTime)}',
              style: const TextStyle(
                color: Color(0xFF38BDF8),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (projectedEvent.description.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                projectedEvent.description,
                style: const TextStyle(
                  color: CalendarTheme.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
            if (projectedEvent.location.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                projectedEvent.location,
                style: const TextStyle(
                  color: Color(0xFFF59E0B),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cerrar'),
          ),
          ElevatedButton.icon(
            key: const Key('calendar_toggle_task_done_button'),
            onPressed: () async {
              await ref.read(taskListProvider.notifier).toggleStatus(taskId);
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            icon: Icon(
              isDone ? Icons.restart_alt_rounded : Icons.check_rounded,
              size: 16,
            ),
            label: Text(
                isDone ? 'Marcar como Pendiente' : 'Marcar como Completada'),
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  isDone ? const Color(0xFF475569) : const Color(0xFF22C55E),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteEvent(
    BuildContext context,
    WidgetRef ref,
    CalendarEventItem event,
  ) async {
    if (event.id.startsWith('task:')) {
      final taskId = event.id.substring('task:'.length);
      await ref.read(taskListProvider.notifier).deleteTask(taskId);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: CalendarTheme.panelBg,
        title: const Text(
          '¿Eliminar evento?',
          style: TextStyle(color: CalendarTheme.textPrimary),
        ),
        content: Text(
          '¿Estás seguro de que deseas eliminar "${event.title}"?',
          style: const TextStyle(color: CalendarTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar',
                style: TextStyle(color: CalendarTheme.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
            ),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ref.read(calendarEventListProvider.notifier).deleteEvent(event.id);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allEventsAsync = ref.watch(calendarEventListProvider);
    final workspaceEventsAsync = ref.watch(calendarWorkspaceEventsProvider);
    final viewMode = ref.watch(calendarViewModeProvider);

    return Container(
      color: CalendarTheme.mainBg,
      child: allEventsAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(
            color: CalendarTheme.accent,
          ),
        ),
        error: (err, stack) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 40,
                  color: Color(0xFFEF4444),
                ),
                const SizedBox(height: 12),
                Text(
                  'Error al cargar el calendario: $err',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: CalendarTheme.textPrimary),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () =>
                      ref.read(calendarEventListProvider.notifier).refresh(),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Reintentar'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: CalendarTheme.accent,
                    foregroundColor: const Color(0xFF111318),
                  ),
                ),
              ],
            ),
          ),
        ),
        data: (allEvents) {
          final workspaceEvents = workspaceEventsAsync.value ?? allEvents;

          return LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= 900;

              if (isDesktop) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── 1. Barra Lateral Izquierda (Sidebar) ──
                    CalendarSidebar(allEvents: allEvents),

                    // ── 2. Espacio Central de Trabajo (Workspace) ──
                    Expanded(
                      child: Column(
                        children: [
                          // Toolbar Superior
                          CalendarToolbar(
                            onNewEventPressed: () => _openEventDialog(context),
                          ),

                          // Mensaje de estado vacío si no hay eventos registrados
                          if (workspaceEvents.isEmpty)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 8),
                              decoration: BoxDecoration(
                                color: CalendarTheme.elevatedSurface
                                    .withValues(alpha: 0.5),
                                border: const Border(
                                  bottom: BorderSide(
                                      color: CalendarTheme.borderSubtle,
                                      width: 1),
                                ),
                              ),
                              child: const Row(
                                children: [
                                  Icon(
                                    Icons.info_outline_rounded,
                                    size: 14,
                                    color: CalendarTheme.accentLight,
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    'No tienes eventos registrados para los filtros actuales.',
                                    style: TextStyle(
                                      color: CalendarTheme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),

                          // Vistas Centrales (Mes, Semana, Día)
                          Expanded(
                            child: _buildCenterCalendar(
                              context,
                              ref,
                              viewMode: viewMode,
                              events: workspaceEvents,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // ── 3. Panel Lateral Derecho (Agenda y Timeline) ──
                    CalendarAgendaPanel(
                      allEvents: workspaceEvents,
                      onEditEvent: (event) => _openEventDialog(
                        context,
                        ref: ref,
                        eventToEdit: event,
                      ),
                      onDeleteEvent: (event) =>
                          _confirmDeleteEvent(context, ref, event),
                      onAddEventForDay: () {
                        final selectedDate =
                            ref.read(calendarSelectedDateProvider);
                        _openEventDialog(context, initialDate: selectedDate);
                      },
                    ),
                  ],
                );
              }

              // ── Layout Móvil (Columna única optimizada) ──
              return Column(
                children: [
                  CalendarToolbar(
                    onNewEventPressed: () => _openEventDialog(context),
                  ),
                  if (workspaceEvents.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: CalendarTheme.elevatedSurface
                            .withValues(alpha: 0.5),
                        border: const Border(
                          bottom: BorderSide(
                              color: CalendarTheme.borderSubtle, width: 1),
                        ),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 14,
                            color: CalendarTheme.accentLight,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'No tienes eventos registrados.',
                              style: TextStyle(
                                color: CalendarTheme.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: _buildCenterCalendar(
                      context,
                      ref,
                      viewMode: viewMode,
                      events: workspaceEvents,
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildCenterCalendar(
    BuildContext context,
    WidgetRef ref, {
    required CalendarViewMode viewMode,
    required List<CalendarEventItem> events,
  }) {
    switch (viewMode) {
      case CalendarViewMode.month:
        return CalendarMonthView(
          events: events,
          onEventTap: (event) =>
              _openEventDialog(context, ref: ref, eventToEdit: event),
          onDateDoubleTap: (date) =>
              _openEventDialog(context, ref: ref, initialDate: date),
        );
      case CalendarViewMode.week:
        return CalendarWeekView(
          events: events,
          onEventTap: (event) =>
              _openEventDialog(context, ref: ref, eventToEdit: event),
          onSlotTap: (slotDateTime) =>
              _openEventDialog(context, ref: ref, initialDate: slotDateTime),
        );
      case CalendarViewMode.day:
        return CalendarDayView(
          events: events,
          onEventTap: (event) =>
              _openEventDialog(context, ref: ref, eventToEdit: event),
          onSlotTap: (slotDateTime) =>
              _openEventDialog(context, ref: ref, initialDate: slotDateTime),
        );
    }
  }
}
