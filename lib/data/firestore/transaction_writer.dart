import '../../core/money/money.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import 'firestore_refs.dart';
import 'statement_reconciler.dart';

/// Writes transactions and applies their balance effects **atomically** — the
/// ledger row and the affected sub-account balances are committed in one
/// Firestore transaction, so a transaction never exists with only some of its
/// effects applied (invariant, ADR-0002).
///
/// Sign convention for a sub-account's `currentBalanceMinor`:
/// - expense: source −amount
/// - income: destination +amount
/// - transfer: source −amount, destination +amount
/// - refund: destination +amount (reduces card outstanding, which is negative)
/// - adjustment: destination set-delta (handled by the reconcile flow, not here)
class TransactionWriter {
  TransactionWriter(this._db, this.refs);
  final FirebaseFirestore _db;
  final FirestoreRefs refs;

  Future<void> create(LedgerTransaction txn) async {
    _validate(txn);
    final statements = StatementReconciler(_db, refs);
    final candidates = await statements.candidatesFor(txn);
    await _db.runTransaction((tx) async {
      final txnRef = refs.transactions.doc(txn.id);

      // Idempotency guard: if the document already exists (double-tap, two
      // concurrent generators racing on the same deterministic id), do nothing
      // — otherwise the balance deltas would be applied twice.
      final existing = await tx.get(txnRef);
      if (existing.exists) return;

      final statement = await statements.prepareMutation(
        tx, next: txn, candidateIds: candidates.ids,
        cashbackTagIds: candidates.cashbackTagIds,
      );

      // Compute per-sub-account deltas.
      final deltas = _deltas(txn);

      // Read current balances, then apply.
      final current = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final entry in deltas.entries) {
        final ref = refs
            .subAccounts(entry.key.accountId)
            .doc(entry.key.subAccountId);
        current[entry.key.subAccountId] = await tx.get(ref);
      }

      for (final entry in deltas.entries) {
        final snap = current[entry.key.subAccountId]!;
        final prev =
            (snap.data()?['currentBalanceMinor'] as num?)?.toInt() ?? 0;
        tx.update(
          refs.subAccounts(entry.key.accountId).doc(entry.key.subAccountId),
          {
            'currentBalanceMinor': prev + entry.value,
            'updatedAt': FieldValue.serverTimestamp(),
          },
        );
      }

      tx.set(txnRef, {
        ...txn.toMap(),
        'statementId': statement.statementId,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      statement.apply(tx);
    });
  }

  /// Updates an existing transaction, re-diffing its balance effects
  /// **atomically**. The previous effects are reversed and the new ones applied
  /// in one Firestore transaction, so balances stay exactly consistent even when
  /// the amount, kind, accounts, or tag change. The document id is preserved and
  /// `createdAt` is left untouched.
  Future<void> update(
    LedgerTransaction previous,
    LedgerTransaction updated,
  ) async {
    if (previous.id != updated.id) {
      throw ArgumentError('update must preserve the transaction id');
    }
    _validate(updated);
    final statements = StatementReconciler(_db, refs);
    final candidates = await statements.candidatesFor(updated);
    await _db.runTransaction((tx) async {
      // Reverse the effects the ledger actually recorded, not what the caller
      // remembers: read the stored document inside the transaction so a stale
      // in-memory `previous` (edited elsewhere, delayed snapshot) can never
      // corrupt balances.
      final storedSnap = await tx.get(refs.transactions.doc(updated.id));
      final storedData = storedSnap.data();
      if (storedData == null) {
        throw StateError('transaction ${updated.id} does not exist');
      }
      final stored = LedgerTransaction.fromMap(updated.id, storedData);
      if (stored.deleted) {
        throw StateError('transaction ${updated.id} is deleted');
      }
      final statement = await statements.prepareMutation(
        tx, previous: stored, next: updated, candidateIds: candidates.ids,
        cashbackTagIds: candidates.cashbackTagIds,
      );
      final net = updateNetDeltas(stored, updated);

      // Firestore requires all reads before any writes.
      final snaps = <AccountRef, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final ref in net.keys) {
        snaps[ref] = await tx.get(
          refs.subAccounts(ref.accountId).doc(ref.subAccountId),
        );
      }
      net.forEach((ref, delta) {
        if (delta == 0) return;
        final prev =
            (snaps[ref]!.data()?['currentBalanceMinor'] as num?)?.toInt() ?? 0;
        tx.update(refs.subAccounts(ref.accountId).doc(ref.subAccountId), {
          'currentBalanceMinor': prev + delta,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });

      tx.update(refs.transactions.doc(updated.id), {
        ...updated.toMap(),
        'statementId': statement.statementId,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      statement.apply(tx);
    });
  }

  /// Changes only this user's private category for [txn]. Shared-expense rows
  /// use this path because their amount/split is managed through Friends, while
  /// tags belong to the individual user's ledger and have no balance effect.
  Future<void> updateTag(LedgerTransaction txn, String? tagId) async {
    await _db.runTransaction((tx) async {
      final ref = refs.transactions.doc(txn.id);
      final snap = await tx.get(ref);
      final data = snap.data();
      if (data == null || data['deleted'] == true) {
        throw StateError('transaction ${txn.id} is unavailable');
      }
      tx.update(ref, {
        'tagId': tagId,
        if (txn.sharedExpenseId != null) 'tagIsPrivate': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Deletes a transaction and reverses its balance effects exactly once.
  /// Idempotent: a missing or already-tombstoned document is a no-op, so a
  /// double-tap or retry never reverses balances twice.
  Future<void> delete(LedgerTransaction txn) async {
    await _db.runTransaction((tx) async {
      final txnSnap = await tx.get(refs.transactions.doc(txn.id));
      final data = txnSnap.data();
      if (data == null || data['deleted'] == true) return;
      // Reverse the effects the ledger actually recorded, not the caller's
      // possibly-stale copy.
      final stored = LedgerTransaction.fromMap(txn.id, data);
      final statement = await StatementReconciler(_db, refs)
          .prepareMutation(tx, previous: stored);
      final deltas = _deltas(stored);
      final current = <AccountRef, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final entry in deltas.entries) {
        final ref = refs
            .subAccounts(entry.key.accountId)
            .doc(entry.key.subAccountId);
        current[entry.key] = await tx.get(ref);
      }
      for (final entry in deltas.entries) {
        final ref = refs
            .subAccounts(entry.key.accountId)
            .doc(entry.key.subAccountId);
        final snap = current[entry.key]!;
        final prev =
            (snap.data()?['currentBalanceMinor'] as num?)?.toInt() ?? 0;
        tx.update(ref, {
          'currentBalanceMinor': prev - entry.value, // reverse
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      // Soft-delete (tombstone) to preserve audit + keep queries consistent.
      tx.update(refs.transactions.doc(txn.id), {
        'deleted': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      statement.apply(tx);
    });
  }

  /// Reconciles a sub-account's recorded balance to [actualMinor].
  ///
  /// - [asCorrection] true: set the balance and append an immutable
  ///   `balanceAdjustments` audit record. Excluded from income/spending.
  /// - false: represent the difference as a real income/expense entry so it
  ///   shows in analytics. Either way the previous balance is preserved in the
  ///   audit trail (no silent overwrite).
  Future<void> reconcile({
    required AccountRef subAccount,
    required int actualMinor,
    required bool asCorrection,
    DateTime? effectiveDate,
    String? note,
  }) async {
    await _db.runTransaction((tx) async {
      final subRef = refs
          .subAccounts(subAccount.accountId)
          .doc(subAccount.subAccountId);
      final snap = await tx.get(subRef);
      final previous =
          (snap.data()?['currentBalanceMinor'] as num?)?.toInt() ?? 0;
      final diff = actualMinor - previous;
      if (diff == 0) return;

      tx.set(refs.balanceAdjustments.doc(), {
        'subAccountId': subAccount.subAccountId,
        'accountId': subAccount.accountId,
        'previousMinor': previous,
        'newMinor': actualMinor,
        'diffMinor': diff,
        'kind': asCorrection ? 'correction' : 'transaction',
        'effectiveDate': (effectiveDate ?? DateTime.now()).toIso8601String(),
        'note': note,
        'createdAt': FieldValue.serverTimestamp(),
      });

      if (!asCorrection) {
        final positive = diff > 0;
        tx.set(
          refs.transactions.doc(
            't_recon_${subAccount.subAccountId}_'
            '${(effectiveDate ?? DateTime.now()).millisecondsSinceEpoch}',
          ),
          {
            'kind': positive ? 'income' : 'expense',
            'title': positive ? 'Balance increase' : 'Balance decrease',
            'amountMinor': diff.abs(),
            'currency': Money.ledgerCurrency,
            'date': (effectiveDate ?? DateTime.now()).toIso8601String(),
            if (positive)
              'destination': subAccount.toMap()
            else
              'source': subAccount.toMap(),
            'creationSource': 'system',
            'deleted': false,
            'schemaVersion': 1,
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          },
        );
      }

      tx.update(subRef, {
        'currentBalanceMinor': actualMinor,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Map<AccountRef, int> _deltas(LedgerTransaction txn) => balanceDeltas(txn);

  /// The net per-sub-account balance change when replacing [previous] with
  /// [updated]: `newDeltas − oldDeltas`, combined across all affected refs.
  /// Zero-net refs are retained (callers skip them). Pure and unit-tested so
  /// the edit re-diff is verified independently of Firestore.
  static Map<AccountRef, int> updateNetDeltas(
    LedgerTransaction previous,
    LedgerTransaction updated,
  ) {
    final net = <AccountRef, int>{};
    balanceDeltas(previous).forEach((ref, v) => net[ref] = (net[ref] ?? 0) - v);
    balanceDeltas(updated).forEach((ref, v) => net[ref] = (net[ref] ?? 0) + v);
    return net;
  }

  /// Pure mapping of a transaction to signed minor-unit deltas keyed by the
  /// affected sub-account ref. Exposed (and unit-tested) so the balance-effect
  /// invariant is verified independently of Firestore.
  static Map<AccountRef, int> balanceDeltas(LedgerTransaction txn) {
    final amt = txn.amountMinor;
    switch (txn.kind) {
      case TransactionKind.expense:
        return {if (txn.source != null) txn.source!: -amt};
      case TransactionKind.income:
        return {if (txn.destination != null) txn.destination!: amt};
      case TransactionKind.transfer:
        return {
          if (txn.source != null) txn.source!: -amt,
          if (txn.destination != null) txn.destination!: amt,
        };
      case TransactionKind.refund:
        return {if (txn.destination != null) txn.destination!: amt};
      case TransactionKind.adjustment:
        // Corrections surface as adjustments: a rise credits `destination`, a
        // drop debits `source`. Handle both so historical walk-back is exact.
        return {
          if (txn.source != null) txn.source!: -amt,
          if (txn.destination != null) txn.destination!: amt,
        };
      case TransactionKind.settlement:
        // One-sided real cash movement to/from an external person: debtor
        // side has a source (−amt), creditor side has a destination (+amt).
        return {
          if (txn.source != null) txn.source!: -amt,
          if (txn.destination != null) txn.destination!: amt,
        };
    }
  }

  void _validate(LedgerTransaction txn) {
    if (txn.amountMinor < 0) {
      throw ArgumentError('amount must be a positive magnitude');
    }
    switch (txn.kind) {
      // Expense and income may be account-less: a shared-expense
      // participant's own share, or an entry recorded before the user has
      // added any account. They count in analytics but move no balance.
      case TransactionKind.expense:
      case TransactionKind.income:
        break;
      case TransactionKind.transfer:
        if (txn.source == null || txn.destination == null) {
          throw ArgumentError('transfer requires source and destination');
        }
        if (txn.source!.subAccountId == txn.destination!.subAccountId) {
          throw ArgumentError('transfer source and destination must differ');
        }
      case TransactionKind.refund:
        if (txn.destination == null) {
          throw ArgumentError('refund requires a destination');
        }
      case TransactionKind.settlement:
        if (txn.source == null && txn.destination == null) {
          throw ArgumentError('settlement requires a source or destination');
        }
      case TransactionKind.adjustment:
        break;
    }
  }
}
