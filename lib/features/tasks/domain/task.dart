import '../../../core/utils/date_utils.dart';
import 'recurrence.dart';
import 'rollover.dart';

/// Firestore doc: `users/{uid}/tasks/{taskId}` (docs/data-model.md).
enum TaskStatus { active, completed, archived }

class Task {
  /// Longest run a task may be given (five years). Keeps date pickers,
  /// calendars and month loops bounded.
  static const maxDurationDays = 1825;

  Task({
    required this.id,
    required this.title,
    this.description,
    this.categories = const [],
    required this.startDate,
    required this.durationDays,
    this.reminderTime,
    this.recurrence = const Recurrence.daily(),
    this.completionMode = CompletionMode.fixedWindow,
    int? targetDays,
    this.status = TaskStatus.active,
    required this.createdAt,
    required this.updatedAt,
  }) : // The field is private but the named parameter cannot be, so an
       // initializing formal is not an option here.
       // ignore: prefer_initializing_formals
       _targetDays = targetDays,
       assert(durationDays >= 1, 'durationDays must be at least 1');

  final String id;
  final String title;
  final String? description;

  /// Zero or more user-facing labels ("Health", "Learning", …). Older docs
  /// stored a single `category` string — [Task.fromMap] migrates it.
  final List<String> categories;

  /// Display form of [categories]; null when the task has none.
  String? get categoryLabel =>
      categories.isEmpty ? null : categories.join(', ');

  /// `YYYY-MM-DD` local date key of the first active day.
  final String startDate;

  /// The task runs startDate .. startDate + durationDays - 1.
  final int durationDays;

  /// `HH:mm`, null = use the global default reminder time. For intraday
  /// tasks the window in [recurrence] governs instead.
  final String? reminderTime;

  /// Once a day (default) or several times a day inside a window.
  final Recurrence recurrence;

  /// Whether the end date is fixed or rolls forward until [targetDays] days
  /// have been completed.
  final CompletionMode completionMode;

  final int? _targetDays;

  /// Completed days the task is aiming for. Defaults to the original
  /// duration, which is what the user typed when creating it.
  int get targetDays => _targetDays ?? durationDays;

  /// Ticks needed today for this task to count as done.
  int get targetPerDay => recurrence.targetPerDay;

  /// Ticks today can hold. Above [targetPerDay] whenever the day completes on
  /// a majority, so an all-nine day is still recorded as nine.
  int get maxPerDay => recurrence.maxPerDay;

  final TaskStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Date key of the last active day.
  String get endDate => addDaysToKey(startDate, durationDays - 1);

  /// Whether [date] falls inside this task's run. Date keys compare
  /// correctly as strings, so no DateTime math is needed here.
  bool coversDate(DateTime date) {
    final key = toDateKey(date);
    return startDate.compareTo(key) <= 0 && key.compareTo(endDate) <= 0;
  }

  /// Whether the task should appear on the Today screen for [date].
  bool isActiveOn(DateTime date) =>
      status == TaskStatus.active && coversDate(date);

  Map<String, dynamic> toMap() => {
    'title': title,
    'description': description,
    'categories': categories,
    'startDate': startDate,
    'durationDays': durationDays,
    'reminderTime': reminderTime,
    'recurrence': recurrence.toMap(),
    'completionMode': completionMode.name,
    'targetDays': _targetDays,
    'status': status.name,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  factory Task.fromMap(String id, Map<String, dynamic> map) {
    // Docs written before multi-category support hold a single `category`
    // string; treat it as a one-element list.
    final legacy = map['category'] as String?;
    return Task(
      id: id,
      title: map['title'] as String? ?? '',
      description: map['description'] as String?,
      categories: switch (map['categories']) {
        final List<dynamic> list => [
          for (final c in list)
            if (c is String) c,
        ],
        _ => [if (legacy != null && legacy.isNotEmpty) legacy],
      },
      startDate: _requireString(map, 'startDate'),
      // Firestore may hand back a whole number as a double (e.g. 21.0).
      durationDays: _requireInt(map, 'durationDays'),
      reminderTime: map['reminderTime'] as String?,
      recurrence: Recurrence.fromMap(
        (map['recurrence'] as Map?)?.cast<String, dynamic>(),
      ),
      // Tasks created before rollover shipped keep their fixed window.
      completionMode:
          CompletionMode.values.asNameMap()[map['completionMode'] as String?] ??
          CompletionMode.fixedWindow,
      targetDays: (map['targetDays'] as num?)?.toInt(),
      status: TaskStatus.values.asNameMap()[map['status']] ?? TaskStatus.active,
      // A doc missing its timestamps (hand-edited, partially written) sorts
      // as the oldest instead of taking the whole task list down.
      createdAt: _date(map['createdAt']),
      updatedAt: _date(map['updatedAt']),
    );
  }

  static String _requireString(Map<String, dynamic> map, String key) {
    final v = map[key];
    if (v is String && v.isNotEmpty) return v;
    throw FormatException('Task document has no valid "$key"', v);
  }

  static int _requireInt(Map<String, dynamic> map, String key) {
    final v = map[key];
    if (v is num && v.isFinite) return v.toInt();
    throw FormatException('Task document has no valid "$key"', v);
  }

  static DateTime _date(Object? v) =>
      v is DateTime ? v : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  Task copyWith({
    String? title,
    String? Function()? description,
    List<String>? categories,
    String? startDate,
    int? durationDays,
    String? Function()? reminderTime,
    Recurrence? recurrence,
    CompletionMode? completionMode,
    int? Function()? targetDays,
    TaskStatus? status,
    DateTime? updatedAt,
  }) {
    return Task(
      id: id,
      title: title ?? this.title,
      description: description != null ? description() : this.description,
      categories: categories ?? this.categories,
      startDate: startDate ?? this.startDate,
      durationDays: durationDays ?? this.durationDays,
      reminderTime: reminderTime != null ? reminderTime() : this.reminderTime,
      recurrence: recurrence ?? this.recurrence,
      completionMode: completionMode ?? this.completionMode,
      targetDays: targetDays != null ? targetDays() : _targetDays,
      status: status ?? this.status,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
