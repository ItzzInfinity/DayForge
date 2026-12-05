import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../core/widgets/error_retry.dart';
import '../features/auth/presentation/sign_in_screen.dart';
import '../features/auth/providers.dart';
import '../features/daily/providers.dart';
import '../features/settings/providers.dart';
import '../features/tasks/data/rollover_service.dart';
import '../features/tasks/providers.dart';
import 'home_shell.dart';
import 'reminder_sync.dart';
import 'theme.dart';

class AdvancedTodoApp extends ConsumerWidget {
  const AdvancedTodoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = switch (ref.watch(appSettingsProvider).value?.themeMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return MaterialApp(
      title: 'DayForge',
      // The debug ribbon never appears in a release build anyway, and it
      // covers the top-right corner of every screenshot taken from a debug
      // one (tool/screenshots).
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: themeMode,
      home: const AuthGate(),
    );
  }
}

class AuthGate extends ConsumerWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // First sign-in creates the users/{uid} profile doc. Fire-and-forget:
    // offline failures are fine, it retries on the next sign-in event.
    ref.listen(authStateProvider, (previous, next) {
      final user = next.value;
      if (user != null && previous?.value == null) {
        ref
            .read(profileRepositoryProvider)
            .ensureProfile(user)
            .catchError((Object e) => debugPrint('profile sync failed: $e'));
      }
    });
    // Reminder sync + notification actions live in a controller, not here.
    ref.watch(reminderSyncProvider);
    ref.watch(dateRolloverProvider);
    // Target-days tasks that fell behind get their end date pushed forward
    // before anything renders them. Idempotent, so the task-list refresh it
    // triggers settles immediately.
    ref.listen(tasksProvider, (previous, next) {
      final tasks = next.value;
      final taskRepo = ref.read(taskRepositoryProvider);
      final logRepo = ref.read(dailyLogRepositoryProvider);
      if (tasks == null || taskRepo == null || logRepo == null) return;
      applyRollovers(
        tasks: tasks,
        taskRepository: taskRepo,
        dailyLogRepository: logRepo,
        now: ref.read(currentDateProvider),
      ).then((rolled) {
        if (rolled.isNotEmpty) ref.invalidate(tasksProvider);
      }, onError: (Object e) => debugPrint('rollover failed: $e'));
    });
    final authState = ref.watch(authStateProvider);
    return authState.when(
      data: (user) => user == null ? const SignInScreen() : const HomeShell(),
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, _) => Scaffold(
        body: ErrorRetry(
          message: 'Could not load your session.',
          error: error,
          onRetry: () => ref.invalidate(authStateProvider),
        ),
      ),
    );
  }
}
