import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/statement_reconciliation.dart';
import '../../domain/statements.dart';
import 'firestore_refs.dart';
import 'statement_reconciler.dart';

/// Persists credit-card statement generation and payment status changes.
///
/// - [create] generates a planned billing cycle in `cardStatements`
///   document and tags its included transactions with the statement id (so later
///   edits to them are refused), atomically in one transaction.
/// - [markPaid] flips a statement to paid without moving any money (the UI warns
///   the user first).
/// - [applyPayment] records that a real bill payment covered part/all of the
///   outstanding statements, splitting oldest-first. The money movement itself is
///   a separate transfer transaction written through [TransactionWriter].
class StatementWriter {
  StatementWriter(this._db, this.refs);
  final FirebaseFirestore _db;
  final FirestoreRefs refs;

  /// Creates a cycle once, without overwriting a concurrently generated or paid
  /// statement. Re-read planned rows so an intervening edit/delete is respected.
  Future<void> create(PlannedStatement planned) async {
    final reconciler = StatementReconciler(_db, refs);
    final cashback = await reconciler.cashbackTagIds();
    await _db.runTransaction((tx) async {
      final statementRef = refs.cardStatements.doc(planned.id);
      if ((await tx.get(statementRef)).exists) return;
      final cycle = planned.toStatement();
      final included = <String>[];
      var amount = planned.openingMinor;
      for (final id in planned.includedTxnIds.toSet()) {
        final snap = await tx.get(refs.transactions.doc(id));
        if (!snap.exists) continue;
        final txn = LedgerTransaction.fromMap(id, snap.data()!);
        if (txn.statementId != null ||
            !belongsToStatement(cycle, txn, cashbackTagIds: cashback)) {
          continue;
        }
        included.add(id);
        amount += statementChargeDelta(txn, planned.cardAccountId,
            cashbackTagIds: cashback);
      }
      tx.set(statementRef, {
        ...cycle.toMap(),
        'statementMinor': amount,
        'transactionIds': included,
        'generatedAt': FieldValue.serverTimestamp(),
      });
      for (final id in included) {
        tx.update(refs.transactions.doc(id), {
          'statementId': planned.id,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    });
    // Catches transactions saved while the statement itself was being created.
    await reconciler.repairStatement(planned.toStatement(),
        cashbackTagIds: cashback);
  }

  /// Marks a statement paid without any balance change (see the confirm copy).
  Future<void> markPaid(String statementId) => refs.cardStatements
      .doc(statementId)
      .set({'markedPaid': true, 'updatedAt': FieldValue.serverTimestamp()},
          SetOptions(merge: true));

  /// Applies a bill payment of [amountMinor] across [unpaidOldestFirst],
  /// incrementing each statement's `paidMinor` oldest-first. Atomic per document
  /// via `FieldValue.increment`. Pass only statements with a positive remaining
  /// balance, ordered oldest cycle first. A no-op when nothing is owed.
  Future<void> applyPayment(
    List<CardStatement> unpaidOldestFirst,
    int amountMinor,
  ) async {
    final allocations = splitPaymentOldestFirst(unpaidOldestFirst, amountMinor);
    if (allocations.isEmpty) return;
    final batch = _db.batch();
    for (final a in allocations) {
      batch.set(
        refs.cardStatements.doc(a.statementId),
        {
          'paidMinor': FieldValue.increment(a.amountMinor),
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }
}
