import '../domain/models/account.dart';
import '../domain/models/card_statement.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/statements.dart';

/// I/O boundary for the statement catch-up run, so the orchestration can be
/// unit-tested against a fake. The Firestore implementation freezes each cycle
/// atomically (see `data/firestore/statement_catchup_gateway.dart`).
abstract interface class StatementCatchupGateway {
  /// Whether a statement doc with [id] already exists (idempotency guard).
  Future<bool> statementExists(String id);

  /// Creates [planned] once and tags its transactions; unsettled cycles can
  /// subsequently accept late entries through statement reconciliation.
  Future<void> createStatement(PlannedStatement planned);
}

/// Summary of a statement catch-up run.
class StatementCatchupReport {
  const StatementCatchupReport({this.created = 0, this.cards = 0});
  final int created;
  final int cards;

  static const empty = StatementCatchupReport();

  @override
  String toString() =>
      'StatementCatchupReport(created=$created, cards=$cards)';
}

/// Freezes every credit-card billing cycle that has closed since the card's last
/// statement, in order, idempotently.
///
/// **Single-device path.** Runs client-side on app open in place of the
/// `generateStatements` Cloud Function (Blaze-only; the project stays on Spark).
/// The deterministic statement id (`<cardId>_<periodStartISO>`, see
/// [plannedStatements]) is shared with the Cloud Function, so whichever runs
/// first wins and the other's existence check skips the duplicate.
class StatementCatchupService {
  const StatementCatchupService(this.gateway);
  final StatementCatchupGateway gateway;

  /// [subAccounts] supplies each card's setup balance: a card added mid-cycle
  /// carries an opening outstanding, which is folded into that card's first
  /// statement (see [plannedStatements]). Pass every sub-account; only the
  /// cards' own are read.
  Future<StatementCatchupReport> run({
    required List<Account> cards,
    required List<CardStatement> allStatements,
    required List<LedgerTransaction> allTransactions,
    required DateTime today,
    List<SubAccount> subAccounts = const [],
    Set<String> cashbackTagIds = const {},
  }) async {
    var created = 0;
    var cardCount = 0;
    for (final card in cards) {
      final statementDay = card.card?.statementDay;
      if (statementDay == null) continue;
      cardCount++;

      final existing =
          allStatements.where((s) => s.cardAccountId == card.id).toList();
      final cardTxns = allTransactions
          .where((t) =>
              !t.deleted &&
              (t.source?.accountId == card.id ||
                  t.destination?.accountId == card.id))
          .toList();

      // A card's balance is carried negative (a liability), so the charge it
      // opened with is the negated sum of its sub-accounts' opening balances.
      var openingCharge = 0;
      for (final s in subAccounts) {
        if (s.accountId == card.id) openingCharge -= s.openingBalanceMinor;
      }

      final planned = plannedStatements(
        cardAccountId: card.id,
        statementDay: statementDay,
        dueDay: card.card?.dueDay,
        existing: existing,
        cardTxns: cardTxns,
        today: today,
        openingChargeMinor: openingCharge,
        currency: card.currency,
        cashbackTagIds: cashbackTagIds,
      );

      for (final p in planned) {
        try {
          if (await gateway.statementExists(p.id)) continue;
          await gateway.createStatement(p);
          created++;
        } catch (_) {
          // One bad cycle must not abort the whole run.
        }
      }
    }
    return StatementCatchupReport(created: created, cards: cardCount);
  }
}
