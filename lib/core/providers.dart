import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'utils/date_utils.dart';

/// Today's local date. Widgets watch this instead of calling DateTime.now()
/// directly so date-dependent UI can be overridden in tests.
///
/// It refreshes itself at local midnight, so an app left open overnight
/// moves on to the new day instead of logging ticks against yesterday. (A
/// timer alone is not enough: it can be paused while the device sleeps — see
/// [dateRolloverProvider] for the resume check.)
final currentDateProvider = Provider<DateTime>((ref) {
  final now = DateTime.now();
  final nextMidnight = DateTime(now.year, now.month, now.day + 1);
  final timer = Timer(nextMidnight.difference(now), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return now;
});

/// Re-reads the date when the app returns to the foreground, which covers a
/// suspended device whose midnight timer never fired. Watch it once near the
/// root (AuthGate).
final dateRolloverProvider = Provider<void>((ref) {
  final observer = _ResumeObserver(() {
    final shown = toDateKey(ref.read(currentDateProvider));
    if (toDateKey(DateTime.now()) != shown) {
      ref.invalidate(currentDateProvider);
    }
  });
  WidgetsBinding.instance.addObserver(observer);
  ref.onDispose(() => WidgetsBinding.instance.removeObserver(observer));
});

class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this._onResume);

  final VoidCallback _onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _onResume();
  }
}
