import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import '../recurring_catchup.dart';
import 'firestore_refs.dart';
import 'rule_tag_writers.dart';
import 'shared_writer.dart';
import 'transaction_writer.dart';

/// Firestore implementation of [RecurringCatchupGateway]. Balance effects go
/// through the atomic [TransactionWriter]; the watermark through
/// [RecurringWriter]; shared occurrences through [SharedWriter].
class FirestoreCatchupGateway implements RecurringCatchupGateway {
  FirestoreCatchupGateway(this.refs, this.transactions, this.rules, this.shared);
  final FirestoreRefs refs;
  final TransactionWriter transactions;
  final RecurringWriter rules;

  /// Null when the user can't use Friends (anonymous/unlinked). A shared rule
  /// then throws in [createSharedOccurrence] and the catch-up flags it as error.
  final SharedWriter? shared;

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
  Future<void> createSharedOccurrence(
    RecurringRule rule,
    String sharedExpenseId,
    DateTime date,
  ) async {
    final sw = shared;
    if (sw == null) {
      throw StateError('Shared expenses need a signed-in Friends account.');
    }
    final method = rule.splitMethod ?? SplitMethod.equal;
    final result = computeShares(
      totalMinor: rule.amountMinor,
      method: method,
      participants: rule.splitParticipants,
      payerId: sw.me.uid,
    );
    final shares = [
      for (final e in result.shares.entries)
        ParticipantShare(
          uid: e.key,
          amountMinor: e.value,
          weight: rule.splitParticipants
              .firstWhere((p) => p.uid == e.key,
                  orElse: () => SplitParticipant(e.key))
              .weight,
        ),
    ];
    // A connection id is the two member uids sorted + joined by "_" (Firebase
    // uids never contain "_"), so the members reconstruct without a doc read.
    // createSharedExpense only reads `.id` and `.memberUids`.
    // ponytail: rebuilds a minimal Connection; fetch the real doc if profiles
    // are ever needed on the write path.
    final conn = Connection(
      id: rule.connectionId!,
      memberUids: rule.connectionId!.split('_'),
      profiles: const {},
      state: ConnectionState.active,
    );
    await sw.createSharedExpense(
      id: sharedExpenseId,
      connection: conn,
      title: rule.title,
      currency: rule.currency,
      totalMinor: rule.amountMinor,
      date: date,
      method: method,
      shares: shares,
      payerAccount: rule.source!,
      tagId: rule.tagId,
      recurringRuleId: rule.id,
    );
  }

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
