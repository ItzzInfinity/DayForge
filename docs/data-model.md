# Data Model (Firestore)

All user data lives under `users/{uid}` so security rules are trivial (`request.auth.uid == uid`).

## `users/{uid}`
| field | type | notes |
|---|---|---|
| displayName | string | optional, not written by the app yet |
| email | string | from auth |
| createdAt | timestamp | |

## `users/{uid}/settings/app` (single doc)
| field | type | notes |
|---|---|---|
| defaultDurationDays | int | default duration for new tasks (e.g. 21) |
| defaultReminderTime | string | "HH:mm" local time |
| notificationsEnabled | bool | |
| snoozeMinutes | int | how far the Snooze button postpones a reminder |
| reminderSoundId | string | `default` / `chime` / `beep` / `bell` / `alarm` (default) / `buzz` / `silent` / `device` |
| deviceSoundUri / deviceSoundLabel | string | Android ringtone picked from the phone; used when reminderSoundId is `device` |
| alarmVolume | bool | play reminders on the alarm audio channel |
| quietHoursStart / quietHoursEnd | string | planned, not implemented |
| themeMode | string | system / light / dark |

## `users/{uid}/tasks/{taskId}`
| field | type | notes |
|---|---|---|
| title | string | |
| description | string | optional |
| categories | array&lt;string&gt; | zero or more labels, for filtering; legacy docs may instead hold a single `category` string, migrated on read |
| startDate | string | "YYYY-MM-DD" (local date, avoids TZ drift) |
| durationDays | int | task runs startDate .. startDate+durationDays-1 |
| reminderTime | string | "HH:mm", null = use global default (daily tasks only) |
| recurrence | map | absent/null = once a day; otherwise `{kind: "intraday", startTime, endTime, intervalMinutes, targetPerDay}` — reminders every intervalMinutes inside the window, repeating daily (max 48/day). `targetPerDay` null means **the majority rule**: the day completes once more than half the occurrences are ticked, recomputed from the schedule rather than frozen at creation. A number overrides it (clamped to 1..occurrences). The add-task form can also express the schedule as "N times a day", which derives intervalMinutes from the window before storing — nothing new lands in the document |
| completionMode | string | `fixedWindow` (default, and for every task created before this shipped) / `targetDays` |
| targetDays | int | completed days the run is aiming for; pinned when completionMode is `targetDays` so end-date extensions never move the goal |
| status | string | active / completed / archived |
| createdAt / updatedAt | timestamp | updatedAt drives last-write-wins |

## `users/{uid}/tasks/{taskId}/daily_logs/{YYYY-MM-DD}`
Doc ID **is** the local date → idempotent writes, easy range queries.
| field | type | notes |
|---|---|---|
| date | string | "YYYY-MM-DD" (duplicated for queries) |
| completed | bool | the daily checkbox; for an intraday task, "the day's target was reached" |
| count | int | ticks recorded today (intraday); legacy ticked days read as 1 |
| remark | string | short note (also allowed on skipped days) |
| completedAt | timestamp | null if not completed |
| updatedAt | timestamp | conflict resolution |

## `users/{uid}/completion_events/{eventId}`
Append-only history of every completion tap. `daily_logs.completedAt` holds one value that un-ticking clears and re-ticking replaces; this log keeps each tap. Written best-effort next to the log write (a failed event write never blocks the tick). `eventId` is client-generated, so a retry overwrites rather than duplicates.
| field | type | notes |
|---|---|---|
| taskId | string | |
| dateKey | string | "YYYY-MM-DD" local day the tap counts toward (differs from the day of `tappedAt` when backfilling) |
| action | string | `complete` (daily check) / `tick` (intraday +1) / `undo` (uncheck or −1) |
| source | string | `today` / `notification` / `notification_bg` (Android, app not running) / `backfill` |
| tappedAt | timestamp | UTC instant of the tap, stamped before any async work; equals the log's `completedAt` for the tap that completed the day |
| tzOffsetMinutes | int | local UTC offset at the tap, to recover wall-clock time |
| countAfter | int | the day's count after the tap (0/1 for a daily task) |
| completedAfter | bool | whether the day was complete after the tap |

## Derived values (computed client-side, not stored)
- **Streak:** consecutive `completed == true` days ending today/yesterday.
- **Completion %:** completed logs ÷ elapsed active days.
Computed from `daily_logs` (max `durationDays` docs per task — cheap reads).
