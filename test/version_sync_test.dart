import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:advanced_todo/core/build_info.dart';

/// The version lives in pubspec.yaml; these places repeat it and used to
/// drift (README said 1.3.15 while the app was 1.3.17).
void main() {
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final version = RegExp(
    r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
    multiLine: true,
  ).firstMatch(pubspec)!.group(1)!;

  test('BuildInfo default version matches pubspec', () {
    expect(BuildInfo.version, version);
  });

  test('README names the current version', () {
    final readme = File('README.md').readAsStringSync();
    final named = RegExp(
      r'[0-9]+\.[0-9]+\.[0-9]+',
    ).allMatches(RegExp(r'version-([0-9.]+)-').firstMatch(readme)!.group(0)!);
    expect(named.single.group(0), version);
    // Every release filename in the README uses it too.
    for (final m in RegExp(r'dayforge[-_]([0-9.]+)').allMatches(readme)) {
      expect(m.group(1)!.replaceAll(RegExp(r'\.$'), ''), version);
    }
  });
}
