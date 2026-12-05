import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show DartPluginRegistrant;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../core/utils/date_utils.dart';
import '../../features/daily/data/completion_recorder.dart';
import '../../features/daily/domain/completion_event.dart';
import '../../features/tasks/domain/task.dart';
import '../../firebase_options.dart';
import 'reminder_scheduler.dart';

/// Handles notification actions while the app process is NOT running
/// (Android only: actions with showsUserInterface=false arrive in a
/// background isolate). Snooze schedules a one-shot repeat; Mark completed
/// writes today's daily log straight to Firestore via the native SDK.
@pragma('vm:entry-point')
Future<void> notificationActionBackground(NotificationResponse response) async {
  // Every branch below calls into platform channels, which a freshly spawned
  // background isolate has not set up yet.
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  final payload = decodeReminderPayload(response.payload);
  if (payload == null) return;
  if (response.actionId == snoozeActionId) {
    tzdata.initializeTimeZones();
    await FlutterLocalNotificationsPlugin().zonedSchedule(
      id: snoozeNotificationId(response.id ?? 0),
      title: payload.title,
      body: payload.body,
      scheduledDate: tz.TZDateTime.now(
        tz.UTC,
      ).add(Duration(minutes: payload.minutes)),
      notificationDetails: LocalReminderScheduler.reminderDetails(
        payload.minutes,
        sound: payload.sound,
      ),
      payload: response.payload,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
  } else if (response.actionId == markDoneActionId) {
    await markCompletedFromBackground(
      payload.taskId,
      target: payload.target,
      maxPerDay: payload.maxPerDay,
      isIntraday: payload.isIntraday,
    );
  }
}

/// Ticks today's log for [taskId] from the Android background isolate:
/// same merge-safe document the Today screen writes, so nothing clobbers.
/// The signed-in user comes from the native Firebase SDK, which persists
/// sessions across processes; offline taps queue via Firestore persistence.
Future<void> markCompletedFromBackground(
  String taskId, {
  int target = 1,
  int? maxPerDay,
  bool isIntraday = false,
  CompletionSource source = CompletionSource.notificationBg,
}) async {
  // Stamped first: the tap time must not depend on how long auth takes.
  final now = DateTime.now();
  try {
    WidgetsFlutterBinding.ensureInitialized();
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    // A freshly spawned background isolate has no auth state yet: the native
    // SDK restores the persisted session asynchronously, so currentUser is
    // null for a moment right after initializeApp. Reading it immediately
    // would hit the "no user" branch and silently drop the tap. Wait for the
    // first hydrated auth state (bounded, so a genuinely signed-out user
    // still returns promptly).
    final auth = FirebaseAuth.instance;
    final user =
        auth.currentUser ??
        await auth
            .authStateChanges()
            .firstWhere((u) => u != null)
            .timeout(const Duration(seconds: 5), onTimeout: () => null);
    final uid = user?.uid;
    if (uid == null) {
      debugPrint('reminders: mark-done skipped, no signed-in user');
      return;
    }
    final dateKey = toDateKey(now);
    final firestore = FirebaseFirestore.instance;
    final doc = firestore.doc('users/$uid/tasks/$taskId/daily_logs/$dateKey');
    final existing = (await doc.get()).data();
    final previous =
        (existing?['count'] as int?) ??
        (((existing?['completed'] as bool?) ?? false) ? 1 : 0);
    // Intraday tasks count taps up to what the day can hold (which, under
    // the majority rule, is more than the target); a daily task is just done.
    final intraday = isIntraday || target > 1;
    final ceiling = (maxPerDay == null || maxPerDay < target)
        ? target
        : maxPerDay;
    final count = intraday ? (previous + 1).clamp(0, ceiling) : 1;
    final completed = count >= target;
    await doc.set({
      'date': dateKey,
      'count': count,
      'completed': completed,
      // Never overwrite the moment the day was first completed.
      if (completed && existing?['completedAt'] == null)
        'completedAt': now.toUtc(),
      'updatedAt': now.toUtc(),
    }, SetOptions(merge: true));
    final event = CompletionRecorder.build(
      taskId: taskId,
      dateKey: dateKey,
      action: intraday ? CompletionAction.tick : CompletionAction.complete,
      source: source,
      tappedAt: now,
      countAfter: count,
      completedAfter: completed,
    );
    try {
      await firestore
          .doc('users/$uid/completion_events/${event.id}')
          .set(event.toMap());
    } catch (e) {
      debugPrint('reminders: completion event not recorded: $e');
    }
    debugPrint(
      'reminders: recorded $taskId $count/$target for $dateKey '
      '(background)',
    );
  } catch (e) {
    debugPrint('reminders: background mark-done failed: $e');
  }
}

/// [ReminderScheduler] backed by flutter_local_notifications.
///
/// Times are scheduled as absolute UTC instants; in DST-observing zones a
/// repeating Android reminder can drift an hour until the next app launch
/// re-syncs it (no DST in IST, so not user-visible here).
class LocalReminderScheduler implements ReminderScheduler {
  final _plugin = FlutterLocalNotificationsPlugin();
  final _linuxTimers = <int, Timer>{};
  bool _initialized = false;

  /// Set by the app shell (AuthGate); handles Mark completed while the app
  /// runs, so providers refresh and the Today screen updates live.
  @override
  Future<void> Function(String taskId)? onMarkCompleted;

  static const _windowsDaysAhead = 7;

  Future<void> _init() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      linux: LinuxInitializationSettings(defaultActionName: 'Open'),
      windows: WindowsInitializationSettings(
        appName: 'DayForge',
        appUserModelId: 'com.itzzinfinity.advancedTodo',
        guid: '7f8a1e5c-4b2d-4f9a-9c3e-6d5b8a7c2e10',
      ),
    );
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: _onResponse,
      onDidReceiveBackgroundNotificationResponse: notificationActionBackground,
    );
    _initialized = true;
  }

  /// Notification touched or an action tapped while the app runs (always
  /// the case on Linux, where reminders only exist in-process; possible on
  /// Android too).
  Future<void> _onResponse(NotificationResponse response) async {
    // A plain touch dismisses the (persistent) reminder — that's the deal:
    // it stays in the tray until touched or marked completed.
    if (response.actionId == null) {
      if (response.id != null) await _plugin.cancel(id: response.id!);
      return;
    }
    final payload = decodeReminderPayload(response.payload);
    if (payload == null) return;

    if (response.actionId == markDoneActionId) {
      debugPrint('reminders: mark-done tapped for task ${payload.taskId}');
      if (response.id != null) await _plugin.cancel(id: response.id!);
      final handler = onMarkCompleted;
      if (handler != null) {
        await handler(payload.taskId);
      } else if (Platform.isAndroid) {
        await markCompletedFromBackground(
          payload.taskId,
          target: payload.target,
          maxPerDay: payload.maxPerDay,
          isIntraday: payload.isIntraday,
        );
      }
      return;
    }

    if (response.actionId != snoozeActionId) return;
    final id = snoozeNotificationId(response.id ?? 0);
    debugPrint(
      'reminders: snoozing id ${response.id} for '
      '${payload.minutes} min',
    );
    if (Platform.isLinux) {
      // No OS scheduling on Linux — an in-app timer re-shows it.
      _linuxTimers[id]?.cancel();
      _linuxTimers[id] = Timer(Duration(minutes: payload.minutes), () {
        _plugin.show(
          id: id,
          title: payload.title,
          body: payload.body,
          notificationDetails: reminderDetails(
            payload.minutes,
            sound: payload.sound,
          ),
          payload: response.payload,
        );
      });
    } else {
      await _plugin.zonedSchedule(
        id: id,
        title: payload.title,
        body: payload.body,
        scheduledDate: tz.TZDateTime.now(
          tz.UTC,
        ).add(Duration(minutes: payload.minutes)),
        notificationDetails: reminderDetails(
          payload.minutes,
          sound: payload.sound,
        ),
        payload: response.payload,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }

  @override
  Future<bool> requestPermission() async {
    if (kIsWeb) return false;
    await _init();
    if (Platform.isAndroid) {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await android?.requestNotificationsPermission() ?? false;
    }
    return true; // Windows/Linux have no runtime notification permission.
  }

  /// Android sound for [choice]; null means "the channel's default sound".
  static AndroidNotificationSound? _androidSound(ReminderSoundChoice choice) {
    if (choice.usesDeviceSound) {
      return UriAndroidNotificationSound(choice.deviceUri!);
    }
    final resource = choice.sound.resource;
    return resource == null
        ? null
        : RawResourceAndroidNotificationSound(resource);
  }

  /// Linux plays the bundled asset directly; a device URI is Android-only, so
  /// Linux falls back to the notification server's own sound.
  static LinuxNotificationSound? _linuxSound(ReminderSoundChoice choice) {
    final asset = choice.sound.assetPath;
    return asset == null ? null : AssetsLinuxSound(asset);
  }

  /// Windows has no custom audio outside MSIX packages, so the bundled tones
  /// map onto the closest built-in toast sounds.
  static WindowsNotificationAudio _windowsAudio(ReminderSoundChoice choice) {
    if (choice.isSilent) return WindowsNotificationAudio.silent();
    final preset = switch (choice.sound.id) {
      'alarm' || 'buzz' => WindowsNotificationSound.alarm2,
      'bell' || 'chime' => WindowsNotificationSound.reminder,
      'beep' => WindowsNotificationSound.im,
      _ => WindowsNotificationSound.defaultSound,
    };
    return WindowsNotificationAudio.preset(sound: preset);
  }

  /// Reminder details: Mark completed + Snooze buttons (Android + Linux;
  /// the Windows plugin has no action support, so toasts there are plain).
  /// On Android the notification is persistent (`ongoing`, no auto-cancel):
  /// it stays in the tray until touched or marked completed.
  ///
  /// The Android channel id varies with the chosen sound ([
  /// ReminderSoundChoice.channelKey]) because channels are immutable once
  /// created — reusing one id would freeze the very first sound forever.
  static NotificationDetails reminderDetails(
    int snoozeMinutes, {
    ReminderSoundChoice sound = const ReminderSoundChoice(),
  }) => NotificationDetails(
    android: AndroidNotificationDetails(
      sound.channelKey,
      'Daily reminders (${sound.label})',
      channelDescription: 'Reminds you to tick your daily tasks',
      importance: Importance.high,
      priority: Priority.high,
      ongoing: true,
      autoCancel: false,
      playSound: !sound.isSilent,
      sound: _androidSound(sound),
      audioAttributesUsage: sound.alarmVolume
          ? AudioAttributesUsage.alarm
          : AudioAttributesUsage.notification,
      actions: [
        AndroidNotificationAction(
          markDoneActionId,
          'Mark completed',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          snoozeActionId,
          'Snooze $snoozeMinutes min',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    ),
    linux: LinuxNotificationDetails(
      sound: _linuxSound(sound),
      suppressSound: sound.isSilent,
      actions: [
        LinuxNotificationAction(key: markDoneActionId, label: 'Mark completed'),
        LinuxNotificationAction(
          key: snoozeActionId,
          label: 'Snooze $snoozeMinutes min',
        ),
      ],
    ),
    windows: WindowsNotificationDetails(audio: _windowsAudio(sound)),
  );

  /// Plain details for one-off notifications (test notification / sound
  /// preview): same channel and sound as a real reminder, without the
  /// persistence and action buttons.
  static NotificationDetails _details(ReminderSoundChoice sound) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          sound.channelKey,
          'Daily reminders (${sound.label})',
          channelDescription: 'Reminds you to tick your daily tasks',
          importance: Importance.high,
          priority: Priority.high,
          playSound: !sound.isSilent,
          sound: _androidSound(sound),
          audioAttributesUsage: sound.alarmVolume
              ? AudioAttributesUsage.alarm
              : AudioAttributesUsage.notification,
        ),
        linux: LinuxNotificationDetails(
          sound: _linuxSound(sound),
          suppressSound: sound.isSilent,
        ),
        windows: WindowsNotificationDetails(audio: _windowsAudio(sound)),
      );

  String _bodyFor(Task task) => 'Time to tick "${task.title}" for today.';

  @override
  Future<void> showNow({
    required String title,
    required String body,
    ReminderSoundChoice sound = const ReminderSoundChoice(),
  }) async {
    await _init();
    await _plugin.show(
      id: 1, // fixed id: repeated tests replace rather than pile up
      title: title,
      body: body,
      notificationDetails: _details(sound),
    );
  }

  /// Cancels every scheduled notification except the ids in [keep].
  Future<void> _clearScheduled(Set<int> keep) async {
    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (!keep.contains(request.id)) await _plugin.cancel(id: request.id);
      }
    } catch (_) {
      // Platforms that cannot list pending requests (Linux/Windows) have no
      // OS-held snoozes to protect; clear everything.
      await _plugin.cancelAll();
    }
  }

  @override
  Future<void> sync(
    List<Task> tasks,
    DateTime now, {
    ReminderOptions options = const ReminderOptions(),
  }) async {
    final defaultTime = options.defaultTime;
    final snoozeMinutes = options.snoozeMinutes;
    final sound = options.sound;
    await _init();
    // Small task counts: clearing and re-adding is the simplest way to stay
    // correct across edits, archives, and expired tasks. The one thing that
    // must survive is a pending snooze: it is the user's own one-shot, and
    // ticking an unrelated task must not wipe it. A snooze is kept while its
    // task is still active and not yet done today.
    final todayKey0 = toDateKey(now);
    final keepSnoozeIds = <int>{
      for (final task in tasks)
        if (task.status == TaskStatus.active &&
            task.endDate.compareTo(todayKey0) >= 0 &&
            !options.completedToday.contains(task.id))
          snoozeNotificationId(
            stableNotificationId(task.id) * notificationSlotsPerTask,
          ),
    };
    await _clearScheduled(keepSnoozeIds);
    _linuxTimers.removeWhere((id, timer) {
      if (keepSnoozeIds.contains(id)) return false;
      timer.cancel();
      return true;
    });

    final todayKey = toDateKey(now);
    for (final task in tasks) {
      if (task.status != TaskStatus.active) continue;
      if (task.endDate.compareTo(todayKey) < 0) continue;
      final doneToday = options.completedToday.contains(task.id);
      final baseId = stableNotificationId(task.id) * notificationSlotsPerTask;
      final payload = encodeReminderPayload(
        title: 'DayForge',
        body: _bodyFor(task),
        minutes: snoozeMinutes,
        taskId: task.id,
        sound: sound,
        target: task.targetPerDay,
        maxPerDay: task.maxPerDay,
        isIntraday: task.recurrence.isIntraday,
      );
      // One reminder a day, or every slot of an intraday window. Either way
      // the same per-occurrence scheduling runs below.
      final times = reminderTimesFor(task, defaultTime: defaultTime);
      var slot = 0;

      if (Platform.isWindows) {
        await _scheduleWindowsWeek(
          task: task,
          times: times,
          now: now,
          baseId: baseId,
          snoozeMinutes: snoozeMinutes,
          payload: payload,
          sound: sound,
          doneToday: doneToday,
        );
      }

      for (final time
          in Platform.isWindows ? const <({int hour, int minute})>[] : times) {
        // Windows burns a slot per day per occurrence, so it may run out
        // before the week is up; the next launch schedules the rest.
        if (slot >= notificationSlotsPerTask - 1) break;
        final firstAt = nextReminderInstant(
          now,
          time.hour,
          time.minute,
          doneToday: doneToday,
        );
        // Ticked already, or the run ends before this slot comes round again.
        if (toDateKey(firstAt).compareTo(task.endDate) > 0) continue;

        if (Platform.isAndroid) {
          await _plugin.zonedSchedule(
            id: baseId + slot,
            title: 'DayForge',
            body: _bodyFor(task),
            scheduledDate: tz.TZDateTime.from(firstAt.toUtc(), tz.UTC),
            notificationDetails: reminderDetails(snoozeMinutes, sound: sound),
            payload: payload,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            matchDateTimeComponents: DateTimeComponents.time,
          );
          slot++;
        } else if (Platform.isLinux) {
          _scheduleLinuxTimer(
            task,
            time.hour,
            time.minute,
            baseId + slot,
            snoozeMinutes,
            payload,
            sound,
            doneToday: doneToday,
          );
          slot++;
        }
      }
      debugPrint(
        'reminders: armed "${task.title}" — ${times.length} time(s)/day '
        '(${task.recurrence.summary}, ids $baseId+, until ${task.endDate}, '
        'snooze ${snoozeMinutes}m${doneToday ? ', done today' : ''})',
      );
    }
  }

  /// Windows has no repeating toasts: schedule the coming week one-shot and
  /// refresh on every launch/sync.
  ///
  /// Days are the OUTER loop and times the inner one, so a task with many
  /// reminders a day spends its 63-slot budget on the nearest days first —
  /// today's later reminders are never starved by next week's early ones.
  Future<void> _scheduleWindowsWeek({
    required Task task,
    required List<({int hour, int minute})> times,
    required DateTime now,
    required int baseId,
    required int snoozeMinutes,
    required String payload,
    required ReminderSoundChoice sound,
    required bool doneToday,
  }) async {
    var slot = 0;
    for (var day = 0; day < _windowsDaysAhead; day++) {
      for (final time in times) {
        if (slot >= notificationSlotsPerTask - 1) return;
        final first = nextReminderInstant(
          now,
          time.hour,
          time.minute,
          doneToday: doneToday,
        );
        final when = DateTime(
          first.year,
          first.month,
          first.day + day,
          first.hour,
          first.minute,
        );
        if (toDateKey(when).compareTo(task.endDate) > 0) continue;
        await _plugin.zonedSchedule(
          id: baseId + slot,
          title: 'DayForge',
          body: _bodyFor(task),
          scheduledDate: tz.TZDateTime.from(when.toUtc(), tz.UTC),
          notificationDetails: reminderDetails(snoozeMinutes, sound: sound),
          payload: payload,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
        slot++;
      }
    }
  }

  /// Linux has no OS-level scheduling; fire from an in-app timer while the
  /// app is running, then re-arm for the next day.
  void _scheduleLinuxTimer(
    Task task,
    int hour,
    int minute,
    int id,
    int snoozeMinutes,
    String payload,
    ReminderSoundChoice sound, {
    bool doneToday = false,
    DateTime? after,
  }) {
    var now = DateTime.now();
    // Timers can wake a hair early; re-arming from "now" would then pick the
    // same minute again and fire twice. Never plan from before the instant
    // that just fired.
    if (after != null && now.isBefore(after)) now = after;
    final next = nextReminderInstant(now, hour, minute, doneToday: doneToday);
    if (toDateKey(next).compareTo(task.endDate) > 0) return;
    _linuxTimers[id] = Timer(next.difference(now), () async {
      try {
        await _plugin.show(
          id: id,
          title: 'DayForge',
          body: _bodyFor(task),
          notificationDetails: reminderDetails(snoozeMinutes, sound: sound),
          payload: payload,
        );
        debugPrint('reminders: fired "${task.title}" (id $id)');
      } catch (e) {
        debugPrint('reminders: show failed for "${task.title}": $e');
      } finally {
        _scheduleLinuxTimer(
          task,
          hour,
          minute,
          id,
          snoozeMinutes,
          payload,
          sound,
          after: next,
        );
      }
    });
  }
}
