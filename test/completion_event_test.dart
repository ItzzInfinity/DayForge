import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/features/daily/data/completion_recorder.dart';
import 'package:advanced_todo/features/daily/data/daily_log_repository.dart';
import 'package:advanced_todo/features/daily/domain/completion_event.dart';
import 'package:advanced_todo/services/firestore/firestore_gateway.dart';

import 'helpers/fakes.dart';

/// Rejects writes to the event collection only.
class _EventsDownGateway extends FakeFirestoreGateway {
  @override
  Future<void> setDocument(
    String path,
    Map<String, dynamic> data, {
    bool merge = false,
  }) {
    if (path.contains('/completion_events/')) {
      throw const FirestoreGatewayException('down', statusCode: 503);
    }
    return super.setDocument(path, data, merge: merge);
  }
}

void main() {
  group('CompletionEvent', () {
    test('toMap/fromMap round-trips', () {
      final event = CompletionEvent(
        id: 'e1',
        taskId: 't1',
        dateKey: '2026-07-13',
        action: CompletionAction.tick,
        source: CompletionSource.notificationBg,
        tappedAt: DateTime.utc(2026, 7, 13, 4, 30),
        tzOffsetMinutes: 330,
        countAfter: 5,
        completedAfter: true,
      );
      final map = event.toMap();
      expect(map['source'], 'notification_bg');
      final back = CompletionEvent.fromMap('e1', map)!;
      expect(back.tappedAt, event.tappedAt);
      expect(back.source, CompletionSource.notificationBg);
      expect(back.tzOffsetMinutes, 330);
      expect(back.countAfter, 5);
    });

    test('corrupt docs parse to null instead of throwing', () {
      expect(CompletionEvent.fromMap('x', {'taskId': 't'}), isNull);
      expect(
        CompletionEvent.fromMap('x', {
          'taskId': 't',
          'dateKey': 'd',
          'action': 'explode',
          'source': 'today',
          'tappedAt': DateTime.utc(2026),
        }),
        isNull,
      );
    });
  });

  group('recording through DailyLogRepository', () {
    late FakeFirestoreGateway gateway;
    late DailyLogRepository repo;
    late CompletionRecorder recorder;

    setUp(() {
      gateway = FakeFirestoreGateway();
      repo = DailyLogRepository(gateway, 'u1');
      recorder = CompletionRecorder(gateway, 'u1');
    });

    test('a check writes one event sharing the log\'s completedAt', () async {
      await repo.setCompleted('t1', '2026-07-13', completed: true);

      final events = await recorder.forTask('t1');
      expect(events, hasLength(1));
      final e = events.single;
      expect(e.action, CompletionAction.complete);
      expect(e.source, CompletionSource.today);
      expect(e.completedAfter, isTrue);
      final log = await repo.get('t1', '2026-07-13');
      expect(e.tappedAt, log!.completedAt);
    });

    test('un-checking is recorded as undo, not erased', () async {
      await repo.setCompleted('t1', '2026-07-13', completed: true);
      await repo.setCompleted('t1', '2026-07-13', completed: false);

      final events = await recorder.forTask('t1');
      expect(events.map((e) => e.action), [
        CompletionAction.complete,
        CompletionAction.undo,
      ]);
      expect(events.last.completedAfter, isFalse);
      expect(events.last.tappedAt.isBefore(events.first.tappedAt), isFalse);
    });

    test('intraday ticks record the running count and source', () async {
      await repo.addTick('t1', '2026-07-13', target: 2, max: 3);
      await repo.addTick(
        't1',
        '2026-07-13',
        target: 2,
        max: 3,
        source: CompletionSource.notification,
      );
      await repo.addTick('t1', '2026-07-13', target: 2, max: 3, delta: -1);

      final events = await recorder.forTask('t1');
      expect(events.map((e) => e.countAfter), [1, 2, 1]);
      expect(events.map((e) => e.completedAfter), [false, true, false]);
      expect(events.map((e) => e.source), [
        CompletionSource.today,
        CompletionSource.notification,
        CompletionSource.today,
      ]);
      expect(events.last.action, CompletionAction.undo);
    });

    test('backfill source and past dateKey are kept', () async {
      await repo.setCompleted(
        't1',
        '2026-07-01',
        completed: true,
        source: CompletionSource.backfill,
      );
      final e = (await recorder.forTask('t1')).single;
      expect(e.dateKey, '2026-07-01');
      expect(e.source, CompletionSource.backfill);
    });

    test('a failing event write never fails or blocks the tick', () async {
      final down = _EventsDownGateway();
      final r = DailyLogRepository(down, 'u1');
      await r.setCompleted('t1', '2026-07-13', completed: true);
      expect((await r.get('t1', '2026-07-13'))!.completed, isTrue);
    });

    test('events are scoped to their task', () async {
      await repo.setCompleted('t1', '2026-07-13', completed: true);
      await repo.setCompleted('t2', '2026-07-13', completed: true);
      expect(await recorder.forTask('t2'), hasLength(1));
    });
  });
}
