import 'package:advanced_todo/core/build_info.dart';
import 'package:advanced_todo/app/reminder_sync.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/app/app.dart';
import 'package:advanced_todo/features/auth/domain/app_user.dart';
import 'package:advanced_todo/features/auth/domain/auth_repository.dart';
import 'package:advanced_todo/core/providers.dart';
import 'package:advanced_todo/features/auth/providers.dart';
import 'package:advanced_todo/features/export/providers.dart';
import 'package:advanced_todo/features/onboarding/providers.dart';
import 'package:advanced_todo/services/firestore/providers.dart';
import 'package:advanced_todo/services/notifications/providers.dart';

import 'helpers/fakes.dart';

Widget appWith(
  AuthRepository repo, {
  FakeFirestoreGateway? gateway,
  FakeReminderScheduler? scheduler,
  FakeExportSaver? exportSaver,
  FakeTutorialStore? tutorialStore,
  FakeDeviceSoundPicker? soundPicker,
}) {
  return ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(repo),
      firestoreGatewayProvider.overrideWithValue(
        gateway ?? FakeFirestoreGateway(),
      ),
      reminderSchedulerProvider.overrideWithValue(
        scheduler ?? FakeReminderScheduler(),
      ),
      exportSaverProvider.overrideWithValue(exportSaver ?? FakeExportSaver()),
      // Default "already seen": the first-run tour has its own tests.
      tutorialStoreProvider.overrideWithValue(
        tutorialStore ?? FakeTutorialStore(),
      ),
      // Desktop-like default: no system ringtone picker unless a test wants one.
      deviceSoundPickerProvider.overrideWithValue(
        soundPicker ?? FakeDeviceSoundPicker(isSupported: false),
      ),
      reminderSyncDebounceProvider.overrideWithValue(Duration.zero),
      currentDateProvider.overrideWithValue(DateTime(2026, 7, 13)),
    ],
    child: const AdvancedTodoApp(),
  );
}

/// Settings is a long lazy list — off-screen tiles are not built, so tests
/// that reach for one further down must scroll it into view first.
Future<void> scrollToKey(WidgetTester tester, Key key) async {
  await tester.dragUntilVisible(
    find.byKey(key),
    find.byType(Scrollable).first,
    const Offset(0, -120),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('signed out: shows the sign-in screen', (tester) async {
    await tester.pumpWidget(appWith(FakeAuthRepository()));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('email')), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('the password field can be revealed and hidden again', (
    tester,
  ) async {
    await tester.pumpWidget(appWith(FakeAuthRepository()));
    await tester.pumpAndSettle();

    EditableText passwordField() => tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('password')),
        matching: find.byType(EditableText),
      ),
    );
    final toggle = find.byKey(const Key('toggle-password-visibility'));

    // Hidden by default, offering the "show" affordance.
    expect(passwordField().obscureText, isTrue);
    expect(tester.widget<IconButton>(toggle).tooltip, 'Show password');

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(passwordField().obscureText, isFalse);
    expect(tester.widget<IconButton>(toggle).tooltip, 'Hide password');

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(passwordField().obscureText, isTrue);
  });

  testWidgets('forgot password sends a reset link for the typed address', (
    tester,
  ) async {
    final repo = FakeAuthRepository();
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('email')), 'a@b.com');
    await tester.tap(find.byKey(const Key('forgot-password')));
    await tester.pumpAndSettle();

    // The dialog starts from what was already typed.
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('reset-email')))
          .controller!
          .text,
      'a@b.com',
    );
    await tester.tap(find.byKey(const Key('send-reset')));
    await tester.pumpAndSettle();

    expect(repo.resetRequests, ['a@b.com']);
    // Deliberately non-committal about whether the account exists.
    expect(find.textContaining('If a@b.com has an account'), findsOneWidget);
  });

  testWidgets('forgot password rejects a malformed address', (tester) async {
    final repo = FakeAuthRepository();
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('forgot-password')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('reset-email')), 'nope');
    await tester.tap(find.byKey(const Key('send-reset')));
    await tester.pumpAndSettle();

    expect(find.text('Enter a valid email'), findsOneWidget);
    expect(repo.resetRequests, isEmpty);
  });

  testWidgets('a failed reset surfaces the error', (tester) async {
    final repo = FakeAuthRepository()
      ..resetError = const AuthException(
        'Network error. Check your connection.',
      );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('email')), 'a@b.com');
    await tester.tap(find.byKey(const Key('forgot-password')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('send-reset')));
    await tester.pumpAndSettle();

    expect(find.text('Network error. Check your connection.'), findsOneWidget);
  });

  testWidgets(
    'signing in navigates to Today and creates the profile document',
    (tester) async {
      final gateway = FakeFirestoreGateway();
      await tester.pumpWidget(appWith(FakeAuthRepository(), gateway: gateway));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('email')), 'a@b.com');
      await tester.enterText(find.byKey(const Key('password')), 'secret1');
      await tester.tap(find.byKey(const Key('submit')));
      await tester.pumpAndSettle();

      expect(find.text('Today · 2026-07-13'), findsOneWidget);
      expect(gateway.docs['users/test-uid']?['email'], 'a@b.com');
    },
  );

  testWidgets('already signed in: goes straight to Today; sign-out returns', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    expect(find.text('Today · 2026-07-13'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('a@b.com'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('sign-out')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.byKey(const Key('sign-out')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sign-out')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('email')), findsOneWidget);
  });

  testWidgets('all navigation destinations reach their screens', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No tasks yet'), findsOneWidget);

    await tester.tap(find.text('Progress'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No tasks to track yet'), findsOneWidget);

    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    expect(find.text('Today · 2026-07-13'), findsOneWidget);
  });

  testWidgets('add-task flow: form creates a task that shows in the list', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    await tester.pumpWidget(appWith(repo, gateway: gateway));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No tasks yet'), findsOneWidget);

    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('task-title')), 'Meditate');
    await tester.enterText(find.byKey(const Key('task-duration')), '7');
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    // Back on the Tasks tab with the new task listed.
    expect(find.text('Meditate'), findsOneWidget);
    expect(
      find.textContaining('2026-07-13 → 2026-07-19 · 7 days'),
      findsOneWidget,
    );

    // And it was persisted under the signed-in user (the gateway also
    // holds the users/u profile doc created on sign-in).
    final taskDoc = gateway.docs.entries.singleWhere(
      (e) => e.key.startsWith('users/u/tasks/'),
    );
    expect(taskDoc.value['title'], 'Meditate');
    expect(taskDoc.value['durationDays'], 7);
  });

  testWidgets('"N times a day" derives the interval and the majority target', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    await tester.pumpWidget(appWith(repo, gateway: gateway));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('task-title')), 'Drink water');

    await tester.scrollUntilVisible(
      find.byKey(const Key('task-repeat')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Several times'));
    await tester.pumpAndSettle();

    // Say the count instead of the gap: 5 across the 08:00–20:00 window.
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-repeat-by')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('N times a day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('task-reps')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5× a day').last);
    await tester.pumpAndSettle();

    // 720 minutes / 4 gaps = 3 hours, and no target typed ⇒ majority of 5.
    expect(
      tester.widget<Text>(find.byKey(const Key('task-repeat-summary'))).data,
      'Every 3 hours, 08:00–20:00 · 3 of 5 a day (over half)',
    );

    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    final recurrence =
        gateway.docs.entries
                .singleWhere((e) => e.key.startsWith('users/u/tasks/'))
                .value['recurrence']
            as Map<String, dynamic>;
    expect(recurrence['intervalMinutes'], 180);
    // Nothing is stored for the target: the majority rule is derived, so a
    // task keeps following it rather than freezing today's number.
    expect(recurrence['targetPerDay'], isNull);
  });

  testWidgets('creating a "many times a day" task stores its window', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    await tester.pumpWidget(appWith(repo, gateway: gateway));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('task-title')), 'Drink water');

    // Reminder time disappears: intraday tasks take their times from the
    // window instead.
    expect(find.byKey(const Key('task-reminder')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-repeat')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Several times'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('task-reminder')), findsNothing);

    await tester.enterText(find.byKey(const Key('task-target')), '8');
    await tester.pumpAndSettle();
    // Default window 08:00–20:00 every 90 min ⇒ 9 reminders, target 8.
    expect(
      tester.widget<Text>(find.byKey(const Key('task-repeat-summary'))).data,
      'Every 1h 30m, 08:00–20:00 · 8 of 9 a day',
    );

    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    final doc = gateway.docs.entries
        .singleWhere((e) => e.key.startsWith('users/u/tasks/'))
        .value;
    final recurrence = doc['recurrence'] as Map<String, dynamic>;
    expect(recurrence['kind'], 'intraday');
    expect(recurrence['startTime'], '08:00');
    expect(recurrence['endTime'], '20:00');
    expect(recurrence['intervalMinutes'], 90);
    expect(recurrence['targetPerDay'], 8);
  });

  testWidgets('creating a target-days task pins its goal', (tester) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    await tester.pumpWidget(appWith(repo, gateway: gateway));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('task-title')), 'Meditate');
    await tester.enterText(find.byKey(const Key('task-duration')), '21');
    await tester.scrollUntilVisible(
      find.byKey(const Key('rule-targetDays')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('rule-targetDays')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    final doc = gateway.docs.entries
        .singleWhere((e) => e.key.startsWith('users/u/tasks/'))
        .value;
    expect(doc['completionMode'], 'targetDays');
    // Pinned now, so later end-date extensions cannot move the goal.
    expect(doc['targetDays'], 21);
  });

  testWidgets(
    'a target-days task that fell behind rolls its end date forward',
    (tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      final gateway = FakeFirestoreGateway();
      // Started 3 days ago, 3-day goal, nothing ticked ⇒ must run to
      // 2026-07-15 (day 1 of the remaining three is today).
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'startDate': '2026-07-11',
        'durationDays': 3,
        'completionMode': 'targetDays',
        'targetDays': 3,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 11),
        'updatedAt': DateTime.utc(2026, 7, 11),
      };
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      expect(gateway.docs['users/u/tasks/t1']!['durationDays'], 5);

      await tester.tap(find.text('Tasks'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-07-11 → 2026-07-15'), findsOneWidget);
      expect(find.textContaining('target 3 done'), findsOneWidget);
    },
  );

  testWidgets('the completion rule can be changed on an existing task', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    gateway.docs['users/u/tasks/t1'] = {
      'title': 'Meditate',
      'startDate': '2026-07-13',
      'durationDays': 7,
      'status': 'active',
      'createdAt': DateTime.utc(2026, 7, 13),
      'updatedAt': DateTime.utc(2026, 7, 13),
    };
    await tester.pumpWidget(appWith(repo, gateway: gateway));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('task-menu-t1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit task'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('rule-targetDays')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('rule-targetDays')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    expect(gateway.docs['users/u/tasks/t1']!['completionMode'], 'targetDays');
    expect(gateway.docs['users/u/tasks/t1']!['targetDays'], 7);
  });

  testWidgets('creating a task re-syncs reminders with the new task', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final scheduler = FakeReminderScheduler();
    await tester.pumpWidget(appWith(repo, scheduler: scheduler));
    await tester.pumpAndSettle();

    // Initial task-list load triggers a sync (empty list).
    expect(scheduler.syncedTaskLists, isNotEmpty);
    expect(scheduler.syncedTaskLists.last, isEmpty);

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('task-title')), 'Stretch');
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    expect(scheduler.syncedTaskLists.last.map((t) => t.title), ['Stretch']);
    // Permission is asked once there is something to remind about.
    expect(scheduler.permissionRequests, 1);
  });

  testWidgets(
    'notification "Mark completed" handler ticks today\'s log for the task',
    (tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      final gateway = FakeFirestoreGateway();
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'startDate': '2026-07-13',
        'durationDays': 7,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 1),
        'updatedAt': DateTime.utc(2026, 7, 1),
      };
      final scheduler = FakeReminderScheduler();
      await tester.pumpWidget(
        appWith(repo, gateway: gateway, scheduler: scheduler),
      );
      await tester.pumpAndSettle();

      // AuthGate must have installed the foreground mark-completed handler.
      expect(scheduler.onMarkCompleted, isNotNull);
      await scheduler.onMarkCompleted!('t1');
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'];
      expect(log, isNotNull);
      expect(log!['completed'], isTrue);
      expect(log['completedAt'], isNotNull);

      // The Today screen reflects it without a manual refresh: everything is
      // done, so the banner shows and the card sits behind the toggle.
      expect(find.byKey(const Key('all-done-banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('completed-toggle')));
      await tester.pumpAndSettle();
      final checkbox = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('tick-t1')),
      );
      expect(checkbox.value, isTrue);
    },
  );

  testWidgets('notification tap on an intraday task counts a tick and records '
      'its source and time', (tester) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    gateway.docs['users/u/tasks/t9'] = {
      'title': 'Water',
      'startDate': '2026-07-13',
      'durationDays': 7,
      'status': 'active',
      'recurrence': {
        'kind': 'intraday',
        'startTime': '08:00',
        'endTime': '16:00',
        'intervalMinutes': 60,
        'targetPerDay': 3,
      },
      'createdAt': DateTime.utc(2026, 7, 1),
      'updatedAt': DateTime.utc(2026, 7, 1),
    };
    // 7 of 9 already logged: a tap must raise it, never clamp it to target.
    gateway.docs['users/u/tasks/t9/daily_logs/2026-07-13'] = {
      'date': '2026-07-13',
      'count': 7,
      'completed': true,
      'completedAt': DateTime.utc(2026, 7, 13, 5),
      'updatedAt': DateTime.utc(2026, 7, 13, 5),
    };
    final scheduler = FakeReminderScheduler();
    await tester.pumpWidget(
      appWith(repo, gateway: gateway, scheduler: scheduler),
    );
    await tester.pumpAndSettle();

    await scheduler.onMarkCompleted!('t9');
    await tester.pumpAndSettle();

    final log = gateway.docs['users/u/tasks/t9/daily_logs/2026-07-13']!;
    expect(log['count'], 8);
    expect(log['completedAt'], DateTime.utc(2026, 7, 13, 5));
    final event = gateway.docs.entries
        .singleWhere((e) => e.key.startsWith('users/u/completion_events/'))
        .value;
    expect(event['source'], 'notification');
    expect(event['action'], 'tick');
    expect(event['countAfter'], 8);
    expect(event['tappedAt'], isA<DateTime>());
  });

  group('Settings preferences', () {
    testWidgets(
      'toggling reminders off persists and cancels scheduled reminders',
      (tester) async {
        final repo = FakeAuthRepository(
          initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
        );
        final gateway = FakeFirestoreGateway();
        gateway.docs['users/u/tasks/t1'] = {
          'title': 'Meditate',
          'startDate': '2026-07-13',
          'durationDays': 7,
          'status': 'active',
          'createdAt': DateTime.utc(2026, 7, 1),
          'updatedAt': DateTime.utc(2026, 7, 1),
        };
        final scheduler = FakeReminderScheduler();
        await tester.pumpWidget(
          appWith(repo, gateway: gateway, scheduler: scheduler),
        );
        await tester.pumpAndSettle();

        // Initial sync includes the active task.
        expect(scheduler.syncedTaskLists.last, hasLength(1));

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('notifications-enabled')));
        await tester.pumpAndSettle();

        expect(
          gateway.docs['users/u/settings/app']?['notificationsEnabled'],
          false,
        );
        expect(scheduler.syncedTaskLists.last, isEmpty);
      },
    );

    testWidgets('theme mode selection applies to MaterialApp and persists', (
      tester,
    ) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      final gateway = FakeFirestoreGateway();
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      MaterialApp app() => tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app().themeMode, ThemeMode.system);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await scrollToKey(tester, const Key('theme-mode'));
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();

      expect(gateway.docs['users/u/settings/app']?['themeMode'], 'dark');
      expect(app().themeMode, ThemeMode.dark);
    });

    testWidgets('saved default duration pre-fills the add-task form', (
      tester,
    ) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      final gateway = FakeFirestoreGateway();
      gateway.docs['users/u/settings/app'] = {
        'defaultDurationDays': 30,
        'defaultReminderTime': '08:00',
        'notificationsEnabled': true,
        'themeMode': 'system',
      };
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tasks'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('add-task')));
      await tester.pumpAndSettle();

      final field = tester.widget<TextFormField>(
        find.byKey(const Key('task-duration')),
      );
      expect(field.controller!.text, '30');
    });
  });

  testWidgets('settings names the running build', (tester) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await scrollToKey(tester, const Key('about-build'));

    // Tests run without the Makefile's --dart-define stamps, so this is the
    // unstamped case; release artifacts show "build <count>.<sha>".
    expect(
      find.text('DayForge ${BuildInfo.version} (dev build)'),
      findsOneWidget,
    );
  });

  testWidgets('settings test-notification tile fires an immediate one', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final scheduler = FakeReminderScheduler();
    await tester.pumpWidget(appWith(repo, scheduler: scheduler));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await scrollToKey(tester, const Key('test-notification'));
    await tester.tap(find.byKey(const Key('test-notification')));
    await tester.pumpAndSettle();

    expect(scheduler.shownNow, hasLength(1));
    expect(scheduler.shownNow.single, contains('Test notification'));
  });

  testWidgets(
    'picking a reminder sound persists it, previews it and re-syncs',
    (tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      final gateway = FakeFirestoreGateway();
      final scheduler = FakeReminderScheduler();
      await tester.pumpWidget(
        appWith(repo, gateway: gateway, scheduler: scheduler),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      // Default is the alarm tone — reminders exist to be noticed.
      expect(find.text('Alarm (loud)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('reminder-sound')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sound-preview-chime')));
      await tester.pumpAndSettle();
      expect(scheduler.shownSounds.last.sound.id, 'chime');

      await tester.tap(find.byKey(const Key('sound-chime')));
      await tester.pumpAndSettle();

      expect(gateway.docs['users/u/settings/app']?['reminderSoundId'], 'chime');
      expect(scheduler.lastOptions?.sound.sound.id, 'chime');
    },
  );

  testWidgets('device sound pick stores the URI and label (Android only)', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    final scheduler = FakeReminderScheduler();
    final picker = FakeDeviceSoundPicker(
      result: (uri: 'content://media/alarm/7', label: 'Oxygen'),
    );
    await tester.pumpWidget(
      appWith(
        repo,
        gateway: gateway,
        scheduler: scheduler,
        soundPicker: picker,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reminder-sound')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('sound-device')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sound-device')));
    await tester.pumpAndSettle();

    final saved = gateway.docs['users/u/settings/app']!;
    expect(saved['reminderSoundId'], 'device');
    expect(saved['deviceSoundUri'], 'content://media/alarm/7');
    expect(saved['deviceSoundLabel'], 'Oxygen');
    expect(scheduler.lastOptions?.sound.usesDeviceSound, isTrue);
    expect(find.text('Oxygen'), findsOneWidget);
  });

  testWidgets('platforms without a system picker do not offer one', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reminder-sound')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sound-device')), findsNothing);
  });

  testWidgets('alarm volume switch persists and reaches the scheduler', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    final gateway = FakeFirestoreGateway();
    final scheduler = FakeReminderScheduler();
    await tester.pumpWidget(
      appWith(repo, gateway: gateway, scheduler: scheduler),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('alarm-volume')));
    await tester.pumpAndSettle();

    expect(gateway.docs['users/u/settings/app']?['alarmVolume'], false);
    expect(scheduler.lastOptions?.sound.alarmVolume, isFalse);
  });

  testWidgets('changing snooze duration re-syncs reminders with it', (
    tester,
  ) async {
    final scheduler = FakeReminderScheduler();
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo, scheduler: scheduler));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('snooze-duration')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('snooze-30')));
    await tester.pumpAndSettle();

    expect(find.text('30 minutes'), findsOneWidget);
    expect(scheduler.lastSnoozeMinutes, 30);
  });

  testWidgets('add-task form rejects a missing title and bad duration', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('task-duration')), '0');
    await tester.scrollUntilVisible(
      find.byKey(const Key('task-submit')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('task-submit')));
    await tester.pumpAndSettle();

    expect(find.text('Enter a title'), findsOneWidget);
    expect(find.text('Enter a number of days (1 or more)'), findsOneWidget);
  });

  group('Today screen', () {
    Map<String, dynamic> seedTask(String title, String startDate, int days) => {
      'title': title,
      'description': null,
      'category': null,
      'startDate': startDate,
      'durationDays': days,
      'reminderTime': null,
      'status': 'active',
      'createdAt': DateTime.utc(2026, 7, 1),
      'updatedAt': DateTime.utc(2026, 7, 1),
    };

    late FakeFirestoreGateway gateway;
    late FakeReminderScheduler scheduler;

    setUp(() {
      gateway = FakeFirestoreGateway();
      scheduler = FakeReminderScheduler();
      gateway.docs['users/u/tasks/t1'] = seedTask('Meditate', '2026-07-13', 7);
      gateway.docs['users/u/tasks/t2'] = seedTask(
        'Future task',
        '2026-08-01',
        7,
      );
    });

    Future<void> pumpSignedIn(WidgetTester tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(
        appWith(repo, gateway: gateway, scheduler: scheduler),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('lists only tasks active today', (tester) async {
      await pumpSignedIn(tester);

      expect(find.text('Meditate'), findsOneWidget);
      expect(find.text('Day 1 of 7'), findsOneWidget);
      expect(find.text('Future task'), findsNothing);
      // Daily quote card renders (bundled fallback in tests — no network).
      expect(find.byKey(const Key('daily-quote')), findsOneWidget);
    });

    testWidgets('ticking the checkbox persists the daily log', (tester) async {
      await pumpSignedIn(tester);

      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'];
      expect(log, isNotNull);
      expect(log!['completed'], isTrue);
      expect(log['completedAt'], isNotNull);

      // The ticked card moved behind the Completed toggle — expand it once
      // the encouragement snackbar (4s) no longer covers the bottom row.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('completed-toggle')));
      await tester.pumpAndSettle();

      // Unticking clears completedAt but keeps the doc. (Re-read: the fake
      // gateway replaces the stored map on every merge write.)
      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pumpAndSettle();
      final unticked = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'];
      expect(unticked!['completed'], isFalse);
      expect(unticked['completedAt'], isNull);
      expect(unticked['date'], '2026-07-13');
    });

    testWidgets(
      'ticking early drops today\'s reminder; unticking restores it',
      (tester) async {
        await pumpSignedIn(tester);

        // Before the tick the task is armed for today.
        expect(scheduler.lastOptions?.completedToday, isEmpty);

        await tester.tap(find.byKey(const ValueKey('tick-t1')));
        await tester.pumpAndSettle();

        expect(scheduler.lastOptions?.completedToday, contains('t1'));

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('completed-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('tick-t1')));
        await tester.pumpAndSettle();

        expect(scheduler.lastOptions?.completedToday, isEmpty);
      },
    );

    testWidgets('an intraday task counts ticks up to its daily target', (
      tester,
    ) async {
      gateway.docs['users/u/tasks/t3'] = {
        ...seedTask('Drink water', '2026-07-13', 21),
        'recurrence': {
          'kind': 'intraday',
          'startTime': '08:00',
          'endTime': '20:00',
          'intervalMinutes': 240,
          'targetPerDay': 3,
        },
      };
      await pumpSignedIn(tester);

      expect(find.byKey(const ValueKey('count-t3')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('count-t3'))).data,
        '0/3',
      );

      await tester.tap(find.byKey(const ValueKey('tick-t3')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('count-t3'))).data,
        '1/3',
      );
      var log = gateway.docs['users/u/tasks/t3/daily_logs/2026-07-13']!;
      expect(log['count'], 1);
      expect(log['completed'], isFalse);
      // Partial progress must not silence the rest of the day's reminders.
      expect(scheduler.lastOptions?.completedToday, isNot(contains('t3')));

      await tester.tap(find.byKey(const ValueKey('tick-t3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tick-t3')));
      await tester.pumpAndSettle();

      log = gateway.docs['users/u/tasks/t3/daily_logs/2026-07-13']!;
      expect(log['count'], 3);
      expect(log['completed'], isTrue);
      expect(scheduler.lastOptions?.completedToday, contains('t3'));

      // Undo one: the day is no longer complete and reminders come back.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('completed-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('untick-t3')));
      await tester.pumpAndSettle();

      log = gateway.docs['users/u/tasks/t3/daily_logs/2026-07-13']!;
      expect(log['count'], 2);
      expect(log['completed'], isFalse);
      expect(scheduler.lastOptions?.completedToday, isNot(contains('t3')));
    });

    testWidgets('a ticked card lingers, then moves behind Completed today', (
      tester,
    ) async {
      await pumpSignedIn(tester);

      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pump(const Duration(milliseconds: 100));
      // Still in the list, not yet filed away.
      expect(find.byKey(const ValueKey('tick-t1')), findsOneWidget);
      expect(find.byKey(const Key('completed-toggle')), findsNothing);

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('completed-toggle')), findsOneWidget);
    });

    testWidgets('a note typed just before ticking is not lost', (tester) async {
      await pumpSignedIn(tester);

      await tester.enterText(
        find.byKey(const ValueKey('remark-t1')),
        'quick note',
      );
      // No submit, no focus change: straight to the checkbox, which
      // collapses the card.
      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13']!;
      expect(log['remark'], 'quick note');
      expect(log['completed'], isTrue);
    });

    testWidgets('a pause in typing saves the note without leaving the field', (
      tester,
    ) async {
      await pumpSignedIn(tester);

      await tester.enterText(
        find.byKey(const ValueKey('remark-t1')),
        'typed then paused',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'];
      expect(log!['remark'], 'typed then paused');
    });

    testWidgets('submitting a remark persists it beside the checkbox', (
      tester,
    ) async {
      await pumpSignedIn(tester);

      await tester.enterText(
        find.byKey(const ValueKey('remark-t1')),
        'went well',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'];
      expect(log!['remark'], 'went well');
    });

    testWidgets('Progress tab shows streak and completion for a task', (
      tester,
    ) async {
      // 2 completed days ending today, 1 elapsed day missed (Jul 11).
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12'] = {
        'date': '2026-07-12',
        'completed': true,
        'updatedAt': DateTime.utc(2026, 7, 12),
      };
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = {
        'date': '2026-07-13',
        'completed': true,
        'updatedAt': DateTime.utc(2026, 7, 13),
      };
      await pumpSignedIn(tester);

      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      // Task started 2026-07-13 (day 1), so elapsed=1... this task starts
      // today per seedTask; streak counts both ticked days.
      expect(find.byKey(const ValueKey('streak-t1')), findsOneWidget);
      expect(find.text('2 days'), findsOneWidget);
      expect(find.byKey(const ValueKey('completion-t1')), findsOneWidget);
      // Future task appears too (not archived), showing its start date.
      expect(find.text('Starts 2026-08-01'), findsOneWidget);
    });

    testWidgets('Progress heatmap plots per-day tick counts', (tester) async {
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12'] = {
        'date': '2026-07-12',
        'completed': true,
        'updatedAt': DateTime.utc(2026, 7, 12),
      };
      await pumpSignedIn(tester);

      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('activity-heatmap')), findsOneWidget);
      final cell = find.byKey(const ValueKey('heat-2026-07-12'));
      expect(cell, findsOneWidget);
      final tooltip = tester.widget<Tooltip>(
        find.ancestor(of: cell, matching: find.byType(Tooltip)).first,
      );
      expect(tooltip.message, '1 done · 2026-07-12');
      // Untouched days plot zero; future days have no cell at all.
      final emptyTooltip = tester.widget<Tooltip>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('heat-2026-07-11')),
              matching: find.byType(Tooltip),
            )
            .first,
      );
      expect(emptyTooltip.message, '0 done · 2026-07-11');
      expect(find.byKey(const ValueKey('heat-2026-07-14')), findsNothing);
    });

    testWidgets(
      'heatmap adapts: no overflow in portrait, beside the cards on desktop',
      (tester) async {
        await pumpSignedIn(tester);

        // One heat cell exists per rendered (non-future) day, so counting
        // them measures how many week columns the grid chose to show.
        int cellCount() => tester
            .widgetList(
              find.byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key as ValueKey<String>).value.startsWith('heat-'),
              ),
            )
            .length;

        // Mobile portrait: everything must fit — a RenderFlex overflow here
        // fails the test with an exception.
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.tap(find.text('Progress'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('activity-heatmap')), findsOneWidget);
        expect(find.byKey(const ValueKey('heat-2026-07-13')), findsOneWidget);
        final narrowCells = cellCount();

        expect(narrowCells, greaterThan(0));

        // Desktop width: two columns — the activity grid sits beside the task
        // cards instead of above them.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpAndSettle();
        final heat = tester.getRect(find.byKey(const Key('activity-heatmap')));
        final card = tester.getRect(
          find.byKey(const ValueKey('progress-card-t1')),
        );
        expect(card.left, greaterThanOrEqualTo(heat.right));
      },
    );

    testWidgets('task detail shows the calendar and remark history', (
      tester,
    ) async {
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = {
        'date': '2026-07-13',
        'completed': true,
        'remark': 'went well',
        'updatedAt': DateTime.utc(2026, 7, 13),
      };
      await pumpSignedIn(tester);

      await tester.tap(find.text('Tasks'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('task-tile-t1')));
      await tester.pumpAndSettle();

      // Calendar month for the task range (Jul 13–19) is shown.
      expect(find.text('July 2026'), findsOneWidget);

      // Day numbers scale with the circle (readable, capped 12–22) and the
      // grid itself stays ≤420px wide even on desktop-width surfaces.
      final dayText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('cal-2026-07-13')),
          matching: find.text('13'),
        ),
      );
      expect(dayText.style?.fontSize, greaterThanOrEqualTo(12));
      expect(dayText.style?.fontSize, lessThanOrEqualTo(22));
      expect(
        tester.getSize(find.byType(GridView).first).width,
        lessThanOrEqualTo(420),
      );

      // Tapping the completed day shows the remark.
      await tester.tap(find.byKey(const ValueKey('cal-2026-07-13')));
      await tester.pumpAndSettle();
      expect(find.text('Completed — went well'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10)); // dismiss dialog
      await tester.pumpAndSettle();

      // History list (below the calendar) shows the logged day + remark.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('history-2026-07-13')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.byKey(const ValueKey('history-2026-07-13')), findsOneWidget);
      expect(find.text('went well'), findsOneWidget);
    });

    testWidgets('existing log state is shown on load', (tester) async {
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = {
        'date': '2026-07-13',
        'completed': true,
        'remark': 'done early',
        'completedAt': DateTime.utc(2026, 7, 13, 6),
        'updatedAt': DateTime.utc(2026, 7, 13, 6),
      };
      await pumpSignedIn(tester);

      // Pre-completed → hidden behind the Completed toggle; expand it.
      await tester.tap(find.byKey(const Key('completed-toggle')));
      await tester.pumpAndSettle();
      final checkbox = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('tick-t1')),
      );
      expect(checkbox.value, isTrue);
      expect(find.text('done early'), findsOneWidget);
    });

    testWidgets(
      'ticked tasks hide behind the Completed header until expanded',
      (tester) async {
        gateway.docs['users/u/tasks/t3'] = seedTask('Journal', '2026-07-13', 7);
        gateway.docs['users/u/tasks/t3/daily_logs/2026-07-13'] = {
          'date': '2026-07-13',
          'completed': true,
          'updatedAt': DateTime.utc(2026, 7, 13),
        };
        await pumpSignedIn(tester);

        // Completed Journal is hidden; only the header with its count shows.
        expect(find.text('Completed today (1)'), findsOneWidget);
        expect(find.text('Journal'), findsNothing);
        expect(find.byKey(const Key('all-done-banner')), findsNothing);

        // Expanding reveals it below pending Meditate and the header.
        await tester.tap(find.byKey(const Key('completed-toggle')));
        await tester.pumpAndSettle();
        final meditateY = tester.getTopLeft(find.text('Meditate')).dy;
        final headerY = tester
            .getTopLeft(find.byKey(const Key('completed-header')))
            .dy;
        final journalY = tester.getTopLeft(find.text('Journal')).dy;
        expect(meditateY, lessThan(headerY));
        expect(headerY, lessThan(journalY));

        // Collapsing hides it again.
        await tester.tap(find.byKey(const Key('completed-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('Journal'), findsNothing);
      },
    );

    testWidgets('ticking the last pending task centres the congrats banner and '
        'hides the completed tasks', (tester) async {
      await pumpSignedIn(tester);
      expect(find.byKey(const Key('all-done-banner')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('all-done-banner')), findsOneWidget);
      expect(find.text('All done for today!'), findsOneWidget);
      // Ticking also pops an encouragement quote snackbar.
      expect(find.textContaining('✓ '), findsOneWidget);
      // The banner sits centred on the screen, not at the top.
      final bannerCenter = tester.getCenter(
        find.byKey(const Key('all-done-banner')),
      );
      final screen = tester.getSize(find.byType(Scaffold).first);
      expect(bannerCenter.dy, greaterThan(screen.height * 0.25));
      expect(bannerCenter.dy, lessThan(screen.height * 0.75));
      // The ticked task is tucked away until the header is expanded.
      expect(find.byKey(const ValueKey('tick-t1')), findsNothing);

      // Expand once the snackbar (4s) clears the bottom row, then untick:
      // the task returns to pending and the banner goes.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('completed-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tick-t1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('all-done-banner')), findsNothing);
    });
  });

  group('Tasks tab management', () {
    late FakeFirestoreGateway gateway;

    Map<String, dynamic> seed(
      String title,
      String status, {
      String? category,
    }) => {
      'title': title,
      'category': category,
      'startDate': '2026-07-13',
      'durationDays': 7,
      'status': status,
      'createdAt': DateTime.utc(2026, 7, 1),
      'updatedAt': DateTime.utc(2026, 7, 1),
    };

    setUp(() {
      gateway = FakeFirestoreGateway();
      gateway.docs['users/u/tasks/t1'] = seed(
        'Meditate',
        'active',
        category: 'health',
      );
      gateway.docs['users/u/tasks/t2'] = seed('Old habit', 'archived');
      gateway.docs['users/u/tasks/t3'] = seed(
        'Read book',
        'active',
        category: 'learning',
      );
    });

    Future<void> pumpTasksTab(WidgetTester tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tasks'));
      await tester.pumpAndSettle();
    }

    testWidgets('defaults to active; archived tasks never appear here', (
      tester,
    ) async {
      await pumpTasksTab(tester);

      expect(find.text('Meditate'), findsOneWidget);
      expect(find.text('Old habit'), findsNothing);
      // The archived filter chip is gone entirely.
      expect(find.byKey(const Key('filter-archived')), findsNothing);

      // Even the All filter hides archived tasks.
      await tester.tap(find.byKey(const Key('filter-all')));
      await tester.pumpAndSettle();
      expect(find.text('Old habit'), findsNothing);
    });

    testWidgets('tapping the selected status chip again resets to All', (
      tester,
    ) async {
      gateway.docs['users/u/tasks/t4'] = seed('Done thing', 'completed');
      await pumpTasksTab(tester);

      // Default filter Active hides the completed task.
      expect(find.text('Done thing'), findsNothing);

      // Second tap on the already-selected Active chip → back to All.
      await tester.tap(find.byKey(const Key('filter-active')));
      await tester.pumpAndSettle();
      expect(find.text('Done thing'), findsOneWidget);
      expect(find.text('Meditate'), findsOneWidget);
    });

    testWidgets('a failed archive tells the user and changes nothing', (
      tester,
    ) async {
      final failing = WriteFailingGateway();
      failing.docs.addAll(gateway.docs);
      gateway = failing;
      await pumpTasksTab(tester);

      failing.failWrites = true;
      await tester.tap(find.byKey(const ValueKey('task-menu-t1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Could not update the task.'), findsOneWidget);
      expect(failing.docs['users/u/tasks/t1']!['status'], 'active');
      expect(find.text('Meditate'), findsOneWidget);
    });

    Future<void> openEdit(WidgetTester tester, String id) async {
      await tester.tap(find.byKey(ValueKey('task-menu-$id')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
    }

    Future<void> saveEdit(WidgetTester tester) async {
      await tester.scrollUntilVisible(
        find.byKey(const Key('task-submit')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('task-submit')));
      await tester.pumpAndSettle();
    }

    testWidgets('the menu no longer has the one-off change dialogs', (
      tester,
    ) async {
      await pumpTasksTab(tester);
      await tester.tap(find.byKey(const ValueKey('task-menu-t1')));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Change reminder time'), findsNothing);
      expect(find.text('Change deadline'), findsNothing);
      expect(find.text('Completion rule'), findsNothing);
    });

    testWidgets('Edit opens the form pre-filled and saves changes in place', (
      tester,
    ) async {
      await pumpTasksTab(tester);
      await openEdit(tester, 't1');

      expect(find.widgetWithText(AppBar, 'Edit task'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('task-title')))
            .controller!
            .text,
        'Meditate',
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('task-duration')))
            .controller!
            .text,
        '7',
      );

      await tester.enterText(
        find.byKey(const Key('task-title')),
        'Meditate well',
      );
      await saveEdit(tester);

      final doc = gateway.docs['users/u/tasks/t1']!;
      expect(doc['title'], 'Meditate well');
      // Same document, not a copy: status, dates and creation time survive.
      expect(doc['status'], 'active');
      expect(doc['startDate'], '2026-07-13');
      expect(doc['createdAt'], DateTime.utc(2026, 7, 1));
      expect(
        gateway.docs.keys.where(
          (k) => k.startsWith('users/u/tasks/') && !k.contains('/daily_logs'),
        ),
        hasLength(3),
      );
      expect(find.text('Meditate well'), findsOneWidget);
    });

    testWidgets('Edit sets a per-task reminder time', (tester) async {
      await pumpTasksTab(tester);
      await openEdit(tester, 't1');

      await tester.scrollUntilVisible(
        find.byKey(const Key('task-reminder')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('task-reminder')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK')); // accept the pre-filled 08:00
      await tester.pumpAndSettle();
      await saveEdit(tester);

      expect(gateway.docs['users/u/tasks/t1']!['reminderTime'], '08:00');
    });

    testWidgets('Edit recomputes the end date from a new duration', (
      tester,
    ) async {
      await pumpTasksTab(tester);

      // t1 runs 2026-07-13 + 7 days → ends 2026-07-19.
      Finder inTile(String text) => find.descendant(
        of: find.byKey(const ValueKey('task-tile-t1')),
        matching: find.textContaining(text),
      );
      expect(inTile('→ 2026-07-19 · 7 days'), findsOneWidget);

      await openEdit(tester, 't1');
      await tester.enterText(find.byKey(const Key('task-duration')), '13');
      await saveEdit(tester);

      expect(gateway.docs['users/u/tasks/t1']!['durationDays'], 13);
      expect(inTile('→ 2026-07-25 · 13 days'), findsOneWidget);
    });

    Map<String, dynamic> intraday15() => {
      ...gateway.docs['users/u/tasks/t1']!,
      'recurrence': {
        'kind': 'intraday',
        'startTime': '08:00',
        'endTime': '20:00',
        'intervalMinutes': 45,
        'targetPerDay': 15,
      },
    };

    Map<String, dynamic> dayLog(String date, int count, {bool done = false}) =>
        {
          'date': date,
          'count': count,
          'completed': done,
          if (done) 'completedAt': DateTime.utc(2026, 7, 1, 12),
          'updatedAt': DateTime.utc(2026, 7, 1, 18),
        };

    testWidgets('clearing a too-strict target re-judges today and past days', (
      tester,
    ) async {
      gateway.docs['users/u/tasks/t1'] = intraday15();
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12'] = dayLog(
        '2026-07-12',
        10,
      );
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = dayLog(
        '2026-07-13',
        10,
      );
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-11'] = dayLog(
        '2026-07-11',
        5,
      );
      await pumpTasksTab(tester);
      await openEdit(tester, 't1');

      await tester.scrollUntilVisible(
        find.byKey(const Key('task-target')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(find.byKey(const Key('task-target')), '');
      await saveEdit(tester);

      Map<String, dynamic> log(String d) =>
          gateway.docs['users/u/tasks/t1/daily_logs/$d']!;
      // 9 of 17 is the majority: 10 ticks now count, 5 still do not.
      expect(log('2026-07-13')['completed'], isTrue);
      expect(log('2026-07-12')['completed'], isTrue);
      expect(log('2026-07-11')['completed'], isFalse);
      // A newly completed day takes the time it was last written, not null.
      expect(log('2026-07-12')['completedAt'], DateTime.utc(2026, 7, 1, 18));
    });

    testWidgets('with the switch off only today is re-judged', (tester) async {
      gateway.docs['users/u/tasks/t1'] = intraday15();
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12'] = dayLog(
        '2026-07-12',
        10,
      );
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = dayLog(
        '2026-07-13',
        10,
      );
      await pumpTasksTab(tester);
      await openEdit(tester, 't1');

      await tester.scrollUntilVisible(
        find.byKey(const Key('task-recalculate-past')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(find.byKey(const Key('task-target')), '');
      await tester.tap(find.byKey(const Key('task-recalculate-past')));
      await tester.pumpAndSettle();
      await saveEdit(tester);

      expect(
        gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13']!['completed'],
        isTrue,
      );
      expect(
        gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12']!['completed'],
        isFalse,
      );
    });

    testWidgets(
      'a stricter target un-completes a day that no longer qualifies',
      (tester) async {
        gateway.docs['users/u/tasks/t1'] = {
          ...intraday15(),
          'recurrence': {
            'kind': 'intraday',
            'startTime': '08:00',
            'endTime': '20:00',
            'intervalMinutes': 45,
          },
        };
        gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = dayLog(
          '2026-07-13',
          9,
          done: true,
        );
        await pumpTasksTab(tester);
        await openEdit(tester, 't1');

        await tester.scrollUntilVisible(
          find.byKey(const Key('task-target')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(find.byKey(const Key('task-target')), '12');
        await saveEdit(tester);

        final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13']!;
        expect(log['completed'], isFalse);
        expect(log['completedAt'], isNull);
      },
    );

    testWidgets(
      'Edit keeps an every-45-minutes schedule and explains a strict target',
      (tester) async {
        gateway.docs['users/u/tasks/t1'] = {
          ...gateway.docs['users/u/tasks/t1']!,
          'recurrence': {
            'kind': 'intraday',
            'startTime': '08:00',
            'endTime': '20:00',
            'intervalMinutes': 45,
            'targetPerDay': 15,
          },
        };
        await pumpTasksTab(tester);
        await openEdit(tester, 't1');

        await tester.scrollUntilVisible(
          find.byKey(const Key('task-target-result')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        String result() => tester
            .widget<Text>(find.byKey(const Key('task-target-result')))
            .data!;
        // 08:00–20:00 every 45 min is 17 reminders; a typed 15 means 15 needed.
        expect(result(), contains('only at 15 of 17'));
        expect(result(), contains('just 9'));

        // Clearing the field switches back to the majority rule.
        await tester.enterText(find.byKey(const Key('task-target')), '');
        await tester.pumpAndSettle();
        expect(result(), contains('9 of 17'));
        await saveEdit(tester);

        final recurrence =
            gateway.docs['users/u/tasks/t1']!['recurrence']
                as Map<String, dynamic>;
        expect(recurrence['intervalMinutes'], 45);
        expect(recurrence['targetPerDay'], isNull);
      },
    );

    testWidgets(
      'new task takes suggested and custom categories; they persist',
      (tester) async {
        await pumpTasksTab(tester);

        await tester.tap(find.byKey(const Key('add-task')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('task-title')), 'Guitar');

        // One suggested chip + one custom category.
        await tester.tap(find.byKey(const Key('cat-Health')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('task-category')), 'Music');
        await tester.tap(find.byKey(const Key('add-category')));
        await tester.pumpAndSettle();
        // The custom chip appears selected.
        expect(find.byKey(const Key('cat-Music')), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(const Key('task-submit')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const Key('task-submit')));
        await tester.pumpAndSettle();

        final doc = gateway.docs.entries
            .singleWhere(
              (e) =>
                  e.key.startsWith('users/u/tasks/') &&
                  e.value['title'] == 'Guitar',
            )
            .value;
        expect(doc['categories'], ['Health', 'Music']);
        // The new categories join the Tasks filter chips.
        expect(find.byKey(const Key('filter-cat-Music')), findsOneWidget);
      },
    );

    testWidgets('Progress filters tasks by category', (tester) async {
      await pumpTasksTab(tester);
      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      // Both active tasks show, with their (migrated) category chips.
      expect(find.byKey(const ValueKey('progress-card-t1')), findsOneWidget);
      expect(find.byKey(const ValueKey('progress-card-t3')), findsOneWidget);

      await tester.tap(find.byKey(const Key('progress-cat-health')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('progress-card-t1')), findsOneWidget);
      expect(find.byKey(const ValueKey('progress-card-t3')), findsNothing);

      // Deselecting the chip restores everything.
      await tester.tap(find.byKey(const Key('progress-cat-health')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('progress-card-t3')), findsOneWidget);
    });

    testWidgets('Settings → Archived tasks lists, restores and deletes', (
      tester,
    ) async {
      await pumpTasksTab(tester);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('archived-tasks')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.byKey(const Key('archived-tasks')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('archived-tasks')));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'Archived tasks'), findsOneWidget);
      expect(find.text('Old habit'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('restore-t2')));
      await tester.pumpAndSettle();
      expect(gateway.docs['users/u/tasks/t2']?['status'], 'active');
      expect(find.textContaining('Nothing archived'), findsOneWidget);
    });

    testWidgets('search and category filters narrow the list', (tester) async {
      await pumpTasksTab(tester);

      await tester.enterText(find.byKey(const Key('task-search')), 'read');
      await tester.pumpAndSettle();
      expect(find.text('Read book'), findsOneWidget);
      expect(find.text('Meditate'), findsNothing);

      await tester.enterText(find.byKey(const Key('task-search')), '');
      await tester.tap(find.byKey(const Key('filter-cat-health')));
      await tester.pumpAndSettle();
      expect(find.text('Meditate'), findsOneWidget);
      expect(find.text('Read book'), findsNothing);
    });

    testWidgets('menu marks a task completed', (tester) async {
      await pumpTasksTab(tester);

      await tester.tap(find.byKey(const ValueKey('task-menu-t1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark completed'));
      await tester.pumpAndSettle();

      expect(gateway.docs['users/u/tasks/t1']?['status'], 'completed');
      // Default filter is Active, so it disappears from view.
      expect(find.text('Meditate'), findsNothing);
    });

    testWidgets('delete requires confirmation and removes logs', (
      tester,
    ) async {
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-13'] = {
        'date': '2026-07-13',
        'completed': true,
        'updatedAt': DateTime.utc(2026, 7, 13),
      };
      await pumpTasksTab(tester);

      await tester.tap(find.byKey(const ValueKey('task-menu-t1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-delete')));
      await tester.pumpAndSettle();

      expect(gateway.docs.containsKey('users/u/tasks/t1'), isFalse);
      expect(
        gateway.docs.containsKey('users/u/tasks/t1/daily_logs/2026-07-13'),
        isFalse,
      );
      expect(find.text('Meditate'), findsNothing);
    });
  });

  group('Onboarding and layout polish', () {
    testWidgets(
      'first run: Today explains the loop and its button adds a task',
      (tester) async {
        final repo = FakeAuthRepository(
          initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
        );
        await tester.pumpWidget(appWith(repo));
        await tester.pumpAndSettle();

        expect(find.text('Build a habit in three steps'), findsOneWidget);

        await tester.tap(find.byKey(const Key('onboarding-add-task')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('task-title')), 'Stretch');
        await tester.scrollUntilVisible(
          find.byKey(const Key('task-submit')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const Key('task-submit')));
        await tester.pumpAndSettle();

        // Back on Today: the new task is active immediately, onboarding gone.
        expect(find.text('Stretch'), findsOneWidget);
        expect(find.text('Build a habit in three steps'), findsNothing);
      },
    );

    testWidgets('tasks with none active today get a distinct empty state', (
      tester,
    ) async {
      final gateway = FakeFirestoreGateway();
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Future task',
        'startDate': '2026-08-01',
        'durationDays': 7,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 1),
        'updatedAt': DateTime.utc(2026, 7, 1),
      };
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Nothing scheduled for today'),
        findsOneWidget,
      );
      expect(find.text('Build a habit in three steps'), findsNothing);
    });

    testWidgets('desktop width: list content is capped, not edge-to-edge', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final gateway = FakeFirestoreGateway();
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'startDate': '2026-07-13',
        'durationDays': 7,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 1),
        'updatedAt': DateTime.utc(2026, 7, 1),
      };
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      final listWidth = tester.getSize(find.byType(ListView).first).width;
      // Today and Progress may use two columns, so they get the wider cap.
      expect(listWidth, lessThanOrEqualTo(1280));
    });
  });

  group('Wide and accessible layout', () {
    Map<String, dynamic> activeTask(String title) => {
      'title': title,
      'startDate': '2026-07-13',
      'durationDays': 7,
      'status': 'active',
      'createdAt': DateTime.utc(2026, 7, 1),
      'updatedAt': DateTime.utc(2026, 7, 1),
    };

    testWidgets('Today puts task cards in two columns on a big window', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final gateway = FakeFirestoreGateway()
        ..docs['users/u/tasks/a'] = activeTask('Alpha')
        ..docs['users/u/tasks/b'] = activeTask('Beta');
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      final a = tester.getRect(find.byKey(const ValueKey('tick-a')));
      final b = tester.getRect(find.byKey(const ValueKey('tick-b')));
      // Same row, different columns — whichever order the list sorts them.
      expect((a.top - b.top).abs(), lessThan(40));
      expect((a.left - b.left).abs(), greaterThan(300));
    });

    testWidgets('Today stays one column on a phone-width window', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final gateway = FakeFirestoreGateway()
        ..docs['users/u/tasks/a'] = activeTask('Alpha')
        ..docs['users/u/tasks/b'] = activeTask('Beta');
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      final a = tester.getRect(find.byKey(const ValueKey('tick-a')));
      final b = tester.getRect(find.byKey(const ValueKey('tick-b')));
      expect((a.left - b.left).abs(), lessThan(5));
    });

    testWidgets('the Completed today toggle announces its expanded state', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final gateway = FakeFirestoreGateway()
        ..docs['users/u/tasks/a'] = activeTask('Alpha')
        ..docs['users/u/tasks/a/daily_logs/2026-07-13'] = {
          'date': '2026-07-13',
          'completed': true,
          'count': 1,
          'updatedAt': DateTime.utc(2026, 7, 13),
        }
        ..docs['users/u/tasks/b'] = activeTask('Beta');
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      final node = tester.getSemantics(
        find.byKey(const Key('completed-toggle')),
      );
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isExpanded.name, 'isFalse');
      handle.dispose();
    });
  });

  group('Error and retry', () {
    testWidgets('failed task load shows a friendly retry that recovers', (
      tester,
    ) async {
      final gateway = FlakyFirestoreGateway();
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'startDate': '2026-07-13',
        'durationDays': 7,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 1),
        'updatedAt': DateTime.utc(2026, 7, 1),
      };
      gateway.failCollectionReads = true;

      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      // Today (first tab) uses the failing tasksProvider.
      expect(find.text('Could not load your tasks.'), findsOneWidget);
      // Friendly message, not the exception's toString.
      expect(find.text('Backend unavailable'), findsOneWidget);
      expect(find.textContaining('FirestoreGatewayException'), findsNothing);

      gateway.failCollectionReads = false;
      await tester.tap(find.byKey(const Key('retry')));
      await tester.pumpAndSettle();

      expect(find.text('Meditate'), findsOneWidget);
      expect(find.byKey(const Key('retry')), findsNothing);
    });
  });

  group('Export data', () {
    late FakeFirestoreGateway gateway;
    late FakeExportSaver saver;

    setUp(() {
      gateway = FakeFirestoreGateway();
      saver = FakeExportSaver();
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'startDate': '2026-07-10',
        'durationDays': 7,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 10),
        'updatedAt': DateTime.utc(2026, 7, 10),
      };
      gateway.docs['users/u/tasks/t1/daily_logs/2026-07-12'] = {
        'date': '2026-07-12',
        'completed': true,
        'remark': 'good session',
        'completedAt': DateTime.utc(2026, 7, 12, 8),
        'updatedAt': DateTime.utc(2026, 7, 12, 8),
      };
    });

    Future<void> openExportDialog(WidgetTester tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(
        appWith(repo, gateway: gateway, exportSaver: saver),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('export-data')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.byKey(const Key('export-data')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-data')));
      await tester.pumpAndSettle();
    }

    testWidgets('JSON export hands the full dataset to the saver', (
      tester,
    ) async {
      await openExportDialog(tester);

      await tester.tap(find.byKey(const Key('export-json')));
      await tester.pumpAndSettle();

      final export = saver.saved.single;
      expect(export.fileName, 'dayforge_export_2026-07-13.json');
      final parsed = jsonDecode(export.content) as Map<String, dynamic>;
      final task = (parsed['tasks'] as List).single as Map<String, dynamic>;
      expect(task['title'], 'Meditate');
      expect(
        ((task['dailyLogs'] as List).single as Map)['remark'],
        'good session',
      );
      expect(find.text('Exported to /fake/export'), findsOneWidget);
    });

    testWidgets('CSV export produces log rows; cancel reports it', (
      tester,
    ) async {
      await openExportDialog(tester);
      await tester.tap(find.byKey(const Key('export-csv')));
      await tester.pumpAndSettle();

      expect(saver.saved.single.fileName, 'dayforge_export_2026-07-13.csv');
      expect(
        saver.saved.single.content,
        contains('t1,Meditate,,active,2026-07-10,2026-07-16,7,2026-07-12'),
      );

      // Second run: the user cancels the save dialog. Let the first
      // snackbar's 4s timer expire so the cancel message isn't queued.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      saver.destination = null;
      await tester.tap(find.byKey(const Key('export-data')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-markdown')));
      await tester.pumpAndSettle();

      expect(saver.saved, hasLength(1)); // nothing new captured
      expect(find.text('Export cancelled.'), findsOneWidget);
    });
  });

  testWidgets('wide layout uses a navigation rail, narrow uses a bottom bar', (
    tester,
  ) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    tester.view.physicalSize = const Size(400, 800);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('the + button is on every tab except Settings', (tester) async {
    final repo = FakeAuthRepository(
      initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
    );
    await tester.pumpWidget(appWith(repo));
    await tester.pumpAndSettle();

    // Today
    expect(find.byKey(const Key('add-task-today')), findsOneWidget);
    // Tasks
    await tester.tap(find.byIcon(Icons.checklist_outlined));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('add-task')), findsOneWidget);
    // Progress
    await tester.tap(find.byIcon(Icons.insights_outlined));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('add-task-progress')), findsOneWidget);
    // Settings: no + button (all other tabs are offstage in the stack).
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingActionButton), findsNothing);

    // The Today FAB opens the add-task form.
    await tester.tap(find.byIcon(Icons.today_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-task-today')));
    await tester.pumpAndSettle();
    expect(find.text('New task'), findsOneWidget);
  });

  testWidgets('invalid form input is rejected before hitting the repo', (
    tester,
  ) async {
    await tester.pumpWidget(appWith(FakeAuthRepository()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('email')), 'not-an-email');
    await tester.enterText(find.byKey(const Key('password')), '123');
    await tester.tap(find.byKey(const Key('submit')));
    await tester.pumpAndSettle();

    expect(find.text('Enter a valid email'), findsOneWidget);
    expect(find.text('Password must be at least 6 characters'), findsOneWidget);
  });

  group('First-run tutorial', () {
    testWidgets('spotlights each section, NEXT walks the tabs, DONE ends it', (
      tester,
    ) async {
      final store = FakeTutorialStore(seen: false);
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, tutorialStore: store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tutorial-overlay')), findsOneWidget);
      expect(find.text('Today — your daily checklist'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tutorial-next')));
      await tester.pumpAndSettle();
      expect(find.text('Tasks — add and manage'), findsOneWidget);
      // The tour switches to the tab it describes.
      expect(find.byKey(const Key('add-task')), findsOneWidget);

      await tester.tap(find.byKey(const Key('tutorial-next')));
      await tester.pumpAndSettle();
      expect(find.text('Progress — watch it grow'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tutorial-next')));
      await tester.pumpAndSettle();
      expect(find.text('Settings — make it yours'), findsOneWidget);
      expect(find.text('DONE'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tutorial-next')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tutorial-overlay')), findsNothing);
      expect(store.seen, isTrue);
    });

    testWidgets('Skip ends the tour immediately and marks it seen', (
      tester,
    ) async {
      final store = FakeTutorialStore(seen: false);
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, tutorialStore: store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tutorial-overlay')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tutorial-skip')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tutorial-overlay')), findsNothing);
      expect(store.seen, isTrue);
    });

    testWidgets('a device that has seen the tour never shows it', (
      tester,
    ) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo)); // default store: seen
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tutorial-overlay')), findsNothing);
    });
  });

  group('Backfill task history', () {
    late FakeFirestoreGateway gateway;

    setUp(() {
      gateway = FakeFirestoreGateway();
      // Started 5 days before "today" (2026-07-13), so 6 backfillable days.
      gateway.docs['users/u/tasks/t1'] = {
        'title': 'Meditate',
        'description': null,
        'category': null,
        'startDate': '2026-07-08',
        'durationDays': 21,
        'reminderTime': null,
        'status': 'active',
        'createdAt': DateTime.utc(2026, 7, 13),
        'updatedAt': DateTime.utc(2026, 7, 13),
      };
    });

    Future<void> openBackfill(WidgetTester tester) async {
      final repo = FakeAuthRepository(
        initialUser: const AppUser(uid: 'u', email: 'a@b.com'),
      );
      await tester.pumpWidget(appWith(repo, gateway: gateway));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('advanced-section')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.byKey(const Key('advanced-section')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('advanced-section')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('backfill-history')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('backfill-history')));
      await tester.pumpAndSettle();
    }

    testWidgets('ticking a past day writes its daily log', (tester) async {
      await openBackfill(tester);

      expect(find.text('Backfill task history'), findsWidgets);
      await tester.tap(find.byKey(const Key('backfill-task')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Meditate').last);
      await tester.pumpAndSettle();

      // Newest first: today tops the list; a past day is further down.
      await tester.tap(find.byKey(const ValueKey('backfill-2026-07-10')));
      await tester.pumpAndSettle();

      final log = gateway.docs['users/u/tasks/t1/daily_logs/2026-07-10'];
      expect(log, isNotNull);
      expect(log!['completed'], isTrue);
      expect(log['completedAt'], isNotNull);
    });

    testWidgets('day list covers start..today only — no future days', (
      tester,
    ) async {
      await openBackfill(tester);

      await tester.tap(find.byKey(const Key('backfill-task')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Meditate').last);
      await tester.pumpAndSettle();

      // 6 days: 2026-07-08 .. 2026-07-13 (today), newest first.
      expect(find.text('2026-07-13 · today'), findsOneWidget);
      expect(find.byKey(const ValueKey('backfill-2026-07-14')), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('backfill-2026-07-08')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Day 1 of 21'), findsOneWidget);
      expect(find.byKey(const ValueKey('backfill-2026-07-07')), findsNothing);
    });
  });
}
