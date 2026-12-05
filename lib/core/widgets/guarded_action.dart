import 'package:flutter/material.dart';

import 'error_retry.dart';

/// Runs a write and, if it throws, tells the user instead of letting the
/// error vanish into the zone handler. Returns whether it succeeded, so the
/// caller can skip follow-ups (invalidating providers, success snackbars).
///
/// The messenger is captured before the await: the widget may be gone by the
/// time the write fails, and the snackbar should still appear.
Future<bool> guarded(
  BuildContext context,
  Future<void> Function() action, {
  String failure = 'Could not save.',
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await action();
    return true;
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text('$failure ${friendlyError(e)}')),
    );
    return false;
  }
}
