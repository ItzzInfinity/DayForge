# Changelog

All notable changes to DayForge. Format: [Keep a Changelog](https://keepachangelog.com/);
versions follow `pubspec.yaml`.

## [1.5.0] - 2026-12-06

### Added
- **Edit any task.** The task menu's new **Edit** opens the same form as the
  + button, pre-filled, so title, description, categories, start date,
  duration, reminder time, repeat schedule, target and completion rule can
  all be changed in one place. It replaces the separate "Change reminder
  time", "Change deadline" and "Completion rule" items.
- The add/edit form now states in plain numbers what completes a day, e.g.
  "The day completes at 9 of 17 ticks (majority rule)", and warns when a
  custom target is stricter than the majority rule.

- **Recalculate days already logged.** Editing an intraday task's target
  re-judges today's log, and (switch on by default) earlier days too, so
  days with enough ticks under the new target count as done. No completion
  events are written for this.

### Fixed
- **Quick taps on + could be lost**, leaving the stored count (and the
  day's completion) behind what the screen showed. Updates to one day's log
  now run one at a time.
- A target typed as "15" on a task with 17 reminders meant all 15 were
  needed, not a majority; the form now makes that visible before saving.

## [1.4.0] - 2026-12-05

The result of a full project audit (2026-12-05): the critical reminder and
data bugs are fixed, completion taps are now recorded with timestamps,
Firestore is locked down, and the UI is smoother and more accessible.

### Added
- **Completion history.** Every tap on complete / tick / undo is recorded in
  a new append-only `completion_events` collection: what happened, where it
  came from (Today screen, notification, notification while the app was
  closed, backfill), the exact time, the timezone offset and the day's count
  afterwards. Un-ticking is recorded too, not erased.
- **Two-column layouts** from 900 px wide: task cards side by side on Today,
  the activity grid beside the task cards on Progress, the calendar beside
  the history on task detail.
- Activity heatmap now has **month labels**, and tapping a cell shows its
  tooltip (touch screens have no hover).
- **Search clear button** on the Tasks tab.
- **Release signing** from `android/key.properties` (see
  `docs/release-signing.md`).
- A Firestore **rules test** (`tool/rules-test`) and a **version-sync test**
  that fails when the README or `BuildInfo` disagree with `pubspec.yaml`.

### Fixed
- **Android Snooze did nothing with the app closed** — the background handler
  never initialised Flutter before touching the notification plugin.
- **Notification "Mark completed" could lower a count.** On a task with a
  majority target (say 5 of 9), tapping it at 7/9 reset the day to 5 and
  overwrote the completion time. It now counts up to the day's real maximum
  and keeps the first completion time. In the app, it no longer treats an
  intraday task as a plain daily one while tasks are still loading.
- **Ticking one task cancelled other tasks' snoozes.** Reminder syncing is
  now debounced and serialized, waits for today's ticks before arming
  anything, asks for notification permission once, and leaves pending snoozes
  alone. Reminders also re-arm when the app resumes.
- **Overnight / reversed time windows** (e.g. 20:00 → 08:00) no longer crash
  or store a negative interval; the form explains the problem. Tasks already
  saved that way load normally.
- **Notes were lost** when you typed one and immediately ticked the task,
  switched tabs or closed the app. Notes now autosave after a pause and are
  flushed before the card goes away. The Today card also follows changes made
  elsewhere (a notification, another device) instead of showing stale state.
- **The app stayed on yesterday** if left open past midnight; it now rolls
  over at midnight and on resume.
- Changes made on another device now **appear live** on Today and Progress
  (Linux refreshes every 10 s while the window is visible).
- **Settings, Tasks and Archive failures were silent**; they now say what
  went wrong. Deleting a task is also faster and keeps the task until its
  history is gone, so a failed delete can be retried.
- **Progress above 100%** after shortening a deadline.
- **Backfilling an intraday task** recorded one tick instead of completing the
  day.
- The **deadline picker crashed** on tasks longer than five years; task
  length is now capped at 1825 days.
- One **unreadable task document** no longer hides your whole task list;
  numbers stored as decimals and missing timestamps are tolerated.
- The add-task form ignored the default duration from Settings if settings
  finished loading late.
- **Linux sign-in:** a revoked session now returns you to the sign-in screen
  instead of failing forever; rotated refresh tokens are saved; simultaneous
  startup requests share one token refresh; offline and proxy errors show
  "No connection" instead of a crash. Polling stops while the app is in the
  background, and a lasting outage is reported instead of hiding behind old
  data.
- **Windows:** with many reminders a day, the nearest days are scheduled
  first, so today's later reminders are no longer dropped.
- **Linux:** a reminder timer firing slightly early can no longer fire the
  same minute twice.
- **Android:** reopening the Activity while the ringtone picker is open no
  longer leaves the picker stuck.
- Exporting no longer leaves a copy of your task history in the app cache.

### Changed
- **Firestore rules are much stricter**: only your own data, only the paths
  the app uses, with type and size checks on every write. Completion events
  can be created but not edited.
- Release builds sign with your own key when `android/key.properties`
  exists; without it they fall back to the debug key with a warning.
- The add-task repeat selector reads "Once a day / Several times" (the old
  label wrapped on narrow phones).
- Ticked cards stay in place and fade for a moment before moving to
  "Completed today"; the chevron rotates, tabs fade in, the intraday options
  animate open and the tutorial spotlight glides.
- Per-card notes are a compact "Add note…" pill; Theme is a full-width
  System / Light / Dark control.
- Toasts float above the bottom bar and last 2.5 s; Today and Progress leave
  room so the + button never covers the last card.
- Reminder time on the add-task form shows 24-hour `HH:mm` like everywhere
  else.
- Accessibility: expandable state on "Completed today", spoken date / status
  / note for calendar days, task names on the −/+ counters, decorative
  emoji, axis letters and logo hidden from screen readers.
- Code health: formatted, stricter analyzer lints, platform checks go through
  one helper (web-safe), duplicated code merged. 161 → 210 tests.

### Upgrade notes
- **Deploy `firestore.rules` before or with this release.** Verify it with
  `firebase emulators:exec --only firestore --project demo-dayforge
  "node tool/rules-test/test.mjs"` (JDK 21+).
- **Signing:** nothing changes until you add `android/key.properties`.
  Switching from the debug key to your own requires uninstalling the old app
  once on each device (data re-syncs from Firestore after sign-in; unsynced
  offline edits are lost).
- New data: `users/{uid}/completion_events` (see `docs/data-model.md`).
  Older data needs no migration.
- Not in this release: dependency upgrades (54 lockfile entries are newer),
  skeleton loaders, Android predictive-back transitions.
