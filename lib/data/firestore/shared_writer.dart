import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import 'firestore_refs.dart';
import 'transaction_writer.dart';

/// The signed-in user's shared-expenses identity. Requires a real email, so
/// anonymous users must link an account before using Friends.
class SharedUser {
  const SharedUser({
    required this.uid,
    required this.name,
    required this.email,
  });
  final String uid;
  final String name;
  final String email;
  String get emailLower => email.trim().toLowerCase();
}

/// All cross-user mutations for shared expenses. Writes directly to the
/// top-level shared collections (no Cloud Functions on the Spark plan) plus the
/// acting user's own ledger for the account-side cash movement. Ledger entries
/// use deterministic ids so a retry never double-applies a balance effect
/// (the [TransactionWriter] create/delete are already idempotent).
class SharedWriter {
  SharedWriter(this.refs, this.me, this._txns);
  final FirestoreRefs refs;
  final SharedUser me;
  final TransactionWriter _txns;

  // ── Invitations & connections ──────────────────────────────────────────────

  Future<void> sendInvitation(String toEmail) async {
    final lower = toEmail.trim().toLowerCase();
    if (lower.isEmpty || !lower.contains('@')) {
      throw ArgumentError('Enter a valid email address');
    }
    if (lower == me.emailLower) {
      throw ArgumentError("You can't invite yourself");
    }
    await refs.invitations.add({
      ...Invitation(
        id: '',
        fromUid: me.uid,
        fromName: me.name,
        fromEmail: me.email,
        toEmailLower: lower,
        status: InvitationStatus.pending,
      ).toMap(),
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> revokeInvitation(String invitationId) =>
      refs.invitations.doc(invitationId).delete();

  Future<void> declineInvitation(String invitationId) => refs.invitations
      .doc(invitationId)
      .update({'status': InvitationStatus.declined.name});

  /// Accepts an invitation: forms the (deterministic-id) connection with both
  /// sides' profiles and marks the invitation accepted, in one batch.
  Future<void> acceptInvitation(Invitation inv) async {
    final connId = connectionIdFor(me.uid, inv.fromUid);
    final conn = Connection(
      id: connId,
      memberUids: [me.uid, inv.fromUid],
      profiles: {
        me.uid: (name: me.name, email: me.email),
        inv.fromUid: (name: inv.fromName, email: inv.fromEmail),
      },
      state: ConnectionState.active,
    );
    final batch = refs.connections.firestore.batch();
    batch.set(refs.connections.doc(connId), {
      ...conn.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    batch.update(refs.invitations.doc(inv.id), {
      'status': InvitationStatus.accepted.name,
    });
    await batch.commit();
  }

  // ── Shared expenses ─────────────────────────────────────────────────────────

  /// Creates a shared expense and the payer's account entry. The account moved
  /// by the full [totalMinor]; analytics count only [me]'s own share.
  Future<SharedExpense> createSharedExpense({
    required Connection connection,
    required String title,
    required String currency,
    required int totalMinor,
    required DateTime date,
    required SplitMethod method,
    required List<ParticipantShare> shares,
    required AccountRef payerAccount,
    String? tagId,
    String? id,
    String? recurringRuleId,
  }) async {
    // A deterministic [id] (passed by the recurring catch-up) makes generation
    // idempotent: the SE doc and the payer's `t_se_<id>` entry converge on the
    // same docs across re-runs, so a partial write self-heals instead of duping.
    final expenseId = id ?? refs.sharedExpenses.doc().id;
    final expense = SharedExpense(
      id: expenseId,
      connectionId: connection.id,
      memberUids: connection.memberUids,
      creatorId: me.uid,
      title: title,
      currency: currency,
      totalMinor: totalMinor,
      date: date,
      splitMethod: method,
      shares: shares,
      payerAccountLabel: payerAccount.label,
    );
    await refs.sharedExpenses.doc(expenseId).set({
      ...expense.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
    });
    // Payer's real cash movement, tagged to the shared expense so analytics
    // attribute only the payer's share.
    await _txns.create(
      LedgerTransaction(
        id: 't_se_$expenseId',
        kind: TransactionKind.expense,
        title: title,
        amountMinor: totalMinor,
        currency: currency,
        date: date,
        source: payerAccount,
        tagId: tagId,
        sharedExpenseId: expenseId,
        personalShareMinor: expense.payerShareMinor(),
        recurringRuleId: recurringRuleId,
        creationSource: CreationSource.system,
      ),
    );
    return expense;
  }

  /// Edits an existing shared expense in place (creator-only and only while
  /// active). The shared document and payer ledger entry are updated in one
  /// Firestore transaction, including the exact net account-balance delta.
  Future<SharedExpense> updateSharedExpense({
    required SharedExpense existing,
    required String title,
    required int totalMinor,
    required DateTime date,
    required SplitMethod method,
    required List<ParticipantShare> shares,
    required AccountRef payerAccount,
    String? tagId,
  }) async {
    if (existing.creatorId != me.uid) {
      throw StateError('only the creator can edit a shared expense');
    }
    if (!existing.isActive) {
      throw StateError('cancelled shared expenses cannot be edited');
    }
    if (totalMinor <= 0) {
      throw ArgumentError('amount must be positive');
    }

    final updatedExpense = SharedExpense(
      id: existing.id,
      connectionId: existing.connectionId,
      memberUids: existing.memberUids,
      creatorId: existing.creatorId,
      title: title,
      currency: existing.currency,
      totalMinor: totalMinor,
      date: date,
      splitMethod: method,
      shares: shares,
      state: existing.state,
      payerAccountLabel: payerAccount.label,
      createdAt: existing.createdAt,
    );

    final expenseRef = refs.sharedExpenses.doc(existing.id);
    final ledgerRef = refs.transactions.doc('t_se_${existing.id}');
    await refs.sharedExpenses.firestore.runTransaction((tx) async {
      // Re-check both documents in the transaction so a concurrent cancel or
      // ledger mutation cannot be overwritten by a stale edit screen.
      final expenseSnap = await tx.get(expenseRef);
      final ledgerSnap = await tx.get(ledgerRef);
      final expenseData = expenseSnap.data();
      final ledgerData = ledgerSnap.data();
      if (expenseData == null) {
        throw StateError('shared expense ${existing.id} does not exist');
      }
      final storedExpense = SharedExpense.fromMap(existing.id, expenseData);
      if (storedExpense.creatorId != me.uid) {
        throw StateError('only the creator can edit a shared expense');
      }
      if (!storedExpense.isActive) {
        throw StateError('cancelled shared expenses cannot be edited');
      }
      if (ledgerData == null || ledgerData['deleted'] == true) {
        throw StateError(
          'payer ledger entry for ${existing.id} is unavailable',
        );
      }

      final previous = LedgerTransaction.fromMap(ledgerRef.id, ledgerData);
      final updatedLedger = LedgerTransaction(
        id: previous.id,
        kind: TransactionKind.expense,
        title: title,
        amountMinor: totalMinor,
        currency: existing.currency,
        date: date,
        description: previous.description,
        timeZone: previous.timeZone,
        source: payerAccount,
        tagId: tagId,
        recurringRuleId: previous.recurringRuleId,
        statementId: previous.statementId,
        sharedExpenseId: existing.id,
        personalShareMinor: updatedExpense.payerShareMinor(),
        creationSource: previous.creationSource,
        createdAt: previous.createdAt,
        schemaVersion: previous.schemaVersion,
      );
      final net = TransactionWriter.updateNetDeltas(previous, updatedLedger);

      // Firestore transactions require all reads before the first write.
      final balanceSnaps =
          <AccountRef, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final account in net.keys) {
        balanceSnaps[account] = await tx.get(
          refs.subAccounts(account.accountId).doc(account.subAccountId),
        );
      }

      net.forEach((account, delta) {
        if (delta == 0) return;
        final previousBalance =
            (balanceSnaps[account]!.data()?['currentBalanceMinor'] as num?)
                ?.toInt() ??
            0;
        tx.update(
          refs.subAccounts(account.accountId).doc(account.subAccountId),
          {
            'currentBalanceMinor': previousBalance + delta,
            'updatedAt': FieldValue.serverTimestamp(),
          },
        );
      });
      tx.update(ledgerRef, {
        ...updatedLedger.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      // Write only shared fields: immutable membership/creator metadata and
      // the original createdAt remain untouched. Tags are private to each
      // user's ledger, so scrub the legacy shared tag if one is present.
      tx.update(expenseRef, {
        'title': title,
        'totalMinor': totalMinor,
        'date': date.toIso8601String(),
        'splitMethod': method.name,
        'shares': [for (final share in shares) share.toMap()],
        'payerAccountLabel': payerAccount.label,
        'tagId': FieldValue.delete(),
      });
    });
    return updatedExpense;
  }

  /// Sets the current user's own share to disputed (or back to confirmed).
  /// Only the affected participant may call this (CONSENT-002).
  Future<void> setShareDispute(
    SharedExpense e, {
    required bool disputed,
    String? note,
  }) async {
    final updated = [
      for (final s in e.shares)
        if (s.uid == me.uid)
          s.copyWith(
            state: disputed ? ShareState.disputed : ShareState.confirmed,
            disputeNote: disputed ? note : null,
          )
        else
          s,
    ];
    await refs.sharedExpenses.doc(e.id).update({
      'shares': [for (final s in updated) s.toMap()],
    });
  }

  /// Creator cancels a shared expense (pre-settlement) and reverses their
  /// account entry. History is retained (state → cancelled).
  Future<void> cancelSharedExpense(SharedExpense e) async {
    await refs.sharedExpenses.doc(e.id).update({
      'state': SharedExpenseState.cancelled.name,
    });
    await _txns.delete(
      LedgerTransaction(
        id: 't_se_${e.id}',
        kind: TransactionKind.expense,
        title: e.title,
        amountMinor: e.totalMinor,
        currency: e.currency,
        date: e.date,
      ),
    );
  }

  // ── Settlements ──────────────────────────────────────────────────────────────

  /// Records a settlement in `pending`. The initiator's chosen account (if any)
  /// is stored on the doc; no ledger entry is written until the settlement is
  /// confirmed, and each user only ever writes their *own* ledger (see
  /// [reconcileMyLedger]) — clients cannot write to another user's ledger.
  Future<void> recordSettlement({
    required Connection connection,
    required String fromUid,
    required String toUid,
    required int amountMinor,
    required String currency,
    required SettlementMethod method,
    String? note,
    AccountRef? myAccount,
  }) async {
    final id = refs.settlements.doc().id;
    final iAmDebtor = me.uid == fromUid;
    final s = Settlement(
      id: id,
      connectionId: connection.id,
      memberUids: connection.memberUids,
      fromUid: fromUid,
      toUid: toUid,
      initiatorUid: me.uid,
      amountMinor: amountMinor,
      currency: currency,
      method: method,
      state: SettlementState.pending,
      note: note,
      fromAccount: iAmDebtor ? myAccount : null,
      toAccount: iAmDebtor ? null : myAccount,
    );
    await refs.settlements.doc(id).set({
      ...s.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  /// Counterparty confirms a pending settlement: records their own chosen
  /// account and flips state to confirmed. Allocations/balance are derived, so
  /// nothing else is written server-side (SETTLE-002/003).
  Future<void> confirmSettlement(
    Settlement s, {
    SettlementMethod? method,
    AccountRef? myAccount,
  }) async {
    final iAmDebtor = me.uid == s.fromUid;
    await refs.settlements.doc(s.id).update({
      'state': SettlementState.confirmed.name,
      if (iAmDebtor && myAccount != null) 'fromAccount': myAccount.toMap(),
      if (!iAmDebtor && myAccount != null) 'toAccount': myAccount.toMap(),
    });
  }

  /// Counterparty rejects a pending settlement. No ledger entry was ever
  /// written (entries only appear on confirm), so there is nothing to void.
  Future<void> rejectSettlement(Settlement s) => refs.settlements
      .doc(s.id)
      .update({'state': SettlementState.rejected.name});

  /// Writes the current user's own settlement ledger entries for every
  /// confirmed settlement where they chose a real account and the entry does
  /// not yet exist. Idempotent (deterministic id + [TransactionWriter]'s
  /// existence guard), so it is safe to run on every pull. This stands in for a
  /// Cloud Function: each device reconciles its own ledger to the shared log.
  Future<void> reconcileMyLedger(Iterable<Settlement> settlements) async {
    for (final s in settlements) {
      if (!s.isConfirmed) continue;
      final iAmDebtor = me.uid == s.fromUid;
      final account = iAmDebtor ? s.fromAccount : s.toAccount;
      if (!(me.uid == s.fromUid || me.uid == s.toUid) || account == null) {
        continue;
      }
      await _txns.create(
        LedgerTransaction(
          id: 't_settle_${s.id}_${me.uid}',
          kind: TransactionKind.settlement,
          title: 'Settlement',
          amountMinor: s.amountMinor,
          currency: s.currency,
          date: s.createdAt ?? DateTime.now(),
          // Debtor's cash leaves (source); creditor's cash arrives (destination).
          source: iAmDebtor ? account : null,
          destination: iAmDebtor ? null : account,
          sharedExpenseId: s.id,
          creationSource: CreationSource.system,
        ),
      );
    }
  }

  /// Books each non-payer participant's own share as an account-less spend
  /// entry, dated to the expense (PRD §9.1): the friend's dinner share counts
  /// in *their* analytics at creation, independent of any later settlement
  /// (which is a transfer, excluded from spend). The payer's own share is
  /// already booked inline by [createSharedExpense], so the payer is skipped.
  ///
  /// Same idempotent deterministic-id + reconcile pattern as [reconcileMyLedger]:
  /// the entry exists only while my share is confirmed and the expense is
  /// active, and is removed when I dispute, or the creator cancels/edits it
  /// away. Safe to run on every pull.
  /// Each expense is reconciled concurrently: the per-expense read/write pair
  /// touches only that expense's own entry, and running them in series made a
  /// Friends refresh cost one network round-trip per shared expense.
  Future<void> reconcileMyShares(Iterable<SharedExpense> expenses) =>
      Future.wait([for (final e in expenses) _reconcileMyShare(e)]);

  Future<void> _reconcileMyShare(SharedExpense e) async {
      final doc = refs.transactions.doc('t_se_share_${e.id}_${me.uid}');
      final snap = await doc.get();
      final share = e.shareFor(me.uid);
      final owed =
          me.uid != e.creatorId &&
          e.isActive &&
          share != null &&
          share.isConfirmed &&
          share.amountMinor > 0;
      // Written directly (not via [TransactionWriter]) because the participant's
      // share moves no cash — it has no account, so there is no balance effect to
      // apply. `merge` makes it idempotent and, crucially, resurrects the entry
      // after a dispute→withdraw (a tombstoned doc TransactionWriter.create would
      // refuse to recreate).
      if (owed) {
        final storedTagId = snap.data()?['tagId'] as String?;
        // Older rows copied the creator's private tag id onto participants and
        // predate local category editing. Clear that legacy value once. New
        // user choices carry the marker and always survive reconciliation.
        final myTagId = snap.data()?['tagIsPrivate'] == true
            ? storedTagId
            : null;
        await doc.set({
          ...LedgerTransaction(
            id: doc.id,
            kind: TransactionKind.expense,
            title: e.title,
            amountMinor: share.amountMinor,
            currency: e.currency,
            date: e.date,
            sharedExpenseId: e.id,
            tagId: myTagId,
            creationSource: CreationSource.system,
          ).toMap(),
          'tagIsPrivate': true,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } else {
        // Not owed (I'm the payer, share disputed, expense cancelled, or amount
        // recomputed to 0): tombstone only an entry a prior pull actually wrote,
        // never create an empty doc.
        if (snap.exists && snap.data()?['deleted'] != true) {
          await doc.update({
            'deleted': true,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
  }
}
