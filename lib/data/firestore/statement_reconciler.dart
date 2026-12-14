import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/enums.dart';
import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/recurrence.dart';
import '../../domain/statement_reconciliation.dart';
import '../../domain/statements.dart';
import 'firestore_refs.dart';

/// Statement metadata committed alongside a transaction's balance effects.
class StatementMutation {
  StatementMutation(this.statementId, this.updates);
  final String? statementId;
  final Map<DocumentReference<Map<String, dynamic>>, Map<String, dynamic>>
  updates;

  void apply(Transaction tx) {
    for (final entry in updates.entries) {
      tx.update(entry.key, {
        ...entry.value,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }
}

class StatementReconciler {
  StatementReconciler(this._db, this.refs);
  final FirebaseFirestore _db;
  final FirestoreRefs refs;

  Future<Set<String>> cashbackTagIds() async {
    final tags = await refs.tags.get();
    return {
      for (final tag in tags.docs)
        if (isCashbackTag(tag.data()['name'] as String?)) tag.id,
    };
  }

  Future<({List<String> ids, Set<String> cashbackTagIds})> candidatesFor(
    LedgerTransaction txn,
  ) async {
    final cashback = txn.kind == TransactionKind.income &&
            txn.destination != null &&
            txn.tagId != null
        ? await cashbackTagIds()
        : const <String>{};
    final cardId = switch (txn.kind) {
      TransactionKind.expense => txn.source?.accountId,
      TransactionKind.refund => txn.destination?.accountId,
      TransactionKind.income when cashback.contains(txn.tagId) =>
        txn.destination?.accountId,
      _ => null,
    };
    if (cardId == null) return (ids: const <String>[], cashbackTagIds: cashback);
    final card = await refs.accounts.doc(cardId).get();
    final statementDay =
        (card.data()?['card'] as Map?)?['statementDay'] as int?;
    final snapshots = await refs.cardStatements
        .where('cardAccountId', isEqualTo: cardId)
        .get();
    final ids = {
      for (final doc in snapshots.docs)
        if (belongsToStatement(CardStatement.fromMap(doc.id, doc.data()), txn,
            cashbackTagIds: cashback))
          doc.id,
      // Read the deterministic cycle doc even before generation commits. That
      // absent-document read makes Firestore retry a concurrent generation/save
      // rather than leaving a late entry unassigned outside the UI window.
      if (statementDay != null && statementDay > 0 && statementDay <= 31)
        _cycleId(cardId, statementDay, txn.date),
    }.toList();
    return (ids: ids, cashbackTagIds: cashback);
  }

  String _cycleId(String cardId, int statementDay, DateTime date) {
    final cut = firstStatementDateAfter(date, statementDay);
    final start = clampDayToMonth(cut.year, cut.month - 1, statementDay);
    return '${cardId}_${isoDate(start)}';
  }

  /// All reads happen here; apply the result only after balance reads finish.
  /// Reading the current statement in the same transaction serializes saves
  /// against payments, concurrent saves, edits, deletion and repair.
  Future<StatementMutation> prepareMutation(
    Transaction tx, {
    LedgerTransaction? previous,
    LedgerTransaction? next,
    List<String> candidateIds = const [],
    Set<String> cashbackTagIds = const {},
  }) async {
    final ids = {
      ...candidateIds,
      if (previous?.statementId != null) previous!.statementId!,
    }.toList()..sort();
    final statements = <String, CardStatement>{};
    for (final id in ids) {
      final snap = await tx.get(refs.cardStatements.doc(id));
      if (snap.exists) statements[id] = CardStatement.fromMap(id, snap.data()!);
    }
    String? nextId;
    for (final statement in statements.values) {
      if (next != null &&
          statement.acceptsLateTransactions &&
          belongsToStatement(statement, next, cashbackTagIds: cashbackTagIds)) {
        nextId = statement.id;
        break;
      }
    }
    final updates =
        <DocumentReference<Map<String, dynamic>>, Map<String, dynamic>>{};
    for (final statement in statements.values) {
      final previouslyIncluded =
          previous != null &&
          (previous.statementId == statement.id ||
              statement.transactionIds.contains(previous.id));
      if (previouslyIncluded && !statement.acceptsLateTransactions) {
        throw StateError('A settled statement cannot be changed');
      }
      if (!previouslyIncluded && nextId != statement.id) continue;
      // A linked income entry contributed as a credit even if its tag was renamed.
      final oldCharge = !previouslyIncluded
          ? 0
          : previous.kind == TransactionKind.income
              ? -previous.amountMinor
              : statementChargeDelta(previous, statement.cardAccountId);
      final newCharge = nextId == statement.id
          ? statementChargeDelta(next!, statement.cardAccountId,
              cashbackTagIds: cashbackTagIds)
          : 0;
      final members = statement.transactionIds.toSet();
      if (previouslyIncluded) members.remove(previous.id);
      if (nextId == statement.id) members.add(next!.id);
      updates[refs.cardStatements.doc(statement.id)] = {
        'statementMinor': statement.statementMinor - oldCharge + newCharge,
        'transactionIds': members.toList(),
      };
    }
    return StatementMutation(nextId, updates);
  }

  /// Full date-range queries repair old omissions outside the UI's paged window.
  /// Each cycle is repaired atomically, including all refunds and charges, so a
  /// refund cannot prematurely close the cycle before other late rows attach.
  Future<void> repairUnsettledStatements() async {
    final statements = await refs.cardStatements.get();
    if (statements.docs.isEmpty) return;
    final cashback = await cashbackTagIds();
    for (final doc in statements.docs) {
      final statement = CardStatement.fromMap(doc.id, doc.data());
      if (statement.acceptsLateTransactions) {
        await repairStatement(statement, cashbackTagIds: cashback);
      }
    }
  }

  Future<void> repairStatement(CardStatement statement,
      {required Set<String> cashbackTagIds}) async {
    final end = statement.periodEnd;
    final upper = DateTime(end.year, end.month, end.day + 1);
    final rows = await refs.transactions
        .where('date', isGreaterThanOrEqualTo: isoDate(statement.periodStart))
        .where('date', isLessThan: isoDate(upper))
        .get(const GetOptions(source: Source.server));
    final candidates = rows.docs.where((doc) {
      final txn = LedgerTransaction.fromMap(doc.id, doc.data());
      return txn.statementId == null &&
          belongsToStatement(statement, txn, cashbackTagIds: cashbackTagIds);
    }).toList();
    if (candidates.isEmpty) return;
    await _db.runTransaction((tx) async {
      final ref = refs.cardStatements.doc(statement.id);
      final saved = await tx.get(ref);
      if (!saved.exists) return;
      final current = CardStatement.fromMap(saved.id, saved.data()!);
      if (!current.acceptsLateTransactions) return;
      final transactions = <LedgerTransaction>[];
      for (final candidate in candidates) {
        final snap = await tx.get(candidate.reference);
        if (snap.exists) {
          transactions.add(LedgerTransaction.fromMap(snap.id, snap.data()!));
        }
      }
      final changes = lateStatementEntries(current, transactions,
          cashbackTagIds: cashbackTagIds);
      if (changes.transactionsToLink.isEmpty) return;
      tx.update(ref, {
        'statementMinor': changes.statementMinor,
        'transactionIds': changes.transactionIds,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      for (final id in changes.transactionsToLink) {
        tx.update(refs.transactions.doc(id), {
          'statementId': current.id,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }
}
