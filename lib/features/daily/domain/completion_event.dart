/// One tap on "complete" / "tick" / "undo" — an append-only record kept in
/// `users/{uid}/completion_events/{eventId}` (docs/data-model.md).
///
/// `daily_logs.completedAt` is a single value that un-ticking clears and
/// re-ticking replaces; this log is the history it cannot hold.
enum CompletionAction {
  /// A plain daily task was checked.
  complete,

  /// An intraday task gained one tick.
  tick,

  /// A check was removed or an intraday tick taken back.
  undo;

  static CompletionAction? byName(String? name) {
    for (final a in values) {
      if (a.name == name) return a;
    }
    return null;
  }
}

/// Where the tap came from.
enum CompletionSource {
  today,
  notification,
  // Android background isolate (app process not running).
  notificationBg,
  backfill;

  /// Stored value; stable even if the enum is renamed.
  String get id => switch (this) {
    today => 'today',
    notification => 'notification',
    notificationBg => 'notification_bg',
    backfill => 'backfill',
  };

  static CompletionSource? byId(String? id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}

class CompletionEvent {
  const CompletionEvent({
    required this.id,
    required this.taskId,
    required this.dateKey,
    required this.action,
    required this.source,
    required this.tappedAt,
    required this.tzOffsetMinutes,
    required this.countAfter,
    required this.completedAfter,
  });

  /// Client-generated, so a retried write overwrites instead of duplicating.
  final String id;
  final String taskId;

  /// Local `YYYY-MM-DD` day the tap counts toward (differs from the day of
  /// [tappedAt] when backfilling).
  final String dateKey;
  final CompletionAction action;
  final CompletionSource source;

  /// The instant of the tap (UTC), stamped before any async work.
  final DateTime tappedAt;

  /// Local UTC offset at the tap, to recover the wall-clock time of day.
  final int tzOffsetMinutes;

  /// The day's count after the tap (0/1 for a plain daily task).
  final int countAfter;
  final bool completedAfter;

  Map<String, dynamic> toMap() => {
    'taskId': taskId,
    'dateKey': dateKey,
    'action': action.name,
    'source': source.id,
    'tappedAt': tappedAt.toUtc(),
    'tzOffsetMinutes': tzOffsetMinutes,
    'countAfter': countAfter,
    'completedAfter': completedAfter,
  };

  /// Null when [map] is missing required fields (corrupt docs are skipped,
  /// never fatal).
  static CompletionEvent? fromMap(String id, Map<String, dynamic> map) {
    final action = CompletionAction.byName(map['action'] as String?);
    final source = CompletionSource.byId(map['source'] as String?);
    final tappedAt = map['tappedAt'];
    final taskId = map['taskId'];
    final dateKey = map['dateKey'];
    if (action == null ||
        source == null ||
        tappedAt is! DateTime ||
        taskId is! String ||
        dateKey is! String) {
      return null;
    }
    return CompletionEvent(
      id: id,
      taskId: taskId,
      dateKey: dateKey,
      action: action,
      source: source,
      tappedAt: tappedAt.toUtc(),
      tzOffsetMinutes: (map['tzOffsetMinutes'] as num?)?.toInt() ?? 0,
      countAfter: (map['countAfter'] as num?)?.toInt() ?? 0,
      completedAfter: map['completedAfter'] as bool? ?? false,
    );
  }
}
