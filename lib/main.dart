import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/firebase/firebase_bootstrap.dart';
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
      // Ensure an owning identity (anonymous), then activate Firestore sync.
      await container.read(authServiceProvider).ensureSignedIn();
      // Keep the sync pipeline alive for the app's lifetime.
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
