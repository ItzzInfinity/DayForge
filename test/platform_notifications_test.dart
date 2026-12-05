import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/core/utils/hash.dart';
import 'package:advanced_todo/services/notifications/local_reminder_scheduler.dart';
import 'package:advanced_todo/services/notifications/reminder_scheduler.dart';

void main() {
  test('fnv1a32 matches the published test vectors', () {
    expect(fnv1a32(''), 0x811c9dc5);
    expect(fnv1a32('a'), 0xe40c292c);
    expect(fnv1a32('foobar'), 0xbf9cf968);
  });

  test('notification ids stay stable and inside the slot budget', () {
    final id = stableNotificationId('task-1');
    expect(id, stableNotificationId('task-1'));
    expect(id, lessThanOrEqualTo(0xFFFFFF));
    expect(id * notificationSlotsPerTask, lessThan(0x7FFFFFFF));
  });

  test('a real reminder is persistent with Mark completed + Snooze', () {
    final details = LocalReminderScheduler.reminderDetails(15);
    final android = details.android!;
    expect(android.ongoing, isTrue);
    expect(android.autoCancel, isFalse);
    expect(android.actions!.map((a) => a.title), [
      'Mark completed',
      'Snooze 15 min',
    ]);
    expect(details.linux!.actions.map((a) => a.label), [
      'Mark completed',
      'Snooze 15 min',
    ]);
  });

  test('AndroidNotificationAction ids match the dispatch constants', () {
    final ids = LocalReminderScheduler.reminderDetails(
      10,
    ).android!.actions!.map((a) => a.id);
    expect(ids, [markDoneActionId, snoozeActionId]);
  });
}
