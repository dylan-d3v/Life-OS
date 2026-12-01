import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../projects/domain/project_item.dart';
import '../../projects/presentation/projects_provider.dart';
import '../domain/task_item.dart';
import 'tasks_provider.dart';
import 'widgets/task_side_panel.dart';
import 'widgets/task_summary_cards.dart';

/// Vista principal del Gestor de Tareas rediseñado como un **Task Workspace**.
///
/// Dispone de:
/// 1. Encabezado compacto (~70-90px) con botón de acción destacado.
/// 2. Tarjetas métricas de resumen interactivas (Pendientes, Completadas, Vencen hoy, Atrasadas).
/// 3. Barra compacta de filtros y búsqueda integrada.
/// 4. Lista de tareas enriquecida con soporte de selección, doble clic de edición y badges.
/// 5. Panel lateral derecho inteligente (Briefing Diario por defecto o Detalle de tarea seleccionada).
class TasksView extends ConsumerWidget {
  const TasksView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // En pantallas grandes (>= 920px) desplegamos el panel lateral dinámico
        final showSidePanel = constraints.maxWidth >= 920;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Área Principal de Tareas ──
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. Header Compacto
                    _buildCompactHeader(context, ref),
                    const SizedBox(height: 14),

                    // 2. Tarjetas de Resumen
                    const TaskSummaryCards(),
                    const SizedBox(height: 14),

                    // 3. Barra de Búsqueda y Filtros
                    const _TaskFilterAndSearchBar(),
                    const SizedBox(height: 12),

                    // 4. Lista de Tareas
                    Expanded(
                      child: _buildTaskList(ref, showSidePanel: showSidePanel),
                    ),
                  ],
                ),
              ),
            ),

            // ── Panel Lateral Derecho Inteligente (Briefing / Detalle) ──
            if (showSidePanel)
              TaskSidePanel(
                onEditTask: (task) => _openTaskDialog(context, ref, task: task),
              ),
          ],
        );
      },
    );
  }

  // ===========================================================================
  // Header Compacto
  // ===========================================================================
  Widget _buildCompactHeader(BuildContext context, WidgetRef ref) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Gestor de Tareas',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              SizedBox(height: 3),
              Text(
                'Organiza, prioriza y cumple tus tareas',
                style: TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 13,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        ElevatedButton.icon(
          onPressed: () => _openTaskDialog(context, ref),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Nueva Tarea'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF0284C7),
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // Lista de Tareas con Estados (Loading, Error, Empty, Data)
  // ===========================================================================
  Widget _buildTaskList(WidgetRef ref, {bool showSidePanel = false}) {
    final filteredTasks = ref.watch(filteredTasksProvider);
    final activeFilter = ref.watch(taskFilterProvider);
    final selectedProjectFilter = ref.watch(taskProjectFilterProvider);
    final searchQuery = ref.watch(taskSearchQueryProvider);

    return filteredTasks.when(
      loading: () => const Center(
        child: CircularProgressIndicator(color: Color(0xFF38BDF8)),
      ),
      error: (error, stack) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 44, color: Color(0xFFEF4444)),
            const SizedBox(height: 10),
            const Text(
              'Error al cargar tareas',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              error.toString(),
              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => ref.read(taskListProvider.notifier).refresh(),
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
      data: (tasks) {
        if (tasks.isEmpty) {
          return _buildEmptyState(
            activeFilter,
            hasProjectFilter: selectedProjectFilter != null,
            hasSearchQuery: searchQuery.isNotEmpty,
          );
        }
        return ListView.separated(
          itemCount: tasks.length,
          separatorBuilder: (context, index) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final task = tasks[index];
            return _TaskCard(task: task, showSidePanel: showSidePanel);
          },
        );
      },
    );
  }

  Widget _buildEmptyState(
    TaskFilter filter, {
    bool hasProjectFilter = false,
    bool hasSearchQuery = false,
  }) {
    final String message;
    if (hasSearchQuery) {
      message = 'No se encontraron tareas que coincidan con tu búsqueda.';
    } else if (hasProjectFilter) {
      message = 'No hay tareas asociadas al proyecto seleccionado.';
    } else {
      message = switch (filter) {
        TaskFilter.all => 'No tienes tareas aún.\nCrea tu primera tarea cifrada.',
        TaskFilter.pending => 'No hay tareas pendientes.\n¡Buen trabajo!',
        TaskFilter.done => 'No hay tareas completadas aún.',
        TaskFilter.today => 'No tienes tareas con vencimiento programado para hoy.',
        TaskFilter.overdue => 'No tienes tareas atrasadas pendientes.',
      };
    }

    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 380),
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF334155)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.checklist_rounded,
              size: 48,
              color: Color(0xFF38BDF8),
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFF94A3B8),
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Abre el diálogo para crear una nueva tarea o editar una existente.
void _openTaskDialog(BuildContext context, WidgetRef ref, {TaskItem? task}) {
  showDialog(
    context: context,
    builder: (ctx) => _TaskEditorDialog(ref: ref, initialTask: task),
  );
}

// =============================================================================
// Widget: Barra Integrada de Búsqueda y Filtros
// =============================================================================

class _TaskFilterAndSearchBar extends ConsumerStatefulWidget {
  const _TaskFilterAndSearchBar();

  @override
  ConsumerState<_TaskFilterAndSearchBar> createState() =>
      _TaskFilterAndSearchBarState();
}

class _TaskFilterAndSearchBarState extends ConsumerState<_TaskFilterAndSearchBar> {
  late final TextEditingController _searchCtrl;

  @override
  void initState() {
    super.initState();
    _searchCtrl = TextEditingController(
      text: ref.read(taskSearchQueryProvider),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeFilter = ref.watch(taskFilterProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 650;

        final searchField = SizedBox(
          width: isCompact ? double.infinity : 240,
          height: 36,
          child: TextField(
            controller: _searchCtrl,
            onChanged: (val) {
              ref.read(taskSearchQueryProvider.notifier).setQuery(val);
            },
            style: const TextStyle(color: Colors.white, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Buscar tareas...',
              hintStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
              prefixIcon: const Icon(Icons.search, size: 16, color: Color(0xFF94A3B8)),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 14, color: Color(0xFF94A3B8)),
                      onPressed: () {
                        _searchCtrl.clear();
                        ref.read(taskSearchQueryProvider.notifier).clear();
                      },
                      splashRadius: 14,
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 10),
              filled: true,
              fillColor: const Color(0xFF1E293B),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
                borderSide: const BorderSide(color: Color(0xFF334155)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
                borderSide: const BorderSide(color: Color(0xFF334155)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
                borderSide: const BorderSide(color: Color(0xFF0284C7)),
              ),
            ),
          ),
        );

        final chipsAndProject = Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 6,
          children: [
            _FilterChip(
              label: 'Todas',
              selected: activeFilter == TaskFilter.all,
              onTap: () => ref
                  .read(taskFilterProvider.notifier)
                  .setFilter(TaskFilter.all),
            ),
            _FilterChip(
              label: 'Pendientes',
              selected: activeFilter == TaskFilter.pending,
              onTap: () => ref
                  .read(taskFilterProvider.notifier)
                  .setFilter(TaskFilter.pending),
            ),
            _FilterChip(
              label: 'Completadas',
              selected: activeFilter == TaskFilter.done,
              onTap: () => ref
                  .read(taskFilterProvider.notifier)
                  .setFilter(TaskFilter.done),
            ),
            _FilterChip(
              label: 'Atrasadas',
              selected: activeFilter == TaskFilter.overdue,
              onTap: () => ref
                  .read(taskFilterProvider.notifier)
                  .setFilter(TaskFilter.overdue),
            ),
            const _TaskProjectFilterDropdown(),
            IconButton(
              icon: const Icon(Icons.refresh, color: Color(0xFF94A3B8), size: 18),
              tooltip: 'Recargar tareas',
              splashRadius: 16,
              onPressed: () => ref.read(taskListProvider.notifier).refresh(),
            ),
          ],
        );

        if (isCompact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              searchField,
              const SizedBox(height: 8),
              chipsAndProject,
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: chipsAndProject),
            const SizedBox(width: 12),
            searchField,
          ],
        );
      },
    );
  }
}

// =============================================================================
// Widget: Chip de filtro
// =============================================================================

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF0284C7) : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? const Color(0xFF0284C7) : const Color(0xFF334155),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : const Color(0xFF94A3B8),
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// Widget: Dropdown de filtro por proyecto
// =============================================================================

class _TaskProjectFilterDropdown extends ConsumerWidget {
  const _TaskProjectFilterDropdown();

  Color _parseColor(String hex) {
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('0xFF$clean'));
    } catch (_) {
      return const Color(0xFF0284C7);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedProjectId = ref.watch(taskProjectFilterProvider);
    final projectsAsync = ref.watch(projectListProvider);
    final projects = projectsAsync.value ?? [];

    if (projects.isEmpty) return const SizedBox.shrink();

    final hasValidSelected = selectedProjectId == null ||
        projects.any((p) => p.id == selectedProjectId);
    final currentProjectId = hasValidSelected ? selectedProjectId : null;

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: currentProjectId != null
              ? const Color(0xFF0284C7)
              : const Color(0xFF334155),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: currentProjectId,
          dropdownColor: const Color(0xFF1E293B),
          style: const TextStyle(color: Colors.white, fontSize: 12),
          icon: const Icon(Icons.arrow_drop_down,
              color: Color(0xFF94A3B8), size: 16),
          borderRadius: BorderRadius.circular(10),
          isDense: true,
          items: [
            const DropdownMenuItem<String?>(
              value: null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.folder_open_outlined,
                      size: 13, color: Color(0xFF94A3B8)),
                  SizedBox(width: 6),
                  Text('Todos los proyectos',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
                ],
              ),
            ),
            ...projects.map((p) {
              final color = _parseColor(p.colorHex);
              return DropdownMenuItem<String?>(
                value: p.id,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        p.name,
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          onChanged: (val) {
            ref.read(taskProjectFilterProvider.notifier).setProject(val);
          },
        ),
      ),
    );
  }
}

// =============================================================================
// Widget: Tarjeta de tarea con selección interactiva y doble clic
// =============================================================================

class _TaskCard extends ConsumerWidget {
  const _TaskCard({
    required this.task,
    this.showSidePanel = false,
  });

  final TaskItem task;
  final bool showSidePanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDone = task.status == TaskStatus.done;
    final priorityColor = _priorityColor(task.priority);
    final projectMap = ref.watch(projectMapProvider);
    final project = task.projectId != null ? projectMap[task.projectId] : null;

    final selectedTaskId = ref.watch(selectedTaskIdProvider);
    final isSelected = selectedTaskId == task.id;

    return Container(
      decoration: BoxDecoration(
        color: isSelected
            ? const Color(0xFF1E3A5F).withValues(alpha: 0.5)
            : const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isSelected
              ? const Color(0xFF38BDF8)
              : (isDone
                  ? const Color(0xFF334155).withValues(alpha: 0.6)
                  : const Color(0xFF334155)),
          width: isSelected ? 1.5 : 1,
        ),
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.15),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            ref.read(selectedTaskIdProvider.notifier).select(task.id);
            if (!showSidePanel) {
              _showTaskBottomSheet(context, ref, task);
            }
          },
          onDoubleTap: () => _openTaskDialog(context, ref, task: task),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: LayoutBuilder(
              builder: (context, cardConstraints) {
                final isCompact = cardConstraints.maxWidth < 550;

                if (isCompact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Checkbox
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: GestureDetector(
                              onTap: () => ref
                                  .read(taskListProvider.notifier)
                                  .toggleStatus(task.id),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: isDone
                                      ? const Color(0xFF22C55E)
                                      : Colors.transparent,
                                  border: Border.all(
                                    color: isDone
                                        ? const Color(0xFF22C55E)
                                        : const Color(0xFF64748B),
                                    width: 2,
                                  ),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: isDone
                                    ? const Icon(Icons.check,
                                        size: 14, color: Colors.white)
                                    : null,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            width: 3.5,
                            height: 26,
                            decoration: BoxDecoration(
                              color: priorityColor,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  task.title,
                                  style: TextStyle(
                                    color: isDone
                                        ? const Color(0xFF64748B)
                                        : Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    decoration: isDone
                                        ? TextDecoration.lineThrough
                                        : TextDecoration.none,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 3,
                                ),
                                if (task.notes.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    task.notes,
                                    style: TextStyle(
                                      color: const Color(0xFF64748B),
                                      fontSize: 12,
                                      decoration: isDone
                                          ? TextDecoration.lineThrough
                                          : TextDecoration.none,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 2,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _PriorityBadge(priority: task.priority),
                        ],
                      ),
                      if (project != null || task.dueDate != null) ...[
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.only(left: 36),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (project != null)
                                _ProjectBadge(project: project),
                              if (task.dueDate != null)
                                _DueDateBadge(dueDate: task.dueDate!),
                              if (task.alarmEnabled)
                                const Icon(Icons.alarm_on_rounded,
                                    size: 14, color: Color(0xFFF59E0B)),
                              if (task.repeatIfPending)
                                const Icon(Icons.repeat_rounded,
                                    size: 14, color: Color(0xFF818CF8)),
                            ],
                          ),
                        ),
                      ],
                    ],
                  );
                }

                return Row(
                  children: [
                    // Checkbox
                    GestureDetector(
                      onTap: () => ref
                          .read(taskListProvider.notifier)
                          .toggleStatus(task.id),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: isDone
                              ? const Color(0xFF22C55E)
                              : Colors.transparent,
                          border: Border.all(
                            color: isDone
                                ? const Color(0xFF22C55E)
                                : const Color(0xFF64748B),
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: isDone
                            ? const Icon(Icons.check,
                                size: 14, color: Colors.white)
                            : null,
                      ),
                    ),
                    const SizedBox(width: 12),

                    // Indicador de prioridad
                    Container(
                      width: 3.5,
                      height: 32,
                      decoration: BoxDecoration(
                        color: priorityColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 12),

                    // Contenido (Título y notas)
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            task.title,
                            style: TextStyle(
                              color: isDone
                                  ? const Color(0xFF64748B)
                                  : Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              decoration: isDone
                                  ? TextDecoration.lineThrough
                                  : TextDecoration.none,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                          ),
                          if (task.notes.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              task.notes,
                              style: TextStyle(
                                color: const Color(0xFF64748B),
                                fontSize: 12,
                                decoration: isDone
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 2,
                            ),
                          ],
                        ],
                      ),
                    ),

                    // Badge de Proyecto Asociado
                    if (project != null) ...[
                      const SizedBox(width: 8),
                      _ProjectBadge(project: project),
                    ],

                    // Fecha de vencimiento
                    if (task.dueDate != null) ...[
                      const SizedBox(width: 10),
                      _DueDateBadge(dueDate: task.dueDate!),
                    ],

                    // Prioridad badge
                    const SizedBox(width: 8),
                    _PriorityBadge(priority: task.priority),

                    // Botón editar
                    const SizedBox(width: 6),
                    IconButton(
                      icon: const Icon(Icons.edit_outlined,
                          size: 17, color: Color(0xFF64748B)),
                      tooltip: 'Editar tarea (doble clic)',
                      onPressed: () =>
                          _openTaskDialog(context, ref, task: task),
                      splashRadius: 16,
                    ),

                    // Botón eliminar
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.delete_outline,
                          size: 17, color: Color(0xFF64748B)),
                      tooltip: 'Eliminar tarea',
                      onPressed: () => _confirmDelete(context, ref),
                      splashRadius: 16,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Color _priorityColor(int priority) {
    return switch (priority) {
      1 => const Color(0xFF64748B), // Baja
      2 => const Color(0xFF3B82F6), // Media
      3 => const Color(0xFFF59E0B), // Alta
      4 => const Color(0xFFEF4444), // Urgente
      _ => const Color(0xFF64748B),
    };
  }

  void _confirmDelete(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Eliminar tarea', style: TextStyle(color: Colors.white)),
        content: Text(
          '¿Eliminar "${task.title}"? Esta acción se sincronizará con la nube cifrada.',
          style: const TextStyle(color: Color(0xFF94A3B8)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () {
              ref.read(taskListProvider.notifier).deleteTask(task.id);
              Navigator.pop(ctx);
            },
            child: const Text('Eliminar', style: TextStyle(color: Color(0xFFEF4444))),
          ),
        ],
      ),
    );
  }
}

/// Muestra el detalle completo de la tarea en un Modal Bottom Sheet optimizado para smartphones.
void _showTaskBottomSheet(BuildContext context, WidgetRef ref, TaskItem task) {
  final projectMap = ref.read(projectMapProvider);
  final project = task.projectId != null ? projectMap[task.projectId] : null;
  final isDone = task.status == TaskStatus.done;

  showModalBottomSheet(
    context: context,
    backgroundColor: const Color(0xFF1E293B),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF64748B),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      task.title,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        decoration: isDone ? TextDecoration.lineThrough : null,
                      ),
                    ),
                  ),
                  _PriorityBadge(priority: task.priority),
                ],
              ),
              if (task.notes.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF334155)),
                  ),
                  child: Text(
                    task.notes,
                    style:
                        const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (project != null) _ProjectBadge(project: project),
                  if (task.dueDate != null)
                    _DueDateBadge(dueDate: task.dueDate!),
                ],
              ),
              const SizedBox(height: 20),
              // Botón de alternar estado (Completar / Pendiente)
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () {
                    ref.read(taskListProvider.notifier).toggleStatus(task.id);
                    Navigator.pop(ctx);
                  },
                  icon: Icon(
                      isDone ? Icons.restart_alt : Icons.check_circle_outline),
                  label: Text(isDone
                      ? 'Marcar como Pendiente'
                      : 'Marcar como Completada'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isDone
                        ? const Color(0xFF334155)
                        : const Color(0xFF22C55E),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openTaskDialog(context, ref, task: task);
                      },
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('Editar'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF475569)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _confirmDeleteTaskDirect(context, ref, task);
                      },
                      icon: const Icon(Icons.delete_outline,
                          size: 18, color: Color(0xFFEF4444)),
                      label: const Text('Eliminar',
                          style: TextStyle(color: Color(0xFFEF4444))),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                            color: const Color(0xFFEF4444)
                                .withValues(alpha: 0.5)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

void _confirmDeleteTaskDirect(
    BuildContext context, WidgetRef ref, TaskItem task) {
  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      title: const Text('Eliminar tarea',
          style: TextStyle(color: Colors.white)),
      content: Text(
        '¿Eliminar "${task.title}"? Esta acción se sincronizará con la nube cifrada.',
        style: const TextStyle(color: Color(0xFF94A3B8)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () {
            ref.read(taskListProvider.notifier).deleteTask(task.id);
            Navigator.pop(ctx);
          },
          child:
              const Text('Eliminar', style: TextStyle(color: Color(0xFFEF4444))),
        ),
      ],
    ),
  );
}

// =============================================================================
// Widget: Badge de fecha de vencimiento
// =============================================================================

class _DueDateBadge extends StatelessWidget {
  const _DueDateBadge({required this.dueDate});

  final DateTime dueDate;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final isToday = dueDate.year == now.year &&
        dueDate.month == now.month &&
        dueDate.day == now.day;
    final isOverdue = dueDate.isBefore(now) && !isToday;

    final Color bgColor;
    final Color textColor;
    if (isOverdue) {
      bgColor = const Color(0xFFEF4444).withValues(alpha: 0.15);
      textColor = const Color(0xFFEF4444);
    } else if (isToday) {
      bgColor = const Color(0xFFF59E0B).withValues(alpha: 0.15);
      textColor = const Color(0xFFF59E0B);
    } else {
      bgColor = const Color(0xFF334155);
      textColor = const Color(0xFF94A3B8);
    }

    final hasExplicitTime = dueDate.hour != 0 || dueDate.minute != 0;
    final timeSuffix =
        hasExplicitTime ? ' • ${DateFormat('HH:mm').format(dueDate)}' : '';
    final dateText =
        (isToday ? 'Hoy' : DateFormat('dd/MM/yyyy').format(dueDate)) +
            timeSuffix;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.calendar_today, size: 11, color: textColor),
          const SizedBox(width: 4),
          Text(
            dateText,
            style: TextStyle(color: textColor, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Widget: Badge de prioridad
// =============================================================================

class _PriorityBadge extends StatelessWidget {
  const _PriorityBadge({required this.priority});

  final int priority;

  @override
  Widget build(BuildContext context) {
    final label = switch (priority) {
      1 => 'Baja',
      2 => 'Media',
      3 => 'Alta',
      4 => 'Urgente',
      _ => 'Media',
    };

    final color = switch (priority) {
      1 => const Color(0xFF64748B),
      2 => const Color(0xFF3B82F6),
      3 => const Color(0xFFF59E0B),
      4 => const Color(0xFFEF4444),
      _ => const Color(0xFF64748B),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }
}

// =============================================================================
// Widget: Badge de proyecto asociado
// =============================================================================

class _ProjectBadge extends StatelessWidget {
  const _ProjectBadge({required this.project});

  final ProjectItem project;

  Color _parseColor(String hex) {
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('0xFF$clean'));
    } catch (_) {
      return const Color(0xFF0284C7);
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = _parseColor(project.colorHex);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_outlined, size: 11, color: color),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: Text(
              project.name,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Dialog: Editor de Tarea (Crear / Modificar con selector de Proyecto)
// =============================================================================

class _TaskEditorDialog extends ConsumerStatefulWidget {
  const _TaskEditorDialog({
    required this.ref,
    this.initialTask,
  });

  final WidgetRef ref;
  final TaskItem? initialTask;

  @override
  ConsumerState<_TaskEditorDialog> createState() => _TaskEditorDialogState();
}

class _TaskEditorDialogState extends ConsumerState<_TaskEditorDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _notesCtrl;
  late final TextEditingController _customIntervalCtrl;
  late int _priority;
  DateTime? _dueDate;
  String? _selectedProjectId;
  late bool _isDailyRoutine;
  late bool _notificationEnabled;
  late bool _alarmEnabled;
  late bool _repeatIfPending;
  late int _repeatIntervalMinutes;
  bool _customUnitIsHours = false;
  bool _isLoading = false;

  bool get _isEditing => widget.initialTask != null;

  @override
  void initState() {
    super.initState();
    final init = widget.initialTask;
    _titleCtrl = TextEditingController(text: init?.title ?? '');
    _notesCtrl = TextEditingController(text: init?.notes ?? '');
    _priority = init?.priority ?? 2;
    _dueDate = init?.dueDate;
    _selectedProjectId = init?.projectId;
    _isDailyRoutine = init?.isDailyRoutine ?? false;
    _notificationEnabled = init?.notificationEnabled ?? true;
    _alarmEnabled = init?.alarmEnabled ?? false;
    _repeatIfPending = init?.repeatIfPending ?? false;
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
        _repeatIntervalMinutes = _customUnitIsHours ? (parsed * 60) : parsed;
      });
    }
  }

  Color _parseColor(String hex) {
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('0xFF$clean'));
    } catch (_) {
      return const Color(0xFF0284C7);
    }
  }

  @override
  Widget build(BuildContext context) {
    final projectsAsync = ref.watch(projectListProvider);
    final projects = projectsAsync.value ?? [];

    final hasValidProject = _selectedProjectId == null ||
        projects.any((p) => p.id == _selectedProjectId);
    final currentProjectId = hasValidProject ? _selectedProjectId : null;

    return AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          const Icon(Icons.lock_outline, color: Color(0xFF38BDF8), size: 20),
          const SizedBox(width: 8),
          Text(
            _isEditing ? 'Editar Tarea Cifrada' : 'Nueva Tarea Cifrada',
            style: const TextStyle(color: Colors.white, fontSize: 18),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Título
              _buildTextField(
                controller: _titleCtrl,
                label: 'Título',
                hint: 'Ej: Estudiar para el examen de cálculo',
                autofocus: !_isEditing,
              ),
              const SizedBox(height: 14),

              // Notas
              _buildTextField(
                controller: _notesCtrl,
                label: 'Notas (opcional)',
                hint: 'Detalles adicionales...',
                maxLines: 3,
              ),
              const SizedBox(height: 14),

              // Selector de Proyecto Asociado
              const Text(
                'Proyecto Asociado',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<String?>(
                initialValue: currentProjectId,
                dropdownColor: const Color(0xFF1E293B),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                icon: const Icon(Icons.arrow_drop_down, color: Color(0xFF94A3B8)),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFF334155)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFF334155)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFF0284C7)),
                  ),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Row(
                      children: [
                        Icon(Icons.folder_off_outlined,
                            size: 16, color: Color(0xFF64748B)),
                        SizedBox(width: 8),
                        Text('Sin proyecto asignado',
                            style: TextStyle(color: Color(0xFF94A3B8))),
                      ],
                    ),
                  ),
                  ...projects.map((p) {
                    final color = _parseColor(p.colorHex);
                    return DropdownMenuItem<String?>(
                      value: p.id,
                      child: Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            p.name,
                            style: const TextStyle(color: Colors.white),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    );
                  }),
                ],
                onChanged: (val) {
                  setState(() => _selectedProjectId = val);
                },
              ),
              const SizedBox(height: 14),

              // Prioridad
              const Text('Prioridad',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13)),
              const SizedBox(height: 6),
              Row(
                children: [
                  _buildPriorityOption(1, 'Baja', const Color(0xFF64748B)),
                  const SizedBox(width: 6),
                  _buildPriorityOption(2, 'Media', const Color(0xFF3B82F6)),
                  const SizedBox(width: 6),
                  _buildPriorityOption(3, 'Alta', const Color(0xFFF59E0B)),
                  const SizedBox(width: 6),
                  _buildPriorityOption(4, 'Urgente', const Color(0xFFEF4444)),
                ],
              ),
              const SizedBox(height: 14),

              // Fecha y Hora de término / Calendario
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Fecha y Hora (Calendario):',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13)),
                  TextButton.icon(
                    key: const Key('task_pick_date_button'),
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 14),
                    label: Text(
                      _dueDate != null
                          ? DateFormat('dd/MM/yyyy').format(_dueDate!)
                          : 'Seleccionar fecha',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('task_pick_time_button'),
                    onPressed: _pickTime,
                    icon: const Icon(Icons.access_time_rounded, size: 15),
                    label: Text(
                      _dueDate != null
                          ? DateFormat('HH:mm').format(_dueDate!)
                          : 'Asignar hora',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  if (_dueDate != null)
                    IconButton(
                      icon: const Icon(Icons.clear, size: 16),
                      onPressed: () => setState(() => _dueDate = null),
                      splashRadius: 14,
                      tooltip: 'Quitar fecha y hora',
                    ),
                ],
              ),
              const SizedBox(height: 10),

              // Panel de Alarma, Notificación, Repetición y Horario Diario
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF334155)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Switch 1: Sonar Alarma
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            '🔊 Sonar Alarma a la hora asignada',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Switch(
                          key: const Key('task_alarm_switch'),
                          value: _alarmEnabled,
                          activeTrackColor: const Color(0xFFF59E0B),
                          onChanged: (val) {
                            setState(() {
                              _alarmEnabled = val;
                              if (val && _dueDate == null) {
                                final now = DateTime.now();
                                _dueDate = DateTime(
                                  now.year,
                                  now.month,
                                  now.day,
                                  (now.hour + 1) % 24,
                                  0,
                                );
                              }
                            });
                          },
                        ),
                      ],
                    ),

                    // Switch 2: Notificación a la hora
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            '🔔 Notificación del Sistema a la hora',
                            style: TextStyle(color: Colors.white, fontSize: 13),
                          ),
                        ),
                        Switch(
                          key: const Key('task_notification_switch'),
                          value: _notificationEnabled,
                          activeTrackColor: const Color(0xFF0284C7),
                          onChanged: (val) =>
                              setState(() => _notificationEnabled = val),
                        ),
                      ],
                    ),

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
                                'Vuelve a notificar cada X minutos u horas hasta completarla.',
                                style: TextStyle(
                                    color: Color(0xFF94A3B8), fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: const Key('task_repeat_switch'),
                          value: _repeatIfPending,
                          activeTrackColor: const Color(0xFF6366F1),
                          onChanged: (val) {
                            setState(() {
                              _repeatIfPending = val;
                              if (val && _dueDate == null) {
                                final now = DateTime.now();
                                _dueDate = DateTime(
                                  now.year,
                                  now.month,
                                  now.day,
                                  (now.hour + 1) % 24,
                                  0,
                                );
                              }
                            });
                          },
                        ),
                      ],
                    ),

                    if (_repeatIfPending) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final preset in const [
                            (5, '5 min', false),
                            (15, '15 min', false),
                            (30, '30 min', false),
                            (60, '1 h', true),
                            (120, '2 h', true),
                          ])
                            ChoiceChip(
                              label: Text(preset.$2),
                              selected: _repeatIntervalMinutes == preset.$1,
                              selectedColor: const Color(0xFF6366F1),
                              backgroundColor: const Color(0xFF1E293B),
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
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Text(
                            'Cada:',
                            style: TextStyle(
                                color: Color(0xFF94A3B8), fontSize: 12),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 72,
                            child: TextField(
                              key: const Key('task_custom_interval_input'),
                              controller: _customIntervalCtrl,
                              keyboardType: TextInputType.number,
                              onChanged: _applyCustomIntervalFromInput,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 13),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                                filled: true,
                                fillColor: const Color(0xFF1E293B),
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
                            style: const TextStyle(
                                color: Colors.white, fontSize: 12),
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
                              _applyCustomIntervalFromInput(
                                  _customIntervalCtrl.text);
                            },
                          ),
                        ],
                      ),
                    ],

                    const Divider(color: Color(0xFF334155), height: 14),
                    // Switch 4: Incluir en el Horario Diario de todos los días
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            '⏰ Repetir todos los días en mi Horario Diario',
                            style: TextStyle(
                                color: Color(0xFF38BDF8), fontSize: 12),
                          ),
                        ),
                        Switch(
                          key: const Key('task_daily_routine_switch'),
                          value: _isDailyRoutine,
                          activeTrackColor: const Color(0xFF0284C7),
                          onChanged: (val) =>
                              setState(() => _isDailyRoutine = val),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.shield_outlined,
                        size: 14, color: Color(0xFF22C55E)),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'El título y las notas se cifran localmente con AES-256-GCM antes de enviarse al servidor.',
                        style: TextStyle(color: Color(0xFF64748B), fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isLoading ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _isLoading ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF0284C7),
            foregroundColor: Colors.white,
          ),
          child: _isLoading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(_isEditing ? 'Guardar Cambios' : 'Crear Tarea'),
        ),
      ],
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required String hint,
    int maxLines = 1,
    bool autofocus = false,
  }) {
    return TextField(
      controller: controller,
      autofocus: autofocus,
      maxLines: maxLines,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
        hintStyle: const TextStyle(color: Color(0xFF475569)),
        filled: true,
        fillColor: const Color(0xFF0F172A),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF334155)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF334155)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: Color(0xFF0284C7)),
        ),
      ),
    );
  }

  Widget _buildPriorityOption(int value, String label, Color color) {
    final selected = _priority == value;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _priority = value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? color.withValues(alpha: 0.2) : const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? color : const Color(0xFF334155),
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? color : const Color(0xFF94A3B8),
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? DateTime.now(),
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFF0284C7),
              surface: Color(0xFF1E293B),
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      final prev = _dueDate;
      setState(() {
        _dueDate = DateTime(
          picked.year,
          picked.month,
          picked.day,
          prev?.hour ?? 9,
          prev?.minute ?? 0,
        );
      });
    }
  }

  Future<void> _pickTime() async {
    final base = _dueDate ?? DateTime.now();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: _dueDate != null ? base.hour : 9,
        minute: _dueDate != null ? base.minute : 0,
      ),
    );
    if (picked != null) {
      setState(() {
        _dueDate = DateTime(
          base.year,
          base.month,
          base.day,
          picked.hour,
          picked.minute,
        );
      });
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) return;

    _applyCustomIntervalFromInput(_customIntervalCtrl.text);
    setState(() => _isLoading = true);

    try {
      if (_isEditing) {
        final updatedTask = widget.initialTask!.copyWith(
          title: title,
          notes: _notesCtrl.text.trim(),
          priority: _priority,
          dueDate: _dueDate,
          clearDueDate: _dueDate == null,
          projectId: _selectedProjectId,
          isDailyRoutine: _isDailyRoutine,
          notificationEnabled: _notificationEnabled,
          alarmEnabled: _alarmEnabled,
          repeatIfPending: _repeatIfPending,
          repeatIntervalMinutes:
              _repeatIntervalMinutes < 1 ? 15 : _repeatIntervalMinutes,
          updatedAt: DateTime.now(),
        );
        await ref.read(taskListProvider.notifier).updateTask(updatedTask);
      } else {
        await ref.read(taskListProvider.notifier).addTask(
              title: title,
              notes: _notesCtrl.text.trim(),
              priority: _priority,
              dueDate: _dueDate,
              projectId: _selectedProjectId,
              isDailyRoutine: _isDailyRoutine,
              notificationEnabled: _notificationEnabled,
              alarmEnabled: _alarmEnabled,
              repeatIfPending: _repeatIfPending,
              repeatIntervalMinutes:
                  _repeatIntervalMinutes < 1 ? 15 : _repeatIntervalMinutes,
            );
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('Error al ${_isEditing ? "actualizar" : "crear"} tarea: $e'),
            backgroundColor: const Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}
