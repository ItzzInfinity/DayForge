import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/features/daily/data/daily_log_repository.dart';
import 'package:advanced_todo/features/daily/domain/daily_log.dart';
import 'package:advanced_todo/features/progress/domain/progress_calculator.dart';
import 'package:advanced_todo/features/tasks/data/task_repository.dart';
import 'package:advanced_todo/features/tasks/domain/recurrence.dart';
import 'package:advanced_todo/features/tasks/domain/task.dart';
import 'package:advanced_todo/services/firestore/firestore_value_codec.dart';

import 'helpers/fakes.dart';

Map<String, dynamic> taskDoc({Object? duration = 7, Object? start}) => {
  'title': 'Meditate',
  'startDate': start ?? '2026-07-13',
  'durationDays': duration,
  'status': 'active',
  'createdAt': DateTime.utc(2026, 7, 1),
  'updatedAt': DateTime.utc(2026, 7, 1),
};

void main() {
  group('progress is capped at the task window', () {
    test('logs after a shortened deadline cannot exceed 100%', () {
      final task = Task.fromMap('t1', taskDoc(duration: 3)); // 13..15
      final logs = [
        for (final d in [
          '2026-07-13',
          '2026-07-14',
          '2026-07-15',
          '2026-07-16',
        ])
          DailyLog(date: d, completed: true, updatedAt: DateTime.utc(2026)),
      ];
      final p = calculateProgress(
        task: task,
        logs: logs,
        today: DateTime(2026, 7, 20),
      );
      expect(p.completedDays, 3);
      expect(p.elapsedDays, 3);
      expect(p.completionPercent, 1.0);
    });
  });

  group('tolerant parsing', () {
    test('a whole number stored as a double still loads', () {
      final task = Task.fromMap('t1', taskDoc(duration: 21.0));
      expect(task.durationDays, 21);
    });

    test('missing timestamps load instead of throwing', () {
      final map = taskDoc()..remove('createdAt');
      expect(Task.fromMap('t1', map).createdAt.millisecondsSinceEpoch, 0);
    });

    test('a task with no startDate is rejected, not half-built', () {
      final map = taskDoc()..remove('startDate');
      expect(() => Task.fromMap('t1', map), throwsFormatException);
    });

    test('one corrupt task document does not hide the others', () async {
      final gateway = FakeFirestoreGateway();
      gateway.docs['users/u/tasks/good'] = taskDoc();
      gateway.docs['users/u/tasks/bad'] = taskDoc()..remove('durationDays');
      final tasks = await TaskRepository(gateway, 'u').getAll();
      expect(tasks.map((t) => t.id), ['good']);
    });

    test('a negative stored interval (old reversed-window bug) is clamped', () {
      final r = Recurrence.fromMap({
        'kind': 'intraday',
        'startTime': '20:00',
        'endTime': '08:00',
        'intervalMinutes': -719,
      });
      expect(r.intervalMinutes, 1);
    });

    test('unsupported Firestore value types decode to null', () {
      expect(
        decodeValue({
          'geoPointValue': {'latitude': 1.0, 'longitude': 2.0},
        }),
        isNull,
      );
    });
  });

  group('backfilling an intraday day', () {
    test('completes the day at its target, not at one tick', () async {
      final gateway = FakeFirestoreGateway();
      final repo = DailyLogRepository(gateway, 'u');
      await repo.setCompleted(
        't1',
        '2026-07-10',
        completed: true,
        completedCount: 5,
      );
      var log = (await repo.get('t1', '2026-07-10'))!;
      expect(log.count, 5);
      expect(log.completed, isTrue);

      await repo.setCompleted('t1', '2026-07-10', completed: false);
      log = (await repo.get('t1', '2026-07-10'))!;
      expect(log.count, 0);
    });
  });
}
