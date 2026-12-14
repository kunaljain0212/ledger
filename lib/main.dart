import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/firebase/firebase_bootstrap.dart';
import 'data/app_settings.dart';
import 'data/firestore/firebase_providers.dart';
import 'data/ledger_data.dart';
import 'data/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Firebase powers cloud identity and Firestore data. Guarded so a fresh
  // checkout without native config still runs on the in-memory fixtures.
  await FirebaseBootstrap.tryInitialize();

  final container = ProviderContainer();

  if (FirebaseBootstrap.isInitialized) {
    try {
      // Everything is Firestore-backed: clear the fixture default so the UI
      // shows loading/empty states until the user's real data streams in.
      container.read(ledgerDataProvider.notifier).set(LedgerData.empty());
      // No identity is created here: a new install goes through onboarding
      // (welcome → sign in), and a returning install restores its persisted
      // session. Resolve that user's last appearance before the first frame;
      // Firestore remains authoritative once sync starts.
      final user = container.read(authServiceProvider).currentUser;
      final appearance = user == null
          ? null
          : await container.read(appearancePreferenceStoreProvider).read(user.uid);
      if (appearance != null) {
        final settings = container.read(appSettingsProvider);
        container
            .read(appSettingsProvider.notifier)
            .setLocal(settings.copyWith(appearance: appearance));
      }
      // Keep the sync pipeline alive for the app's lifetime. It binds to
      // whichever uid is signed in and re-binds on every identity change.
      container.listen(ledgerSyncProvider, (_, _) {}, fireImmediately: true);
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] cloud activation skipped: $e');
    }
  } else if (kDebugMode) {
    debugPrint('[Ledger] Firebase unavailable — running on in-memory fixtures.');
  }

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const LedgerApp(),
    ),
  );
}
