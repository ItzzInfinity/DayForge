import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/guarded_action.dart';
import '../domain/task.dart';
import '../providers.dart';

/// Confirm, then delete [task] with its history. Shared by the Tasks list
/// and the Archive so the two never drift apart.
Future<void> confirmAndDeleteTask(
  BuildContext context,
  WidgetRef ref,
  Task task,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Delete "${task.title}"?'),
      content: const Text(
        'This also deletes its daily history and cannot be undone.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm-delete'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  final repo = ref.read(taskRepositoryProvider);
  if (repo == null) return;
  final ok = await guarded(
    context,
    () => repo.delete(task.id),
    failure: 'Could not delete the task.',
  );
  if (ok && context.mounted) ref.invalidate(tasksProvider);
}
