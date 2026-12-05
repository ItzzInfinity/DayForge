import 'package:flutter/foundation.dart' show debugPrint;

import '../../../core/utils/id_generator.dart';
import '../../../services/firestore/firestore_gateway.dart';
import '../domain/completion_event.dart';

/// Appends [CompletionEvent]s to `users/{uid}/completion_events`.
///
/// Recording is best-effort by design: a failed event write is logged and
/// swallowed so it can never block or undo the tick it describes.
class CompletionRecorder {
  CompletionRecorder(this._gateway, this.uid);

  final FirestoreGateway _gateway;
  final String uid;

  String get collection => 'users/$uid/completion_events';

  /// Builds the event for a tap made at [tappedAt]. Callers stamp the time
  /// before awaiting anything, so the event and the log's `completedAt`
  /// share one instant.
  static CompletionEvent build({
    required String taskId,
    required String dateKey,
    required CompletionAction action,
    required CompletionSource source,
    required DateTime tappedAt,
    required int countAfter,
    required bool completedAfter,
  }) => CompletionEvent(
    id: newDocId(),
    taskId: taskId,
    dateKey: dateKey,
    action: action,
    source: source,
    tappedAt: tappedAt.toUtc(),
    tzOffsetMinutes: tappedAt.toLocal().timeZoneOffset.inMinutes,
    countAfter: countAfter,
    completedAfter: completedAfter,
  );

  Future<void> record(CompletionEvent event) async {
    try {
      await _gateway.setDocument('$collection/${event.id}', event.toMap());
    } catch (e) {
      debugPrint('completion event not recorded: $e');
    }
  }

  /// Events for [taskId], oldest tap first; corrupt docs are skipped.
  Future<List<CompletionEvent>> forTask(String taskId) async {
    final records = await _gateway.getCollection(collection);
    return [
      for (final r in records)
        if (CompletionEvent.fromMap(r.id, r.data) case final e?)
          if (e.taskId == taskId) e,
    ]..sort((a, b) => a.tappedAt.compareTo(b.tappedAt));
  }
}
