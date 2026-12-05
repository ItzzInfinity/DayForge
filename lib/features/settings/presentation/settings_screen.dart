import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/build_info.dart';
import '../../../core/providers.dart';
import '../../../core/widgets/content_width.dart';
import '../../../services/notifications/providers.dart';
import '../../../services/notifications/reminder_scheduler.dart';
import '../../auth/providers.dart';
import '../../daily/presentation/backfill_screen.dart';
import '../../daily/providers.dart';
import '../../export/domain/exporters.dart';
import '../../export/providers.dart';
import '../../tasks/presentation/archive_screen.dart';
import '../../../core/widgets/guarded_action.dart';
import '../../tasks/providers.dart';
import '../domain/app_settings.dart';
import '../providers.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _update(
    BuildContext context,
    WidgetRef ref,
    AppSettings Function(AppSettings) change,
  ) async {
    final repo = ref.read(settingsRepositoryProvider);
    if (repo == null) return;
    final current = ref.read(appSettingsProvider).value ?? const AppSettings();
    final ok = await guarded(
      context,
      () => repo.save(change(current)),
      failure: 'Could not save the setting.',
    );
    if (ok && context.mounted) ref.invalidate(appSettingsProvider);
  }

  Future<void> _pickDefaultReminderTime(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    final parts = parseHhMm(settings.defaultReminderTime);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: parts.hour, minute: parts.minute),
    );
    if (picked == null) return;
    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:'
        '${picked.minute.toString().padLeft(2, '0')}';
    if (!context.mounted) return;
    await _update(
      context,
      ref,
      (s) => s.copyWith(defaultReminderTime: formatted),
    );
  }

  Future<void> _pickDefaultDuration(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    final days = await showDialog<int>(
      context: context,
      builder: (context) =>
          _DurationDialog(initialDays: settings.defaultDurationDays),
    );
    if (days == null || days < 1) return;
    if (!context.mounted) return;
    await _update(context, ref, (s) => s.copyWith(defaultDurationDays: days));
  }

  /// Plays [choice] through a real notification — the only honest preview,
  /// since that is exactly the code path a reminder takes.
  Future<void> _previewSound(
    BuildContext context,
    WidgetRef ref,
    ReminderSoundChoice choice,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(reminderSchedulerProvider)
          .showNow(
            title: 'DayForge',
            body: 'Sound preview — ${choice.label}',
            sound: choice,
          );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not play: $e')));
    }
  }

  Future<void> _pickReminderSound(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    // Grabbed before the dialog: the picker path needs a messenger after an
    // await, and this screen's context is gone by then in tests.
    final messenger = ScaffoldMessenger.of(context);
    final selected = await showDialog<ReminderSound>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Reminder sound'),
        children: [
          for (final sound in ReminderSound.all)
            ListTile(
              key: Key('sound-${sound.id}'),
              title: Text(sound.label),
              subtitle: sound.description == null
                  ? null
                  : Text(sound.description!),
              selected: sound.id == settings.reminderSoundId,
              trailing: sound.resource == null
                  ? null
                  : IconButton(
                      key: Key('sound-preview-${sound.id}'),
                      icon: const Icon(Icons.play_arrow),
                      tooltip: 'Preview',
                      onPressed: () => _previewSound(
                        context,
                        ref,
                        settings.soundChoice.copyWith(sound: sound),
                      ),
                    ),
              onTap: () => Navigator.of(context).pop(sound),
            ),
          if (ref.read(deviceSoundPickerProvider).isSupported)
            ListTile(
              key: const Key('sound-device'),
              leading: const Icon(Icons.library_music_outlined),
              title: Text(ReminderSound.device.label),
              subtitle: Text(
                settings.deviceSoundLabel ?? ReminderSound.device.description!,
              ),
              selected: settings.reminderSoundId == ReminderSound.device.id,
              onTap: () => Navigator.of(context).pop(ReminderSound.device),
            ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    if (selected.id == ReminderSound.device.id) {
      await _pickDeviceSound(context, messenger, ref, settings);
      return;
    }
    if (!context.mounted) return;
    await _update(
      context,
      ref,
      (s) => s.copyWith(reminderSoundId: selected.id),
    );
  }

  /// Hands off to the system ringtone picker; a cancel leaves the current
  /// sound alone rather than switching to a half-configured device pick.
  Future<void> _pickDeviceSound(
    BuildContext context,
    ScaffoldMessengerState messenger,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    try {
      final picked = await ref
          .read(deviceSoundPickerProvider)
          .pick(currentUri: settings.deviceSoundUri);
      if (picked == null) return;
      if (!context.mounted) return;
      await _update(
        context,
        ref,
        (s) => s.copyWith(
          reminderSoundId: ReminderSound.device.id,
          deviceSoundUri: () => picked.uri,
          deviceSoundLabel: () => picked.label,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not open the sound picker: $e')),
      );
    }
  }

  Future<void> _exportData(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final format = await showDialog<ExportFormat>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Export data as…'),
        children: [
          for (final (format, label, hint) in [
            (ExportFormat.json, 'JSON', 'Full backup, machine-readable'),
            (ExportFormat.csv, 'CSV', 'Spreadsheets — one row per day'),
            (ExportFormat.markdown, 'Markdown', 'Readable report'),
          ])
            SimpleDialogOption(
              key: Key('export-${format.name}'),
              onPressed: () => Navigator.of(context).pop(format),
              child: ListTile(
                title: Text(label),
                subtitle: Text(hint),
                contentPadding: EdgeInsets.zero,
              ),
            ),
        ],
      ),
    );
    if (format == null) return;

    final taskRepo = ref.read(taskRepositoryProvider);
    final logRepo = ref.read(dailyLogRepositoryProvider);
    if (taskRepo == null || logRepo == null) return;
    try {
      final bundle = await gatherExportBundle(
        taskRepository: taskRepo,
        dailyLogRepository: logRepo,
        settings: ref.read(appSettingsProvider).value ?? const AppSettings(),
        now: ref.read(currentDateProvider),
      );
      final destination = await ref
          .read(exportSaverProvider)
          .save(
            fileName: exportFileName(bundle, format),
            content: serializeExport(bundle, format),
          );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            destination == null
                ? 'Export cancelled.'
                : destination == 'shared'
                ? 'Export shared.'
                : 'Exported to $destination',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Export failed: $e')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authStateProvider).value;
    final settings =
        ref.watch(appSettingsProvider).value ?? const AppSettings();

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ContentWidth(
        child: ListView(
          children: [
            ListTile(
              leading: const Icon(Icons.account_circle),
              title: Text(user?.email ?? 'Not signed in'),
              subtitle: const Text('Signed-in account'),
            ),
            const Divider(),
            SwitchListTile(
              key: const Key('notifications-enabled'),
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Daily reminders'),
              subtitle: const Text('Notify me to tick my tasks'),
              value: settings.notificationsEnabled,
              onChanged: (v) => _update(
                context,
                ref,
                (s) => s.copyWith(notificationsEnabled: v),
              ),
            ),
            ListTile(
              key: const Key('default-reminder-time'),
              enabled: settings.notificationsEnabled,
              leading: const Icon(Icons.alarm),
              title: const Text('Default reminder time'),
              subtitle: Text(settings.defaultReminderTime),
              onTap: () => _pickDefaultReminderTime(context, ref, settings),
            ),
            ListTile(
              key: const Key('snooze-duration'),
              enabled: settings.notificationsEnabled,
              leading: const Icon(Icons.snooze),
              title: const Text('Snooze duration'),
              subtitle: Text('${settings.snoozeMinutes} minutes'),
              onTap: () async {
                final minutes = await showDialog<int>(
                  context: context,
                  builder: (context) => SimpleDialog(
                    title: const Text('Snooze reminders for…'),
                    children: [
                      for (final m in const [5, 10, 15, 30, 60])
                        SimpleDialogOption(
                          key: Key('snooze-$m'),
                          onPressed: () => Navigator.of(context).pop(m),
                          child: Text('$m minutes'),
                        ),
                    ],
                  ),
                );
                if (minutes == null) return;
                if (!context.mounted) return;
                await _update(
                  context,
                  ref,
                  (s) => s.copyWith(snoozeMinutes: minutes),
                );
              },
            ),
            ListTile(
              key: const Key('reminder-sound'),
              enabled: settings.notificationsEnabled,
              leading: const Icon(Icons.music_note_outlined),
              title: const Text('Reminder sound'),
              subtitle: Text(settings.soundChoice.label),
              onTap: () => _pickReminderSound(context, ref, settings),
            ),
            SwitchListTile(
              key: const Key('alarm-volume'),
              secondary: const Icon(Icons.volume_up_outlined),
              title: const Text('Alarm volume'),
              subtitle: const Text(
                'Play reminders on the alarm channel so they are heard '
                'even with the ringer down',
              ),
              value: settings.alarmVolume,
              onChanged: settings.notificationsEnabled
                  ? (v) =>
                        _update(context, ref, (s) => s.copyWith(alarmVolume: v))
                  : null,
            ),
            ListTile(
              key: const Key('default-duration'),
              leading: const Icon(Icons.event_repeat),
              title: const Text('Default task duration'),
              subtitle: Text('${settings.defaultDurationDays} days'),
              onTap: () => _pickDefaultDuration(context, ref, settings),
            ),
            ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: const Text('Theme'),
            ),
            // Full-width segments: every option is one tap, no tiny
            // trailing dropdown to hit.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<String>(
                key: const Key('theme-mode'),
                segments: const [
                  ButtonSegment(value: 'system', label: Text('System')),
                  ButtonSegment(value: 'light', label: Text('Light')),
                  ButtonSegment(value: 'dark', label: Text('Dark')),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (selection) => _update(
                  context,
                  ref,
                  (s) => s.copyWith(themeMode: selection.first),
                ),
              ),
            ),
            const Divider(),
            ListTile(
              key: const Key('test-notification'),
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('Send test notification'),
              subtitle: const Text(
                'Fires one immediately so you can confirm they work here',
              ),
              onTap: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  await ref
                      .read(reminderSchedulerProvider)
                      .showNow(
                        title: 'DayForge',
                        body:
                            'Test notification — reminders can reach you '
                            'on this device.',
                        sound: settings.soundChoice,
                      );
                } catch (e) {
                  messenger.showSnackBar(
                    SnackBar(content: Text('Could not send: $e')),
                  );
                }
              },
            ),
            ListTile(
              key: const Key('export-data'),
              leading: const Icon(Icons.download_outlined),
              title: const Text('Export data'),
              subtitle: const Text(
                'All tasks, daily history and settings — '
                'JSON, CSV or Markdown',
              ),
              onTap: () => _exportData(context, ref),
            ),
            ListTile(
              key: const Key('archived-tasks'),
              leading: const Icon(Icons.archive_outlined),
              title: const Text('Archived tasks'),
              subtitle: const Text('Restore or delete tasks you archived'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ArchiveScreen()),
              ),
            ),
            const Divider(),
            ExpansionTile(
              key: const Key('advanced-section'),
              leading: const Icon(Icons.tune),
              title: const Text('Advanced'),
              children: [
                ListTile(
                  key: const Key('backfill-history'),
                  leading: const Icon(Icons.history),
                  title: const Text('Backfill task history'),
                  subtitle: const Text(
                    'Already working on a habit? '
                    'Mark past days as done',
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BackfillScreen(),
                    ),
                  ),
                ),
              ],
            ),
            const Divider(),
            ListTile(
              key: const Key('about-build'),
              leading: const Icon(Icons.info_outline),
              title: Text(BuildInfo.label),
              subtitle: Text(
                BuildInfo.isDirty
                    ? 'Built from uncommitted changes'
                    : 'Quote this when reporting anything',
              ),
            ),
            ListTile(
              key: const Key('sign-out'),
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: () => ref.read(authRepositoryProvider).signOut(),
            ),
          ],
        ),
      ),
    );
  }
}

/// The default-duration prompt. A StatefulWidget so it owns (and disposes)
/// its text controller with the dialog's own lifecycle — disposing one from
/// the caller races the dialog's exit animation.
class _DurationDialog extends StatefulWidget {
  const _DurationDialog({required this.initialDays});

  final int initialDays;

  @override
  State<_DurationDialog> createState() => _DurationDialogState();
}

class _DurationDialogState extends State<_DurationDialog> {
  late final _controller = TextEditingController(
    text: widget.initialDays.toString(),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Default task duration'),
      content: TextField(
        key: const Key('default-duration-field'),
        controller: _controller,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(suffixText: 'days'),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('default-duration-save'),
          onPressed: () =>
              Navigator.of(context).pop(int.tryParse(_controller.text.trim())),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
