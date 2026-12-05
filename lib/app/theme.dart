import 'package:flutter/material.dart';

const _seedColor = Colors.teal;

/// App-wide theme. Surface styling lives here rather than per widget so
/// cards, fields and toasts look the same on every screen.
ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: _seedColor,
    brightness: brightness,
  );
  return ThemeData(
    colorScheme: scheme,
    visualDensity: VisualDensity.adaptivePlatformDensity,
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    // Floating, so an encouragement toast sits above the bottom bar and the
    // "Completed today" toggle instead of covering them, (toast durations are set where they are shown).
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
