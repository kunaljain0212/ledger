import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/shared/shared_models.dart';
import 'firebase_providers.dart';
import 'shared_writer.dart';

/// The signed-in user's shared-expenses identity, or null when the user has no
/// email (anonymous, unlinked) — Friends requires a real email to invite and be
/// invited. Watches [currentUserProvider] so it updates when an anonymous user
/// links Google/email.
final sharedUserProvider = Provider<SharedUser?>((ref) {
  // `currentUserProvider` (userChanges) catches later profile/link updates, but
  // its first emit lags `authStateProvider` (authStateChanges) on cold start —
  // and the recurring catch-up, gated on authState, can fire in that gap. If it
  // does, a due *shared* rule sees a null writer and errors, then never retries
  // (catch-up latches once per session). Fall back to authState's already-
  // emitted user so this resolves in lockstep with the Firestore refs.
  final user = ref.watch(currentUserProvider).valueOrNull ??
      ref.watch(authStateProvider).valueOrNull;
  final email = user?.email;
  if (user == null || email == null || email.isEmpty) return null;
  return SharedUser(
    uid: user.uid,
    name: (user.displayName?.trim().isNotEmpty ?? false)
        ? user.displayName!.trim()
        : email.split('@').first,
    email: email,
  );
});

/// Writer for all shared mutations (null until the user can use Friends).
final sharedWriterProvider = Provider<SharedWriter?>((ref) {
  final refs = ref.watch(firestoreRefsProvider);
  final me = ref.watch(sharedUserProvider);
  final txns = ref.watch(transactionWriterProvider);
  if (refs == null || me == null || txns == null) return null;
  return SharedWriter(refs, me, txns);
});

/// Everything the Friends area needs, in one snapshot. Fetched on demand
/// (pull model — no push/notifications): landing on a Friends screen refreshes
/// it via `ref.invalidate(sharedLedgerProvider)`.
class SharedLedger {
  const SharedLedger({
    required this.connections,
    required this.expenses,
    required this.settlements,
    required this.incomingInvites,
    required this.sentInvites,
  });

  final List<Connection> connections;
  final List<SharedExpense> expenses;
  final List<Settlement> settlements;
  final List<Invitation> incomingInvites;
  final List<Invitation> sentInvites;

  static const empty = SharedLedger(
    connections: [],
    expenses: [],
    settlements: [],
    incomingInvites: [],
    sentInvites: [],
  );

  List<SharedExpense> expensesWith(String connectionId) =>
      [for (final e in expenses) if (e.connectionId == connectionId) e];

  List<Settlement> settlementsWith(String connectionId) =>
      [for (final s in settlements) if (s.connectionId == connectionId) s];
}

/// Refetches the shared ledger and completes only once the fresh snapshot has
/// landed. UI actions await this before closing a sheet, so the screen behind
/// it is already up to date when it reappears (no late-arriving strike-through
/// or silently changing balance).
Future<void> refreshSharedLedger(WidgetRef ref) {
  ref.invalidate(sharedLedgerProvider);
  return ref.read(sharedLedgerProvider.future);
}

/// Fetches the shared ledger for the signed-in user. `autoDispose` so it is
/// re-fetched fresh whenever a Friends screen mounts and invalidates it.
final sharedLedgerProvider =
    FutureProvider.autoDispose<SharedLedger>((ref) async {
  final refs = ref.watch(firestoreRefsProvider);
  final me = ref.watch(sharedUserProvider);
  if (refs == null || me == null) return SharedLedger.empty;

  final results = await Future.wait([
    refs.connections.where('memberUids', arrayContains: me.uid).get(),
    refs.sharedExpenses.where('memberUids', arrayContains: me.uid).get(),
    refs.settlements.where('memberUids', arrayContains: me.uid).get(),
    refs.invitations
        .where('toEmailLower', isEqualTo: me.emailLower)
        .where('status', isEqualTo: InvitationStatus.pending.name)
        .get(),
    refs.invitations.where('fromUid', isEqualTo: me.uid).get(),
  ]);

  final ledger = SharedLedger(
    connections: [
      for (final d in results[0].docs) Connection.fromMap(d.id, d.data())
    ]..removeWhere((c) => c.state == ConnectionState.removed),
    expenses: [
      for (final d in results[1].docs) SharedExpense.fromMap(d.id, d.data())
    ],
    settlements: [
      for (final d in results[2].docs) Settlement.fromMap(d.id, d.data())
    ],
    incomingInvites: [
      for (final d in results[3].docs) Invitation.fromMap(d.id, d.data())
    ],
    sentInvites: [
      for (final d in results[4].docs) Invitation.fromMap(d.id, d.data())
    ],
  );

  // Reconcile this device's own ledger to the shared log: write my settlement
  // account entries for anything confirmed since the last pull. Idempotent.
  // Both passes run concurrently, and are deliberately NOT awaited: they only
  // touch this user's *personal* ledger (which streams into the UI on its own),
  // never the shared documents this provider returns. Awaiting them made every
  // Friends refresh wait on a write round-trip per expense before a single
  // balance could be painted.
  final writer = ref.read(sharedWriterProvider);
  if (writer != null) {
    unawaited(Future.wait([
      writer.reconcileMyLedger(ledger.settlements),
      writer.reconcileMyShares(ledger.expenses),
    ]).catchError((Object e) {
      if (kDebugMode) debugPrint('[Ledger] shared reconcile error: $e');
      return <void>[];
    }));
  }
  return ledger;
});

/// What a transaction list row needs to describe a split without opening it:
/// who paid, how many ways, the full bill and this user's own share.
class SplitRowInfo {
  const SplitRowInfo({
    required this.payerName,
    required this.iPaid,
    required this.ways,
    required this.billTotalMinor,
    required this.myShareMinor,
    required this.currency,
    required this.myShareDisputed,
  });

  /// Display name of the payer, or `'You'`.
  final String payerName;
  final bool iPaid;

  /// How many participants the bill is split between.
  final int ways;
  final int billTotalMinor;
  final int myShareMinor;
  final String currency;
  final bool myShareDisputed;

  /// The payer's first name — row meta and outcome copy stay short.
  String get payerFirstName =>
      iPaid ? 'you' : payerName.split(' ').first;

  /// This user owes the entire bill — a "split" in name only, because there is
  /// no second share to compare against. Rows say "all yours" rather than
  /// quoting the same figure twice or claiming "1 ways".
  bool get isWholeBillYours =>
      billTotalMinor > 0 && myShareMinor == billTotalMinor;
}

/// Split descriptors keyed by shared-expense id. Used by the transaction lists
/// and the detail screen so a split row can state whose it is, how it divides
/// and what part of it is this user's.
///
/// Empty while the shared ledger is still loading (or the user has no Friends
/// identity) — a row still shows the split glyph from its own transaction, and
/// fills in these figures when the pull lands.
final splitRowInfoProvider = Provider.autoDispose<Map<String, SplitRowInfo>>((ref) {
  final me = ref.watch(sharedUserProvider);
  final ledger = ref.watch(sharedLedgerProvider).valueOrNull;
  if (me == null || ledger == null) return const {};
  final byConnection = {for (final c in ledger.connections) c.id: c};
  return {
    for (final e in ledger.expenses)
      e.id: SplitRowInfo(
        // The creator is the payer (see SharedWriter.createSharedExpense).
        payerName: e.creatorId == me.uid
            ? 'You'
            : (byConnection[e.connectionId]?.displayName(e.creatorId) ??
                'Friend'),
        iPaid: e.creatorId == me.uid,
        ways: e.shares.length,
        billTotalMinor: e.totalMinor,
        myShareMinor: e.shareFor(me.uid)?.amountMinor ?? 0,
        currency: e.currency,
        myShareDisputed: e.shareFor(me.uid)?.state == ShareState.disputed,
      ),
  };
});
