# DayForge Fix Plan

Source: `docs/audit-report.md` (2026-12-05). Item numbers (§1.x, §2.x, §3.x) refer to that report.
Each phase ends with `flutter analyze` + `flutter test` green and its own commit.

## Phase 0 — Hygiene (no behaviour change, do first to keep later diffs small)

| Step | Audit ref | Work |
| --- | --- | --- |
| 0.1 | §2.1 | Run `dart format lib test` as **one isolated commit** so later diffs stay reviewable. |
| 0.2 | §2.2 | Turn on `strict-casts`, `strict-inference`, `strict-raw-types` plus `unawaited_futures`, `close_sinks` in `analysis_options.yaml`; fix what surfaces. |
| 0.3 | §2.7 | Doc/version drift: sync `README` badges, `BuildInfo.version` (read from `package_info_plus` or `--dart-define`), test counts, `requirements.md` (Snooze shipped), `data-model.md` (remove unimplemented fields, add the new `completion_events` collection from Phase 6). |

## Phase 1 — Critical correctness (§1.1) — one commit per item, each with a regression test

1. **Background Snooze init (1.1.1).** Move `WidgetsFlutterBinding.ensureInitialized()` to the top of `notificationActionBackground`. Test: dispatch snooze action without prior init.
2. **Mark-completed clamping / payload (1.1.2).** Extend `encodeReminderPayload` with `maxPerDay` + `isIntraday` (decode tolerant of old payloads). In `markCompletedFromBackground` clamp to `max`, keep an existing `completedAt`. In `AuthGate.onMarkCompleted`, if `tasksProvider` hasn't loaded, `await ref.read(tasksProvider.future)` instead of falling into the daily branch.
3. **Reminder sync (1.1.3).** Extract a `ReminderSyncController` (Riverpod `Notifier`) out of `AuthGate.build`: debounce ~300 ms, serialize via a single in-flight future + "dirty" flag, wait for `completedTodayProvider` before first sync, request permission only when notifications get enabled (and once at first launch). Replace `cancelAll()` with cancelling only IDs the scheduler owns, leaving snooze slot IDs alone. Also fixes §2.3 (side effects in `build`).
4. **Intraday window validation (1.1.4).** Validate `end > start` and `N ≤ windowMinutes` in `AddTaskScreen`; harden `Recurrence.intraday` with a real `ArgumentError` rather than `assert`. Tests for reversed/zero windows.
5. **`_TodayEntryState` (1.1.5).** Add `didUpdateWidget`; flush remark on dispose and before toggling; debounce save in `onChanged` (~600 ms).

## Phase 2 — Error handling & lifecycle (§1.2 items 7, 10, 13, 14; §2.4)

- Wrap mutations in Settings / Tasks / Archive with `try/catch` → `friendlyError` snackbar; add `context.mounted` guards after every `await`. Share one `confirmAndDeleteTask` helper (also removes duplication §2.6).
- `currentDateProvider` → `NotifierProvider` that refreshes on `AppLifecycleState.resumed` and via a midnight `Timer`; invalidate today providers on change.
- Parallelize N+1 reads with `Future.wait` (`completedTodayProvider`, `gatherExportBundle`, `TaskRepository.delete`); delete the temp export file after sharing.
- Android `MainActivity`: persist the pending ringtone request across recreation (or complete with `null` in `onDestroy`). Guard `Platform` use with `kIsWeb` / switch to `defaultTargetPlatform` (§2.5).

## Phase 3 — Data integrity (§1.2 items 11, 12, 15)

- `calculateProgress`: clamp to `date <= endDate`.
- `BackfillScreen`: use `addTick`/target for intraday tasks; drop stale `_overrides`.
- Cap `durationDays` (e.g. 1..1825) in `AddTaskScreen`; make `_changeDeadline` `lastDate` derive from the cap; read the default duration reactively.
- `Task.fromMap` / `FirestoreValueCodec`: tolerant casts (`num → int`), skip-and-log corrupt docs rather than failing the collection; normalize all timestamps to UTC in both gateways.
- `firestore.rules`: replace the `{document=**}` catch-all with explicit matches for `settings`, `tasks`, `daily_logs`, and `completion_events` with type/size validation.
- Release signing: add a `key.properties`-based `release` signing config (fall back to debug only when absent, with a build warning).

## Phase 4 — Live data & Linux auth (§1.2 items 6, 8, 9)

- `todayLogProvider` / `taskLogsProvider` → `StreamProvider.family`; on Linux pause polling when the app is backgrounded.
- `RestAuthRepository`: persist rotated refresh token, share one in-flight refresh future, emit `null` on revoked token, wrap `jsonDecode` and `SocketException` into `AuthException`; add `dispose()`.
- `RestFirestoreGateway._poll`: surface errors after first fetch (stream `addError` after N consecutive failures).
- Windows scheduler: iterate days outer / times inner. Linux timer: re-arm with a small guard (`doneToday` stays true until next minute) and re-sync on resume.

## Phase 5 — UI fluidity & accessibility (§3)

Ordered by value/effort:
1. FAB clearance (`bottom: 88`) on Today / Progress / Add-task — trivial.
2. `SnackBarThemeData(behavior: floating, duration: 2s)`; theme tokens in `buildTheme` (§3.2 last bullet).
3. Shorten SegmentedButton labels.
4. Semantics: `_CompletedHeader`, `_DayCell`, heatmap cells, intraday ± buttons, `ExcludeSemantics` on decorative items.
5. Animations: ticked-card fade before moving to Completed, `AnimatedRotation` chevron, `AnimatedSwitcher` for tabs, `AnimatedSize` for intraday options, tutorial spotlight tween.
6. Compact "Add note…" pill; search clear button; Theme tile full-row tap.
7. Wide-screen two-column layouts (≥ 900 px) — last, largest.

---

## Phase 6 — Completion-timestamp pipeline ("Mark completed" taps)

### Why a new pipeline
`daily_logs/{date}.completedAt` already exists but is **a single overwritten value**: it is set to `null` on un-tick, replaced on re-tick, and (audit §1.1.2) overwritten by background taps. It cannot answer "when exactly did I tap, from where, how many times". We add an **append-only event log** next to it; `daily_logs` stays the source of truth for completion state.

### Data model — `users/{uid}/completion_events/{eventId}`
| field | type | notes |
| --- | --- | --- |
| taskId | string | |
| dateKey | string | `YYYY-MM-DD` local day the tap counts toward |
| action | string | `complete` (daily check) / `tick` (intraday +1) / `undo` (uncheck or −1) |
| source | string | `today` / `notification` / `notification_bg` / `backfill` |
| tappedAt | timestamp (UTC) | `DateTime.now().toUtc()` at the tap — **not** the log's `updatedAt` |
| tzOffsetMinutes | int | `DateTime.now().timeZoneOffset.inMinutes`, so local time of day can be reconstructed |
| countAfter | int | day's count after the tap (intraday), else 0/1 |
| completedAfter | bool | whether the day was complete after the tap |
| deviceId | string | optional, random per install, for multi-device debugging |

`eventId` = client-generated (`id_generator.dart`) → append-only, idempotent on retry, no read-before-write.

### Pipeline (one code path for every tap)
```
 UI tap / notification action / backfill
        │
        ▼
 CompletionRecorder.record(CompletionTap)          lib/features/daily/data/completion_recorder.dart
        │  1. stamp tappedAt = now.toUtc() IMMEDIATELY (before any await)
        │  2. build event doc (above)
        ├──► DailyLogRepository.setCompleted / addTick   (existing state write, unchanged)
        └──► gateway.setDocument(completion_events/{id}) (append-only; failure logged, never blocks the tick)
```
- `DailyLogRepository.setCompleted` / `addTick` gain an optional `source` param and call the recorder after the state write; `completedAt` in the log now reuses the **same** `tappedAt` so the two never disagree, and `addTick` keeps the first `completedAt` (fixes the background overwrite).
- **Background isolate** (`markCompletedFromBackground`) cannot use Riverpod: it writes the event with the raw `FirebaseFirestore` doc next to its log write, using the shared `CompletionEvent.toMap()` so the schema lives in one place. Offline taps queue via Firestore persistence and keep their original `tappedAt`.
- **Linux (REST)**: same recorder through `RestFirestoreGateway`; if offline the existing error path surfaces it (Phase 2) — tap time is still the stamped one.
- Reads: `CompletionEventRepository.forTask(taskId, {from, to})` ordered by `tappedAt`; surfaced later in Task Detail ("Completed at 07:42") and added to the JSON/CSV export (`exporters.dart`) as an optional `completions` array.
- Rules: `completion_events` allow `create` only (no update/delete from client), with `tappedAt is timestamp`, `action in [...]`, string-length caps.
- Retention: no TTL needed initially (~≤50 events/task/day worst case); revisit if a task exceeds the cap. `TaskRepository.delete` also deletes its events (batch, Phase 2 `Future.wait`).

### Steps & tests
1. `CompletionEvent` model + `toMap/fromMap` + unit tests (UTC, tz offset, tolerant parse).
2. `CompletionRecorder` + provider; fake gateway tests: tick writes log + event with identical timestamp; event-write failure doesn't fail the tick; undo writes `undo`.
3. Wire Today (`_toggle`, intraday ±), foreground `onMarkCompleted` (source `notification`), Backfill (`backfill`; `tappedAt` = real now, `dateKey` = the backfilled day).
4. Wire background isolate (source `notification_bg`) — depends on Phase 1 item 2.
5. Rules + `data-model.md` + export + Task Detail display.
6. Manual check: tap from app, foreground notification, killed-app notification, airplane mode → verify 3 events with correct `source` and monotonic `tappedAt`.

### Decisions needed
- Keep events forever, or prune after N days?
- Show completion time in the UI now, or just record + export for the moment?
- Should `undo` taps be recorded (recommended — otherwise history looks like a lie)?

---

## Suggested order & sizing
Phase 0 → 1 → 6 (steps 1–4, since it shares the Phase 1 fixes) → 2 → 3 → 4 → 5. Phases 1–3 ≈ a focused week; 4 and 5 are independent and can be split across PRs.
