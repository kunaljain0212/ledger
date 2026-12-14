import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/firebase/firebase_bootstrap.dart';
import '../../domain/models/account.dart';
import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/recurrence.dart';
import '../../features/auth/auth_service.dart';
import '../activity_results.dart';
import '../appearance_preference_store.dart';
import '../app_settings.dart';
import '../insights.dart';
import '../ledger_data.dart';
import '../notification_service.dart';
import '../providers.dart';
import '../recurring_catchup.dart';
import '../statement_catchup.dart';
import 'account_writer.dart';
import 'firestore_ledger_source.dart';
import 'firestore_refs.dart';
import 'firestore_seed.dart';
import 'recurring_catchup_gateway.dart';
import 'rule_tag_writers.dart';
import 'shared_providers.dart';
import 'statement_catchup_gateway.dart';
import 'statement_writer.dart';
import 'statement_reconciler.dart';
import '../../domain/statement_reconciliation.dart';
import '../../domain/statements.dart';
import 'transaction_writer.dart';

/// Whether Firebase initialised successfully at launch.
final firebaseReadyProvider = Provider<bool>((_) => FirebaseBootstrap.isInitialized);

final firebaseAuthProvider = Provider<FirebaseAuth>((_) => FirebaseAuth.instance);
final firestoreProvider = Provider<FirebaseFirestore>((_) => FirebaseFirestore.instance);
final appearancePreferenceStoreProvider = Provider<AppearancePreferenceStore>(
  (_) => PlatformAppearancePreferenceStore(),
);

final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(ref.watch(firebaseAuthProvider));
});

/// Emits the current Firebase user (null until signed in).
final authStateProvider = StreamProvider<User?>((ref) {
  if (!FirebaseBootstrap.isInitialized) return const Stream.empty();
  return ref.watch(authServiceProvider).authStateChanges();
});

/// Like [authStateProvider] but also fires on profile changes — notably when
/// an anonymous user *links* a permanent provider (same uid, new providerData).
/// UI that shows identity status (More, Account) should watch this one.
final currentUserProvider = StreamProvider<User?>((ref) {
  if (!FirebaseBootstrap.isInitialized) return const Stream.empty();
  return ref.watch(authServiceProvider).userChanges();
});

/// The signed-in uid (null when signed out). Selected out of the auth stream so
/// dependants rebuild only when the *uid* actually changes (sign-out → new
/// anonymous uid, or switching to an existing account) — linking a provider
/// keeps the uid and must not tear down live Firestore streams.
final authUidProvider = Provider<String?>((ref) {
  return ref.watch(authStateProvider.select((a) => a.valueOrNull?.uid));
});

/// Firestore path helper bound to the signed-in uid (null if not signed in).
/// Watches [authUidProvider], so every downstream writer/stream re-binds to the
/// new `users/{uid}` path whenever the identity changes.
final firestoreRefsProvider = Provider<FirestoreRefs?>((ref) {
  final uid = ref.watch(authUidProvider);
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
  final appearanceStore = ref.watch(appearancePreferenceStoreProvider);
  FirestoreSeeder(db, refs).seedIfNeeded().catchError((Object e) {
    if (kDebugMode) debugPrint('[Ledger] seed error: $e');
  });

  // Wire hidden-balance + app-settings persistence and initial values from the
  // user doc. All live under the single `settings` map (Firestore deep-merges).
  final hidden = ref.read(hiddenBalanceProvider.notifier);
  hidden.persist = (value) =>
      refs.userDoc.set({'settings': {'hiddenBalances': value}}, SetOptions(merge: true));
  final settings = ref.read(appSettingsProvider.notifier);
  settings.persist = (s) async {
    // Cache first so a force-quit immediately after changing appearance still
    // restores it before Firestore emits the settings document.
    await appearanceStore.write(refs.uid, s.appearance);
    await refs.userDoc.set(
      {'settings': s.toMap()},
      SetOptions(merge: true),
    );
  };
  final notifications = ref.read(notificationsEnabledProvider.notifier);
  notifications.persist = (value) => refs.userDoc
      .set({'settings': {'notificationsEnabled': value}}, SetOptions(merge: true));
  final settingsSub = refs.userDoc.snapshots().listen((snap) {
    final map = (snap.data()?['settings'] as Map?)?.cast<String, dynamic>();
    final v = map?['hiddenBalances'] as bool?;
    if (v != null && v != ref.read(hiddenBalanceProvider)) hidden.setLocal(v);
    final n = map?['notificationsEnabled'] as bool?;
    if (n != null && n != ref.read(notificationsEnabledProvider)) {
      notifications.setLocal(n);
    }
    // An absent settings map means the document has not provided a preference;
    // do not overwrite a valid first-frame cache with the System default.
    if (map != null && map.isNotEmpty) {
      final loaded = AppSettings.fromSettings(map);
      if (loaded != ref.read(appSettingsProvider)) settings.setLocal(loaded);
      unawaited(appearanceStore.write(refs.uid, loaded.appearance));
    }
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
    final recurringDone = runRecurringCatchup(ref).catchError((Object e) {
      if (kDebugMode) debugPrint('[Ledger] recurring catch-up error: $e');
      return CatchupReport.empty;
    });
    final statementsDone = runStatementCatchup(ref).catchError((Object e) {
      if (kDebugMode) debugPrint('[Ledger] statement catch-up error: $e');
      return StatementCatchupReport.empty;
    });
    // Once catch-up has settled (newly generated docs surface synchronously
    // via Firestore's latency-compensated local snapshots), refresh the
    // scheduled local reminders from the resulting ledger state. Idempotent:
    // deterministic ids + cancel-all-then-schedule (no-op while disabled).
    Future.wait<Object?>([recurringDone, statementsDone]).whenComplete(() {
      rescheduleLedgerNotifications(ref).catchError((Object e) {
        if (kDebugMode) debugPrint('[Ledger] notification reschedule error: $e');
      });
    });
  }

  var repairRunning = false;
  var repairAgain = false;
  var disposed = false;
  Future<void> repairLateEntries() async {
    if (repairRunning) {
      repairAgain = true;
      return;
    }
    repairRunning = true;
    try {
      do {
        repairAgain = false;
        await StatementReconciler(db, refs).repairUnsettledStatements();
      } while (repairAgain && !disposed);
    } catch (_) {
      // A later snapshot/resume retries; never turn a saved entry into a UI error.
    } finally {
      repairRunning = false;
    }
  }

  final catchupSub = ref.listen(ledgerDataProvider, (_, data) {
    maybeCatchUp();
    if (!data.loaded) return;
    final open = data.statements.where((s) => s.acceptsLateTransactions);
    final cashbackTagIds = {
      for (final tag in data.tags)
        if (isCashbackTag(tag.name)) tag.id,
    };
    if (data.transactions.any((t) => t.statementId == null &&
        open.any((s) => belongsToStatement(s, t,
            cashbackTagIds: cashbackTagIds)))) {
      unawaited(repairLateEntries());
    }
  });
  maybeCatchUp(); // in case data is already loaded when this provider builds

  ref.onDispose(() {
    disposed = true;
    settingsSub.cancel();
    sub?.cancel();
    catchupSub.close();
  });
});

/// A Ref-backed handle so widgets (which only hold a `WidgetRef`) can trigger a
/// fresh catch-up pass — e.g. on app resume after the calendar day rolled over,
/// which the once-per-cold-start [ledgerSyncProvider] path would otherwise miss.
final catchupRunnerProvider = Provider<CatchupRunner>(CatchupRunner.new);

class CatchupRunner {
  const CatchupRunner(this.ref);
  final Ref ref;

  /// Re-runs recurring + statement catch-up, then reschedules notifications.
  /// Idempotent — safe to call repeatedly; already-generated occurrences skip.
  Future<void> run() async {
    await Future.wait<Object?>([
      runRecurringCatchup(ref).catchError((_) => CatchupReport.empty),
      runStatementCatchup(ref).catchError((_) => StatementCatchupReport.empty),
    ]);
    await rescheduleLedgerNotifications(ref).catchError((_) {});
  }
}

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

  final gateway =
      FirestoreCatchupGateway(refs, writer, recurring, ref.read(sharedWriterProvider));
  final report = await RecurringCatchupService(gateway).run(
    rules: data.recurringRules,
    liveSubAccountIds: liveSubAccountIds,
    today: recurrenceToday(now),
  );
  ref.read(lastCatchupReportProvider.notifier).state = report;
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
  final today = recurrenceToday(now);

  // The UI snapshot only holds a recent window of transactions (paged), which
  // would silently understate older cycles' statement amounts. Query the full
  // date range the uncovered cycles need directly from Firestore instead.
  final cycleTransactions = cards.isEmpty
      ? const <LedgerTransaction>[]
      : await _statementCycleTransactions(refs, cards, data.statements, today);

  final gateway = FirestoreStatementCatchupGateway(refs, writer);
  final report = await StatementCatchupService(gateway).run(
    cards: cards,
    allStatements: data.statements,
    allTransactions: cycleTransactions,
    today: today,
    subAccounts: data.subAccounts,
    cashbackTagIds: {
      for (final tag in data.tags)
        if (isCashbackTag(tag.name)) tag.id,
    },
  );
  // Existing cycles may have omissions older than the streamed transaction window.
  await StatementReconciler(ref.read(firestoreProvider), refs)
      .repairUnsettledStatements();
  if (kDebugMode) {
    debugPrint('[Ledger] statement catch-up: $report');
  }
  return report;
}

/// Fetches every (non-deleted) transaction the statement planner could need,
/// via a single Firestore date-range query rather than the UI's 200-row window.
///
/// Lower bound: the earliest uncovered day across all cards — for a card with
/// prior statements that is the day after its latest `periodEnd`; a card with
/// no statements needs history back to its first transaction, so the user's
/// earliest transaction date is used as the floor (one `limit(1)` query).
/// Firestore cannot filter by card server-side (source/destination is an OR),
/// so per-card scoping stays in the planner; dates are offset-less local ISO
/// strings, which order lexicographically.
Future<List<LedgerTransaction>> _statementCycleTransactions(
  FirestoreRefs refs,
  List<Account> cards,
  List<CardStatement> statements,
  DateTime today,
) async {
  DateTime? lowerBound;
  var needEarliest = false;
  for (final card in cards) {
    DateTime? covered;
    for (final s in statements) {
      if (s.cardAccountId != card.id) continue;
      final pe = DateTime(s.periodEnd.year, s.periodEnd.month, s.periodEnd.day);
      if (covered == null || pe.isAfter(covered)) covered = pe;
    }
    if (covered == null) {
      needEarliest = true;
      continue;
    }
    final start = DateTime(covered.year, covered.month, covered.day + 1);
    if (lowerBound == null || start.isBefore(lowerBound)) lowerBound = start;
  }
  if (needEarliest) {
    final first = await refs.transactions.orderBy('date').limit(1).get();
    if (first.docs.isNotEmpty) {
      final d = DateTime.parse(first.docs.first.data()['date'] as String);
      final day = DateTime(d.year, d.month, d.day);
      if (lowerBound == null || day.isBefore(lowerBound)) lowerBound = day;
    }
  }
  if (lowerBound == null) return const [];

  // Upper bound: cycles can only close on or before today, so future-dated
  // entries are irrelevant. Exclusive bound = start of tomorrow.
  final upper = DateTime(today.year, today.month, today.day + 1);
  final snap = await refs.transactions
      .where('date', isGreaterThanOrEqualTo: lowerBound.toIso8601String())
      .where('date', isLessThan: upper.toIso8601String())
      .get();
  return [
    for (final doc in snap.docs) LedgerTransaction.fromMap(doc.id, doc.data()),
  ].where((t) => !t.deleted).toList();
}

/// Clears everything held in memory for the previous identity — ledger
/// snapshot, preferences, search results, scheduled reminders — when the uid
/// changes (sign-out or account switch). The new identity's Firestore streams
/// then fill it back in. Appearance is kept: it is cosmetic and cached per uid.
void resetSessionState(WidgetRef ref) {
  ref.read(ledgerDataProvider.notifier).set(LedgerData.empty());
  final appearance = ref.read(appSettingsProvider).appearance;
  ref.read(appSettingsProvider.notifier).setLocal(AppSettings(appearance: appearance));
  ref.read(hiddenBalanceProvider.notifier).setLocal(false);
  ref.read(notificationsEnabledProvider.notifier).setLocal(false);
  ref.read(notificationServiceProvider).cancelAll().catchError((Object _) {});
  ref.invalidate(activityResultsProvider);
  ref.invalidate(insightsFilterProvider);
  ref.invalidate(lastCatchupReportProvider);
}
