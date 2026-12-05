import 'dart:io' show Platform;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/providers.dart';
import '../../firebase_options.dart';
import 'firestore_gateway.dart';
import 'native_firestore_gateway.dart';
import 'rest_firestore_gateway.dart';

final firestoreGatewayProvider = Provider<FirestoreGateway>((ref) {
  if (!kIsWeb && Platform.isLinux) {
    final auth = ref.watch(authRepositoryProvider);
    final gateway = RestFirestoreGateway(
      projectId: DefaultFirebaseOptions.windows.projectId,
      idTokenProvider: auth.getIdToken,
    );
    // No polling while the window is in the background.
    final observer = _PollingLifecycle(gateway);
    WidgetsBinding.instance.addObserver(observer);
    ref.onDispose(() {
      WidgetsBinding.instance.removeObserver(observer);
      gateway.dispose();
    });
    return gateway;
  }
  return NativeFirestoreGateway(FirebaseFirestore.instance);
});

class _PollingLifecycle with WidgetsBindingObserver {
  _PollingLifecycle(this._gateway);

  final RestFirestoreGateway _gateway;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Unfocused (`inactive`) windows may still be on screen; only stop when
    // the app is hidden or backgrounded.
    _gateway.setPollingActive(
      state == AppLifecycleState.resumed || state == AppLifecycleState.inactive,
    );
  }
}
