import '../../../services/firestore/firestore_gateway.dart';
import '../domain/completion_event.dart';
import '../domain/daily_log.dart';
import 'completion_recorder.dart';

/// Reads/writes `users/{uid}/tasks/{taskId}/daily_logs/{YYYY-MM-DD}`.
/// All writes are merges keyed by date, so ticking the checkbox and typing
/// a remark never clobber each other, on any device.
class DailyLogRepository {
  DailyLogRepository(this._gateway, this.uid)
    : _recorder = CompletionRecorder(_gateway, uid);

  final FirestoreGateway _gateway;
  final String uid;
  final CompletionRecorder _recorder;

  /// Writes that change one day's log run one at a time, in call order.
  /// `addTick` is read-then-write, so two taps that overlap would both read
  /// the same old count and write the same new one: eight quick taps on "+"
  /// could leave the stored count at 1 while the screen showed 8. Static,
  /// because the UI, the notification handler and a rebuilt provider each
  /// hold their own repository instance for the same document.
  static final _tails = <String, Future<void>>{};

  Future<T> _serialized<T>(
    String taskId,
    String dateKey,
    Future<T> Function() action,
  ) {
    final key = '$uid/$taskId/$dateKey';
    final previous = _tails[key] ?? Future<void>.value();
    final run = previous.then((_) => action());
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tails[key], tail)) _tails.remove(key);
    });
    _tails[key] = tail;
    return run;
  }

  String _collection(String taskId) => 'users/$uid/tasks/$taskId/daily_logs';
  String _doc(String taskId, String dateKey) =>
      '${_collection(taskId)}/$dateKey';

  Future<void> setCompleted(
    String taskId,
    String dateKey, {
    required bool completed,
    CompletionSource source = CompletionSource.today,
    // What the day's count becomes when completed: 1 for a plain daily task,
    // the target for an intraday one being ticked as a whole (backfill).
    int? completedCount,
  }) => _serialized(taskId, dateKey, () async {
    final count = completed ? (completedCount ?? 1) : 0;
    // Stamped before any await: the log's completedAt and the event share it.
    final now = DateTime.now().toUtc();
    await _gateway.setDocument(_doc(taskId, dateKey), {
      'date': dateKey,
      'completed': completed,
      // A plain daily task is 0 or 1; keeping the count in step means the
      // two tick paths never disagree about the same day.
      'count': count,
      'completedAt': completed ? now : null,
      'updatedAt': now,
    }, merge: true);
    await _recorder.record(
      CompletionRecorder.build(
        taskId: taskId,
        dateKey: dateKey,
        action: completed ? CompletionAction.complete : CompletionAction.undo,
        source: source,
        tappedAt: now,
        countAfter: count,
        completedAfter: completed,
      ),
    );
  });

  /// Records one tick of an intraday task ([delta] of -1 undoes it) and
  /// keeps `completed` in step with the day's [target]. Read-then-write
  /// rather than an atomic increment: the REST gateway (Linux) has no
  /// increment operator, and a lost race here costs at most one tick, which
  /// the user can simply tap again.
  /// Records a tick (or with a negative [delta], takes one back).
  ///
  /// [target] is what completes the day; [max] is what the counter can hold.
  /// They differ whenever the day completes on a majority — reaching 5 of 9
  /// marks the day done but must not stop the 6th glass of water being
  /// counted — so the clamp uses [max] and the flag uses [target].
  Future<int> addTick(
    String taskId,
    String dateKey, {
    required int target,
    int? max,
    int delta = 1,
    CompletionSource source = CompletionSource.today,
  }) => _serialized(taskId, dateKey, () async {
    final tappedAt = DateTime.now().toUtc();
    final ceiling = (max == null || max < target) ? target : max;
    final current = await get(taskId, dateKey);
    final count = ((current?.count ?? 0) + delta).clamp(0, ceiling);
    final completed = count >= target;
    final now = tappedAt;
    await _gateway.setDocument(_doc(taskId, dateKey), {
      'date': dateKey,
      'count': count,
      'completed': completed,
      'completedAt': completed ? (current?.completedAt ?? now) : null,
      'updatedAt': now,
    }, merge: true);
    await _recorder.record(
      CompletionRecorder.build(
        taskId: taskId,
        dateKey: dateKey,
        action: delta >= 0 ? CompletionAction.tick : CompletionAction.undo,
        source: source,
        tappedAt: tappedAt,
        countAfter: count,
        completedAfter: completed,
      ),
    );
    return count;
  });

  /// Re-evaluates `completed` for an intraday task's logs against [target],
  /// for when the target is edited: a stored flag was decided under the old
  /// target and nothing else would ever revisit it. Only [dateKeys] (when
  /// given) are considered. Returns how many days changed.
  ///
  /// This is not a tap, so it records no completion event. A day that
  /// becomes complete keeps any earlier `completedAt`, else falls back to
  /// when the log was last written (the closest thing to when its last tick
  /// happened); a day that stops being complete loses it.
  Future<int> recomputeCompletion(
    String taskId, {
    required int target,
    bool Function(String dateKey)? only,
  }) async {
    final logs = await getAllForTask(taskId);
    var changed = 0;
    for (final log in logs) {
      if (only != null && !only(log.date)) continue;
      final shouldBeDone = log.count >= target;
      if (shouldBeDone == log.completed) continue;
      await _serialized(taskId, log.date, () async {
        final now = DateTime.now().toUtc();
        await _gateway.setDocument(_doc(taskId, log.date), {
          'completed': shouldBeDone,
          'completedAt': shouldBeDone
              ? (log.completedAt ?? log.updatedAt)
              : null,
          'updatedAt': now,
        }, merge: true);
      });
      changed++;
    }
    return changed;
  }

  Future<void> setRemark(String taskId, String dateKey, String remark) {
    return _gateway.setDocument(_doc(taskId, dateKey), {
      'date': dateKey,
      'remark': remark,
      'updatedAt': DateTime.now().toUtc(),
    }, merge: true);
  }

  Future<DailyLog?> get(String taskId, String dateKey) async {
    final data = await _gateway.getDocument(_doc(taskId, dateKey));
    return data == null ? null : DailyLog.fromMap(dateKey, data);
  }

  /// Every log for a task, oldest first (a task has at most durationDays
  /// logs, so this stays a small read).
  Future<List<DailyLog>> getAllForTask(String taskId) async =>
      _sorted(await _gateway.getCollection(_collection(taskId)));

  Stream<List<DailyLog>> watchForTask(String taskId) =>
      _gateway.watchCollection(_collection(taskId)).map(_sorted);

  Stream<DailyLog?> watch(String taskId, String dateKey) => _gateway
      .watchDocument(_doc(taskId, dateKey))
      .map((data) => data == null ? null : DailyLog.fromMap(dateKey, data));

  static List<DailyLog> _sorted(List<DocRecord> records) {
    final logs = [for (final r in records) DailyLog.fromMap(r.id, r.data)]
      ..sort((a, b) => a.date.compareTo(b.date));
    return logs;
  }
}
