import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../../firebase_options.dart';

/// Initialises Firebase using the generated [DefaultFirebaseOptions]. Guarded so
/// a failure (e.g. missing native config on a fresh checkout) degrades to the
/// in-memory fixtures rather than crashing the app at launch.
abstract final class FirebaseBootstrap {
  static bool _initialized = false;
  static bool get isInitialized => _initialized;

  /// `--dart-define=USE_EMULATOR=true` points Auth + Firestore at the local
  /// Firebase emulator suite (multi-account manual/dev testing). Host override
  /// via `--dart-define=EMULATOR_HOST=…` (10.0.2.2 for Android emulators).
  static const _useEmulator = bool.fromEnvironment('USE_EMULATOR');
  static const _emulatorHost =
      String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

  static Future<void> tryInitialize() async {
    if (_initialized) return;
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      if (_useEmulator) {
        FirebaseFirestore.instance.useFirestoreEmulator(_emulatorHost, 8080);
        await FirebaseAuth.instance.useAuthEmulator(_emulatorHost, 9099);
        if (kDebugMode) debugPrint('[Ledger] using Firebase emulator @ $_emulatorHost');
      }
      _initialized = true;
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] Firebase.initializeApp failed: $e');
      _initialized = false;
    }
  }
}
