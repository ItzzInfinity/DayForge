import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/features/daily/data/daily_log_repository.dart';

import 'helpers/fakes.dart';

void main() {
  late FakeFirestoreGateway gateway;
  late DailyLogRepository repo;

  Future<void> seed(String date, int count, bool done) =>
      gateway.setDocument('users/u/tasks/t1/daily_logs/$date', {
        'date': date,
        'count': count,
        'completed': done,
        'completedAt': done ? DateTime.utc(2026, 7, 1) : null,
        'updatedAt': DateTime.utc(2026, 7, 2),
      });

  setUp(() {
    gateway = FakeFirestoreGateway();
    repo = DailyLogRepository(gateway, 'u');
  });

  test('flags follow the new target in both directions', () async {
    await seed('2026-07-10', 10, false); // now enough
    await seed('2026-07-11', 5, false); // still not
    await seed('2026-07-12', 9, true); // no longer enough at 12

    final up = await repo.recomputeCompletion('t1', target: 9);
    expect(up, 1);
    expect((await repo.get('t1', '2026-07-10'))!.completed, isTrue);
    expect((await repo.get('t1', '2026-07-11'))!.completed, isFalse);

    final down = await repo.recomputeCompletion('t1', target: 12);
    expect(down, 2); // 07-10 (10 < 12) and 07-12 (9 < 12)
    expect((await repo.get('t1', '2026-07-12'))!.completed, isFalse);
    expect((await repo.get('t1', '2026-07-12'))!.completedAt, isNull);
  });

  test('an already-correct log is not rewritten', () async {
    await seed('2026-07-10', 10, true);
    final before = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-10'];
    expect(await repo.recomputeCompletion('t1', target: 9), 0);
    expect(gateway.docs['users/u/tasks/t1/daily_logs/2026-07-10'], before);
  });

  test('only the requested days are touched', () async {
    await seed('2026-07-10', 10, false);
    await seed('2026-07-13', 10, false);
    final n = await repo.recomputeCompletion(
      't1',
      target: 9,
      only: (d) => d == '2026-07-13',
    );
    expect(n, 1);
    expect((await repo.get('t1', '2026-07-10'))!.completed, isFalse);
    expect((await repo.get('t1', '2026-07-13'))!.completed, isTrue);
  });

  test('a recompute is not a tap: no completion event is written', () async {
    await seed('2026-07-10', 10, false);
    await repo.recomputeCompletion('t1', target: 9);
    expect(
      gateway.docs.keys.where((k) => k.contains('completion_events')),
      isEmpty,
    );
  });
}
