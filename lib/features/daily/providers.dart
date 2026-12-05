import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/utils/date_utils.dart';
import '../../services/firestore/providers.dart';
import '../auth/providers.dart';
import '../tasks/domain/task.dart';
import '../tasks/providers.dart';
import 'data/daily_log_repository.dart';
import 'domain/daily_log.dart';

/// Null while signed out; rebuilt whenever the signed-in user changes.
final dailyLogRepositoryProvider = Provider<DailyLogRepository?>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return null;
  return DailyLogRepository(ref.watch(firestoreGatewayProvider), user.uid);
});

/// Today's log for one task (null if nothing recorded yet), live: a tick
/// from another device or a notification action shows up without a refresh
/// (native: Firestore listener; Linux: 10 s poll while the app is visible).
/// Writes still invalidate it so the local edit shows immediately.
final todayLogProvider = StreamProvider.family<DailyLog?, String>((
  ref,
  taskId,
) {
  final repo = ref.watch(dailyLogRepositoryProvider);
  if (repo == null) return Stream.value(null);
  final dateKey = toDateKey(ref.watch(currentDateProvider));
  return repo.watch(taskId, dateKey);
});

/// Every log of one task (streaks, history), live like [todayLogProvider].
final taskLogsProvider = StreamProvider.family<List<DailyLog>, String>((
  ref,
  taskId,
) {
  final repo = ref.watch(dailyLogRepositoryProvider);
  if (repo == null) return Stream.value(const []);
  return repo.watchForTask(taskId);
});

/// Ids of the active tasks already ticked for today. Watching each task's
/// [todayLogProvider] means every tick/untick (Today screen, notification
/// action, backfill) refreshes this automatically — which is what lets the
/// reminder scheduler drop a reminder the user has already satisfied.
final completedTodayProvider = FutureProvider<Set<String>>((ref) async {
  final tasks = ref.watch(tasksProvider).value ?? const <Task>[];
  final active = [
    for (final task in tasks)
      if (task.status == TaskStatus.active) task,
  ];
  // One read per task, all in flight together: a long task list should cost
  // one round-trip of latency, not N.
  final logs = await Future.wait([
    for (final task in active) ref.watch(todayLogProvider(task.id).future),
  ]);
  return {
    for (var i = 0; i < active.length; i++)
      if (logs[i]?.completed ?? false) active[i].id,
  };
});
