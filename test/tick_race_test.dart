import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/features/daily/data/daily_log_repository.dart';
import 'package:advanced_todo/services/firestore/firestore_gateway.dart';

import 'helpers/fakes.dart';

/// A gateway with network-like latency, so overlapping calls actually
/// interleave (the plain fake answers instantly and hides races).
class _SlowGateway extends FakeFirestoreGateway {
  @override
  Future<Map<String, dynamic>?> getDocument(String path) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return super.getDocument(path);
  }

  @override
  Future<void> setDocument(
    String path,
    Map<String, dynamic> data, {
    bool merge = false,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return super.setDocument(path, data, merge: merge);
  }
}

void main() {
  test(
    'rapid ticks are all counted and the day completes at the majority',
    () async {
      final FirestoreGateway gateway = _SlowGateway();
      final repo = DailyLogRepository(gateway, 'u');

      // 15 reminders a day ⇒ majority target 8; tap + eight times quickly,
      // without waiting for each write.
      await Future.wait([
        for (var i = 0; i < 8; i++)
          repo.addTick('t1', '2026-07-13', target: 8, max: 15),
      ]);

      final log = (await repo.get('t1', '2026-07-13'))!;
      expect(log.count, 8);
      expect(log.completed, isTrue);
    },
  );

  test(
    'ticks from two repository instances (UI + notification) do not collide',
    () async {
      final gateway = _SlowGateway();
      final a = DailyLogRepository(gateway, 'u');
      final b = DailyLogRepository(gateway, 'u');
      await Future.wait([
        a.addTick('t1', '2026-07-13', target: 3, max: 5),
        b.addTick('t1', '2026-07-13', target: 3, max: 5),
        a.addTick('t1', '2026-07-13', target: 3, max: 5),
      ]);
      final log = (await a.get('t1', '2026-07-13'))!;
      expect(log.count, 3);
      expect(log.completed, isTrue);
    },
  );
}
