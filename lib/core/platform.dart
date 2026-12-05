import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Platform checks in one place, built on [defaultTargetPlatform] rather
/// than `dart:io`'s `Platform` so they are safe on the web (where `Platform`
/// throws) and can be overridden in tests with
/// `debugDefaultTargetPlatformOverride`.
bool get isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
bool get isLinux => !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
bool get isWindows =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
