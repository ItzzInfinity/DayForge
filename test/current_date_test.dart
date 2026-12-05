import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/core/providers.dart';

void main() {
  testWidgets('currentDateProvider refreshes after local midnight', (
    tester,
  ) async {
    final container = ProviderContainer();
    final emitted = <DateTime>[];
    container.listen(
      currentDateProvider,
      (_, next) => emitted.add(next),
      fireImmediately: true,
    );
    expect(emitted, hasLength(1));

    await tester.pump(const Duration(hours: 25));

    expect(emitted.length, greaterThan(1));
    container.dispose();
  });

  testWidgets('returning to the app re-checks the date without throwing', (
    tester,
  ) async {
    final container = ProviderContainer();
    container.read(dateRolloverProvider);
    container.read(currentDateProvider);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    // Same calendar day: nothing to refresh, provider still readable.
    expect(container.read(currentDateProvider), isA<DateTime>());
    container.dispose();
  });
}
