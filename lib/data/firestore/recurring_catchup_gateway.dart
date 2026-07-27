import '../../domain/models/ledger_transaction.dart';
import '../recurring_catchup.dart';
import 'firestore_refs.dart';
import 'rule_tag_writers.dart';
import 'transaction_writer.dart';

/// Firestore implementation of [RecurringCatchupGateway]. Balance effects go
/// through the atomic [TransactionWriter]; the watermark through
/// [RecurringWriter].
class FirestoreCatchupGateway implements RecurringCatchupGateway {
  FirestoreCatchupGateway(this.refs, this.transactions, this.rules);
  final FirestoreRefs refs;
  final TransactionWriter transactions;
  final RecurringWriter rules;

  @override
  Future<bool> transactionExists(String id) async {
    // Authoritative check against the specific doc — sees soft-deleted
    // tombstones and history outside the in-memory recent-window, which the
    // streamed snapshot does not.
    final snap = await refs.transactions.doc(id).get();
    return snap.exists;
  }

  @override
  Future<void> createTransaction(LedgerTransaction txn) =>
      transactions.create(txn);

  @override
  Future<void> markRuleGenerated(
    String ruleId, {
    required DateTime lastGeneratedAt,
    required DateTime nextOccurrence,
  }) =>
      rules.markGenerated(
        ruleId,
        lastGeneratedAt: lastGeneratedAt,
        nextOccurrence: nextOccurrence,
      );
}
