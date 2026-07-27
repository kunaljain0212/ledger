import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';

import '../../firebase_options.dart';

/// Initialises Firebase using the generated [DefaultFirebaseOptions]. Guarded so
/// a failure (e.g. missing native config on a fresh checkout) degrades to the
/// in-memory fixtures rather than crashing the app at launch.
abstract final class FirebaseBootstrap {
  static bool _initialized = false;
  static bool get isInitialized => _initialized;

  static Future<void> tryInitialize() async {
    if (_initialized) return;
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      _initialized = true;
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] Firebase.initializeApp failed: $e');
      _initialized = false;
    }
  }
}
