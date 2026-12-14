import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/firebase/firebase_bootstrap.dart';
import '../../data/firestore/firebase_providers.dart';

/// Onboarding variant, for a later A/B comparison:
/// - `B` (default): welcome → sign in → currency → dashboard.
/// - `A`: welcome → sign in → dashboard (currency stays at its default and is
///   changeable in More).
/// Build with `--dart-define=ONBOARDING_VARIANT=A` to drop the currency step.
const kOnboardingVariant =
    String.fromEnvironment('ONBOARDING_VARIANT', defaultValue: 'B');

/// Where the signed-in state says the user belongs.
enum OnboardingStage {
  /// Firebase unavailable (fixture/dev mode) — no gating.
  off,

  /// Session or profile still resolving.
  loading,

  /// No session: welcome / sign-in.
  signedOut,

  /// Signed in, setup (currency) not done yet.
  setup,

  /// Into the app.
  ready,
}

/// The signed-in user's profile document, including cache metadata so the gate
/// can tell "doesn't exist yet in the local cache" from "confirmed missing".
final userDocProvider =
    StreamProvider<DocumentSnapshot<Map<String, dynamic>>?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return Stream.value(null);
  return refs.userDoc.snapshots(includeMetadataChanges: true);
});

/// Whether a user document records finished onboarding. Users seeded before
/// onboarding existed (`schemaVersion` 1) count as done, so a returning user
/// is never sent through setup again.
bool onboardingDone(Map<String, dynamic>? data) {
  if (data == null) return false;
  if (data['onboardingComplete'] == true) return true;
  final version = (data['schemaVersion'] as num?)?.toInt() ?? 1;
  return data['seeded'] == true && version < 2;
}

final onboardingStageProvider = Provider<OnboardingStage>((ref) {
  if (!FirebaseBootstrap.isInitialized) return OnboardingStage.off;
  final auth = ref.watch(authStateProvider);
  if (auth.isLoading && !auth.hasValue) return OnboardingStage.loading;
  final user = auth.valueOrNull;
  if (user == null) return OnboardingStage.signedOut;
  // Pre-onboarding installs run on an anonymous uid that already owns their
  // ledger; let them straight in (they can link an account from More).
  if (user.isAnonymous) return OnboardingStage.ready;

  final doc = ref.watch(userDocProvider);
  // A profile read failure must not trap the user outside their ledger.
  if (doc.hasError) return OnboardingStage.ready;
  final snap = doc.valueOrNull;
  if (snap == null) return OnboardingStage.loading;
  // On a fresh device the first snapshot can come from an empty cache; wait
  // for the server before deciding this is a brand-new user.
  if (!snap.exists && snap.metadata.isFromCache) return OnboardingStage.loading;
  if (onboardingDone(snap.data())) return OnboardingStage.ready;
  return kOnboardingVariant == 'A' ? OnboardingStage.ready : OnboardingStage.setup;
});

/// Records setup as finished. Firestore applies the write locally first, so
/// the gate (and router) move on immediately, even offline.
Future<void> markOnboardingComplete(DocumentReference<Map<String, dynamic>> userDoc) =>
    userDoc.set({
      'onboardingComplete': true,
      'onboardingCompletedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

/// Pure routing decision for [stage] at [location]; null keeps the location.
/// Unit-tested in `test/onboarding_gate_test.dart`.
String? onboardingRedirect(OnboardingStage stage, String location) {
  const entry = {'/welcome', '/sign-in'};
  switch (stage) {
    case OnboardingStage.off:
      return null;
    case OnboardingStage.loading:
      return location == '/splash' ? null : '/splash';
    case OnboardingStage.signedOut:
      return entry.contains(location) ? null : '/welcome';
    case OnboardingStage.setup:
      // The optional "add an account" step opens from setup.
      return location == '/setup' || location == '/onboarding' ? null : '/setup';
    case OnboardingStage.ready:
      return {...entry, '/setup', '/splash'}.contains(location) ? '/' : null;
  }
}
