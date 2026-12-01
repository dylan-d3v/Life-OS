import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'navigation_provider.dart';
import 'widgets/sidebar.dart';
import '../../ai/presentation/kev_command_bar_dialog.dart';
import '../../ai/presentation/kev_desktop_floating_bar.dart';
import '../../ai/presentation/today_briefing_view.dart';
import '../../tasks/presentation/daily_schedule_view.dart';
import '../../tasks/presentation/tasks_view.dart';
import '../../notes/presentation/notes_view.dart';
import '../../calendar/presentation/calendar_view.dart';
import '../../finance/presentation/finance_view.dart';
import '../../projects/presentation/projects_view.dart';
import '../../settings/presentation/settings_provider.dart';
import '../../settings/presentation/settings_view.dart';

class DesktopScaffold extends ConsumerWidget {
  const DesktopScaffold({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeSection = ref.watch(activeSectionProvider);
    final appSettings = ref.watch(appSettingsProvider);

    // En Windows/Desktop, si el usuario activa la Barra Flotante de Kev,
    // se muestra la mini-barra compacta Always-on-Top sobre otras ventanas.
    if (appSettings.kevFloatingBubbleEnabled) {
      return const KevDesktopFloatingBar();
    }

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          showKevCommandBar(context);
        },
        const SingleActivator(
          LogicalKeyboardKey.keyK,
          control: true,
          shift: true,
        ): () {
          ref
              .read(appSettingsProvider.notifier)
              .setKevFloatingBubbleEnabled(true);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xFF0F172A), // Slate 900
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. Barra Lateral (Sidebar)
              const Sidebar(),

              // 2. Área de Contenido Principal
              Expanded(
                child: Column(
                  children: [
                    // Barra Superior (Header Bar)
                    Container(
                      height: 64,
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      decoration: const BoxDecoration(
                        color: Color(0xFF1E293B), // Slate 800
                        border: Border(
                          bottom: BorderSide(color: Color(0xFF334155), width: 1),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              activeSection.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Row(
                            children: [
                              // Botón de acceso directo al Asistente Kev (Ctrl + K)
                              InkWell(
                                key: const Key('kev_assistant_shortcut_button'),
                                onTap: () => showKevCommandBar(context),
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0F172A),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                        color: const Color(0xFF475569)),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.auto_awesome,
                                          size: 16, color: Color(0xFF818CF8)),
                                      SizedBox(width: 8),
                                      Text(
                                        'Kev Asistente',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      SizedBox(width: 8),
                                      Text(
                                        'Ctrl + K',
                                        style: TextStyle(
                                          color: Color(0xFF94A3B8),
                                          fontSize: 10,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),

                              // Botón para pasar a Mini-Barra Flotante de Kev en Windows (Always-on-Top)
                              InkWell(
                                key: const Key(
                                    'desktop_toggle_floating_kev_button'),
                                onTap: () {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setKevFloatingBubbleEnabled(true);
                                },
                                borderRadius: BorderRadius.circular(8),
                                child: Tooltip(
                                  message:
                                      'Minimizar a Mini-Barra Flotante de Kev sobre otras ventanas (Ctrl + Shift + K)',
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0F172A),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                          color: const Color(0xFF475569)),
                                    ),
                                    child: const Row(
                                      children: [
                                        Icon(Icons.picture_in_picture_alt_rounded,
                                            size: 15,
                                            color: Color(0xFF38BDF8)),
                                        SizedBox(width: 6),
                                        Text(
                                          'Kev Flotante',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),

                              // Estado de conexión
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F172A),
                                  borderRadius: BorderRadius.circular(8),
                                  border:
                                      Border.all(color: const Color(0xFF334155)),
                                ),
                                child: const Row(
                                  children: [
                                    Icon(Icons.cloud_done_outlined,
                                        size: 16, color: Color(0xFF34D399)),
                                    SizedBox(width: 8),
                                    Text(
                                      'Conectado a Supabase',
                                      style: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // Vista Activa
                    Expanded(
                      child: _buildActiveView(activeSection),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveView(NavSection section) {
    switch (section) {
      case NavSection.today:
        return const TodayBriefingView();
      case NavSection.tasks:
        return const TasksView();
      case NavSection.schedule:
        return const DailyScheduleView();
      case NavSection.notes:
        return const NotesView();
      case NavSection.calendar:
        return const CalendarView();
      case NavSection.finance:
        return const FinanceView();
      case NavSection.projects:
        return const ProjectsView();
      case NavSection.settings:
        return const SettingsView();
    }
  }
}
