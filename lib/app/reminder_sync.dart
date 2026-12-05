import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../core/utils/date_utils.dart';
import '../features/daily/domain/completion_event.dart';
import '../features/daily/providers.dart';
import '../features/settings/domain/app_settings.dart';
import '../features/settings/providers.dart';
import '../features/tasks/domain/task.dart';
import '../features/tasks/providers.dart';
import '../services/notifications/providers.dart';
import '../services/notifications/reminder_scheduler.dart';

/// Keeps OS reminders in step with tasks, settings and today's ticks, and
/// routes the notification "Mark completed" action while the app runs.
///
/// Lives outside `Widget.build` so that rebuilds never re-create callbacks,
/// and so syncs are serialized: a burst of provider changes collapses into
/// one debounced run, and a change arriving mid-run schedules exactly one
/// more run afterwards instead of interleaving `cancelAll`/`zonedSchedule`.
class ReminderSyncController with WidgetsBindingObserver {
  ReminderSyncController(this._ref)
    : debounce = _ref.read(reminderSyncDebounceProvider) {
    _ref.listen(tasksProvider, (_, _) => request());
    _ref.listen(appSettingsProvider, (_, _) => request());
    _ref.listen(completedTodayProvider, (_, _) => request());
    // A new day re-arms every reminder (yesterday's ticks no longer count).
    _ref.listen(currentDateProvider, (_, _) => request());
    final scheduler = _ref.read(reminderSchedulerProvider);
    scheduler.onMarkCompleted = markCompleted;
    // Timers (Linux) stop while the machine sleeps, and Windows only holds a
    // week of toasts: re-arm whenever the app comes back.
    WidgetsBinding.instance.addObserver(this);
    _ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(this);
      _timer?.cancel();
      scheduler.onMarkCompleted = null;
    });
    request();
  }

  final Ref _ref;
  final Duration debounce;
  Timer? _timer;
  bool _running = false;
  bool _dirty = false;
  bool _permissionAsked = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) request();
  }

  /// Schedules a sync; calls within [debounce] of each other share one run.
  void request() {
    _timer?.cancel();
    _timer = Timer(debounce, _drain);
  }

  Future<void> _drain() async {
    if (_running) {
      _dirty = true;
      return;
    }
    _running = true;
    try {
      do {
        _dirty = false;
        try {
          await syncOnce();
        } catch (e) {
          // A failed sync self-heals on the next change.
          debugPrint('reminder sync failed: $e');
        }
      } while (_dirty);
    } finally {
      _running = false;
    }
  }

  /// One sync pass. Exposed for tests.
  Future<void> syncOnce() async {
    final tasks = _ref.read(tasksProvider).value;
    if (tasks == null) return;
    final settings =
        _ref.read(appSettingsProvider).value ?? const AppSettings();
    // Wait for today's ticks: syncing before they resolve would briefly arm
    // reminders for tasks that are already done.
    Set<String> completedToday;
    try {
      completedToday = await _ref.read(completedTodayProvider.future);
    } catch (_) {
      completedToday = const <String>{};
    }
    final scheduler = _ref.read(reminderSchedulerProvider);
    // Ask for permission once per enabled stretch, not on every change (and
    // never while signed out with nothing to schedule).
    if (settings.notificationsEnabled && tasks.isNotEmpty) {
      if (!_permissionAsked) {
        _permissionAsked = true;
        await scheduler.requestPermission();
      }
    } else if (!settings.notificationsEnabled) {
      _permissionAsked = false;
    }
    await scheduler.sync(
      settings.notificationsEnabled ? tasks : const <Task>[],
      _ref.read(currentDateProvider),
      options: ReminderOptions(
        defaultTime: settings.defaultReminderTime,
        snoozeMinutes: settings.snoozeMinutes,
        sound: settings.soundChoice,
        completedToday: completedToday,
      ),
    );
  }

  /// Notification "Mark completed" while the app runs: write today's log
  /// through the normal repository so every open screen refreshes.
  Future<void> markCompleted(String taskId) async {
    final repo = _ref.read(dailyLogRepositoryProvider);
    if (repo == null) return;
    // The task decides how the tap counts (a tick or a plain check). If the
    // list has not loaded yet, wait for it rather than guess "daily".
    List<Task> tasks;
    try {
      tasks = await _ref.read(tasksProvider.future);
    } catch (_) {
      return;
    }
    final task = tasks.where((t) => t.id == taskId).firstOrNull;
    if (task == null) return;
    final dateKey = toDateKey(_ref.read(currentDateProvider));
    if (task.recurrence.isIntraday) {
      await repo.addTick(
        taskId,
        dateKey,
        target: task.targetPerDay,
        max: task.maxPerDay,
        source: CompletionSource.notification,
      );
    } else {
      await repo.setCompleted(
        taskId,
        dateKey,
        completed: true,
        source: CompletionSource.notification,
      );
    }
    _ref.invalidate(todayLogProvider(taskId));
    _ref.invalidate(taskLogsProvider(taskId));
  }
}

/// How long to wait for a burst of changes to settle before syncing.
/// Overridable so tests need not wait it out.
final reminderSyncDebounceProvider = Provider<Duration>(
  (ref) => const Duration(milliseconds: 300),
);

final reminderSyncProvider = Provider<ReminderSyncController>(
  ReminderSyncController.new,
);
