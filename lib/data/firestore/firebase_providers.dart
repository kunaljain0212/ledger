import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/firebase/firebase_bootstrap.dart';
import '../../domain/recurrence.dart';
import '../../features/auth/auth_service.dart';
import '../app_settings.dart';
import '../providers.dart';
import '../recurring_catchup.dart';
import '../statement_catchup.dart';
import 'account_writer.dart';
import 'firestore_ledger_source.dart';
import 'firestore_refs.dart';
import 'firestore_seed.dart';
import 'recurring_catchup_gateway.dart';
import 'rule_tag_writers.dart';
import 'statement_catchup_gateway.dart';
import 'statement_writer.dart';
import 'transaction_writer.dart';

/// Whether Firebase initialised successfully at launch.
final firebaseReadyProvider = Provider<bool>((_) => FirebaseBootstrap.isInitialized);

final firebaseAuthProvider = Provider<FirebaseAuth>((_) => FirebaseAuth.instance);
final firestoreProvider = Provider<FirebaseFirestore>((_) => FirebaseFirestore.instance);

final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(ref.watch(firebaseAuthProvider));
});

/// Emits the current Firebase user (null until signed in).
final authStateProvider = StreamProvider<User?>((ref) {
  if (!FirebaseBootstrap.isInitialized) return const Stream.empty();
  return ref.watch(authServiceProvider).authStateChanges();
});

/// Firestore path helper bound to the signed-in uid (null if not signed in).
final firestoreRefsProvider = Provider<FirestoreRefs?>((ref) {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  if (uid == null) return null;
  return FirestoreRefs(ref.watch(firestoreProvider), uid);
});

/// Atomic transaction writer (null until signed in).
final transactionWriterProvider = Provider<TransactionWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return null;
  return TransactionWriter(ref.watch(firestoreProvider), refs);
});

/// Account writer (null until signed in).
final accountWriterProvider = Provider<AccountWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return null;
  return AccountWriter(ref.watch(firestoreProvider), refs.accounts);
});

/// Recurring-rule writer (null until signed in).
final recurringWriterProvider = Provider<RecurringWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  return refs == null ? null : RecurringWriter(refs);
});

/// Tag writer (null until signed in).
final tagWriterProvider = Provider<TagWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  return refs == null ? null : TagWriter(refs);
});

/// Card-statement writer (null until signed in).
final statementWriterProvider = Provider<StatementWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return null;
  return StatementWriter(ref.watch(firestoreProvider), refs);
});

/// Live Firestore source (null until signed in). Started on creation and
/// disposed on teardown. Exposed so the transactions feature can reveal older
/// pages via [FirestoreLedgerSource.loadMoreTransactions].
final ledgerSourceProvider = Provider<FirestoreLedgerSource?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return null;
  final source = FirestoreLedgerSource(ref.watch(firestoreProvider), refs);
  source.start();
  ref.onDispose(source.dispose);
  return source;
});

/// Bridges Firestore → the reactive [ledgerDataProvider]. When a user is signed
/// in, seeds their data if needed, then streams their collections into the
/// snapshot the UI reads. Also loads and wires persistence for user settings
/// (hidden-balance). When not signed in (or Firebase unavailable), the UI keeps
/// showing the local design fixtures.
final ledgerSyncProvider = Provider<void>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  if (refs == null) return;

  final db = ref.watch(firestoreProvider);
  FirestoreSeeder(db, refs).seedIfNeeded().catchError((Object e) {
    if (kDebugMode) debugPrint('[Ledger] seed error: $e');
  });

  // Wire hidden-balance + app-settings persistence and initial values from the
  // user doc. All live under the single `settings` map (Firestore deep-merges).
  final hidden = ref.read(hiddenBalanceProvider.notifier);
  hidden.persist = (value) =>
      refs.userDoc.set({'settings': {'hiddenBalances': value}}, SetOptions(merge: true));
  final settings = ref.read(appSettingsProvider.notifier);
  settings.persist = (s) =>
      refs.userDoc.set({'settings': s.toMap()}, SetOptions(merge: true));
  final settingsSub = refs.userDoc.snapshots().listen((snap) {
    final map = (snap.data()?['settings'] as Map?)?.cast<String, dynamic>();
    final v = map?['hiddenBalances'] as bool?;
    if (v != null && v != ref.read(hiddenBalanceProvider)) hidden.setLocal(v);
    final loaded = AppSettings.fromSettings(map);
    if (loaded != ref.read(appSettingsProvider)) settings.setLocal(loaded);
  });

  final source = ref.watch(ledgerSourceProvider);
  final sub = source?.dataStream.listen((data) {
    ref.read(ledgerDataProvider.notifier).set(data);
  });

  // Client-side recurring catch-up: once the user's data has loaded, generate
  // any occurrences missed since each rule's last run. Runs once per app
  // session (a launch generates all overdue occurrences; nothing re-triggers it
  // on later snapshots). This stands in for the undeployed `generateRecurring`
  // Cloud Function on the Spark plan — see [RecurringCatchupService].
  var catchupStarted = false;
  void maybeCatchUp() {
    if (catchupStarted) return;
    if (!ref.read(ledgerDataProvider).loaded) return;
    catchupStarted = true;
    runRecurringCatchup(ref).catchError((Object e) {
      if (kDebugMode) debugPrint('[Ledger] recurring catch-up error: $e');
      return CatchupReport.empty;
    });
    runStatementCatchup(ref).catchError((Object e) {
      if (kDebugMode) debugPrint('[Ledger] statement catch-up error: $e');
      return StatementCatchupReport.empty;
    });
  }

  final catchupSub =
      ref.listen(ledgerDataProvider, (_, _) => maybeCatchUp());
  maybeCatchUp(); // in case data is already loaded when this provider builds

  ref.onDispose(() {
    settingsSub.cancel();
    sub?.cancel();
    catchupSub.close();
  });
});

/// Runs a single recurring catch-up pass for the signed-in user. Reads the
/// current rules + sub-accounts from the loaded snapshot, generates every due
/// occurrence idempotently, and advances each rule's watermark. Returns an empty
/// report if the user isn't signed in yet. [now] is injectable for tests.
Future<CatchupReport> runRecurringCatchup(Ref ref, {DateTime? now}) async {
  final refs = ref.read(firestoreRefsProvider);
  final writer = ref.read(transactionWriterProvider);
  final recurring = ref.read(recurringWriterProvider);
  if (refs == null || writer == null || recurring == null) {
    return CatchupReport.empty;
  }

  final data = ref.read(ledgerDataProvider);
  final liveSubAccountIds = {
    for (final s in data.subAccounts)
      if (!s.archived) s.id,
  };

  final gateway = FirestoreCatchupGateway(refs, writer, recurring);
  final report = await RecurringCatchupService(gateway).run(
    rules: data.recurringRules,
    liveSubAccountIds: liveSubAccountIds,
    today: recurrenceToday(now),
  );
  if (kDebugMode) {
    debugPrint('[Ledger] recurring catch-up: $report');
  }
  return report;
}

/// Runs a single statement catch-up pass for the signed-in user: freezes every
/// credit-card billing cycle that has closed since the card's last statement,
/// idempotently. Returns an empty report if the user isn't signed in yet. [now]
/// is injectable for tests.
Future<StatementCatchupReport> runStatementCatchup(Ref ref, {DateTime? now}) async {
  final refs = ref.read(firestoreRefsProvider);
  final writer = ref.read(statementWriterProvider);
  if (refs == null || writer == null) return StatementCatchupReport.empty;

  final data = ref.read(ledgerDataProvider);
  final cards = data.accounts.where((a) => a.isCard && !a.archived).toList();

  final gateway = FirestoreStatementCatchupGateway(refs, writer);
  final report = await StatementCatchupService(gateway).run(
    cards: cards,
    allStatements: data.statements,
    allTransactions: data.transactions,
    today: recurrenceToday(now),
  );
  if (kDebugMode) {
    debugPrint('[Ledger] statement catch-up: $report');
  }
  return report;
}
