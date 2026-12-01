import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_os/features/tasks/domain/task_item.dart';
import 'package:life_os/features/tasks/presentation/daily_schedule_view.dart';
import 'package:life_os/features/tasks/presentation/tasks_provider.dart';

class _MockScheduleTaskListNotifier extends TaskListNotifier {
  final List<TaskItem> initial;
  _MockScheduleTaskListNotifier(this.initial);

  @override
  Future<List<TaskItem>> build() async => initial;
}

void main() {
  testWidgets(
      'DailyScheduleView muestra actividades del horario diario, switch de alarma y diálogo con intervalo personalizado',
      (tester) async {
    final now = DateTime.now();
    final sampleRoutine = TaskItem(
      id: 'routine-abc',
      title: 'Revisar pendientes críticos y tomar vitaminas',
      notes: 'Antes de encender la PC',
      dueDate: DateTime(now.year, now.month, now.day, 8, 30),
      createdAt: now,
      updatedAt: now,
      isDailyRoutine: true,
      alarmEnabled: true,
      repeatIfPending: true,
      repeatIntervalMinutes: 15,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          taskListProvider.overrideWith(
            () => _MockScheduleTaskListNotifier([sampleRoutine]),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: DailyScheduleView(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verifica que se muestra la actividad con su hora, switch de alarma y badge de repetición
    expect(find.text('Horario Diario y Rutinas'), findsOneWidget);
    expect(find.text('08:30'), findsOneWidget);
    expect(
      find.text('Revisar pendientes críticos y tomar vitaminas'),
      findsOneWidget,
    );
    expect(find.text('Insiste cada 15 min'), findsOneWidget);
    expect(find.byKey(const Key('card_alarm_switch_routine-abc')), findsOneWidget);

    // Abre el diálogo de Nueva Actividad y verifica los switches y el campo personalizado
    await tester.tap(find.byKey(const Key('new_schedule_activity_button')));
    await tester.pumpAndSettle();

    expect(find.text('Nueva Actividad del Horario Diario'), findsOneWidget);
    expect(find.byKey(const Key('schedule_alarm_switch')), findsOneWidget);
    expect(
        find.byKey(const Key('schedule_notification_switch')), findsOneWidget);
    expect(find.byKey(const Key('schedule_repeat_switch')), findsOneWidget);
    expect(
      find.byKey(const Key('schedule_custom_interval_input')),
      findsOneWidget,
    );
  });
}
