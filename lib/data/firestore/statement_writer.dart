import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/models/card_statement.dart';
import '../../domain/statements.dart';
import 'firestore_refs.dart';

/// Persists credit-card statement generation and payment status changes.
///
/// - [create] freezes a planned billing cycle into an immutable `cardStatements`
///   document and tags its included transactions with the statement id (so later
///   edits to them are refused), atomically in one batch.
/// - [markPaid] flips a statement to paid without moving any money (the UI warns
///   the user first).
/// - [applyPayment] records that a real bill payment covered part/all of the
///   outstanding statements, splitting oldest-first. The money movement itself is
///   a separate transfer transaction written through [TransactionWriter].
class StatementWriter {
  StatementWriter(this._db, this.refs);
  final FirebaseFirestore _db;
  final FirestoreRefs refs;

  /// Freezes [planned] and tags its transactions, in one atomic batch.
  Future<void> create(PlannedStatement planned) async {
    final batch = _db.batch();
    batch.set(refs.cardStatements.doc(planned.id), {
      ...planned.toStatement().toMap(),
      'generatedAt': FieldValue.serverTimestamp(),
    });
    for (final txnId in planned.includedTxnIds) {
      batch.set(
        refs.transactions.doc(txnId),
        {'statementId': planned.id, 'updatedAt': FieldValue.serverTimestamp()},
        SetOptions(merge: true),
      );
    }
    await batch.commit();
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
