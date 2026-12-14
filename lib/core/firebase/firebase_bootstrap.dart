import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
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
      } else {
        // Attests calls to Cloud Functions (the paid voice parse). Debug builds
        // use the debug provider: register the printed token in the console.
        // Never let it take Firebase down with it.
        try {
          await FirebaseAppCheck.instance.activate(
            androidProvider: kDebugMode
                ? AndroidProvider.debug
                : AndroidProvider.playIntegrity,
            appleProvider: kDebugMode
                ? AppleProvider.debug
                : AppleProvider.appAttestWithDeviceCheckFallback,
          );
        } catch (e) {
          if (kDebugMode) debugPrint('[Ledger] App Check activate failed: $e');
        }
      }
      _initialized = true;
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] Firebase.initializeApp failed: $e');
      _initialized = false;
    }
  }
}
