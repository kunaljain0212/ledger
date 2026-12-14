import 'models/card_statement.dart';
import 'models/ledger_transaction.dart';
import 'recurrence.dart';
import 'statements.dart';

/// Uses the saved cycle boundaries, even if the card's statement day changed.
bool belongsToStatement(CardStatement statement, LedgerTransaction txn,
    {Set<String> cashbackTagIds = const {}}) {
  final day = dateOnly(txn.date);
  return !txn.deleted &&
      txn.currency == statement.currency &&
      !day.isBefore(dateOnly(statement.periodStart)) &&
      !day.isAfter(dateOnly(statement.periodEnd)) &&
      statementChargeDelta(txn, statement.cardAccountId,
              cashbackTagIds: cashbackTagIds) != 0;
}

class StatementLateEntries {
  const StatementLateEntries(
    this.statementMinor,
    this.transactionIds,
    this.transactionsToLink,
  );

  final int statementMinor;
  final List<String> transactionIds;
  final List<String> transactionsToLink;
}

/// Adds only unassigned entries. Existing membership prevents double charging
/// even when an old statement's transaction link was not written successfully.
StatementLateEntries lateStatementEntries(
  CardStatement statement,
  Iterable<LedgerTransaction> transactions, {
  Set<String> cashbackTagIds = const {},
}) {
  final ids = statement.transactionIds.toSet();
  final links = <String>[];
  var amount = statement.statementMinor;
  if (statement.acceptsLateTransactions) {
    for (final txn in transactions) {
      if (txn.statementId != null ||
          !belongsToStatement(statement, txn, cashbackTagIds: cashbackTagIds)) {
        continue;
      }
      if (ids.add(txn.id)) {
        amount += statementChargeDelta(txn, statement.cardAccountId,
            cashbackTagIds: cashbackTagIds);
      }
      links.add(txn.id);
    }
  }
  return StatementLateEntries(amount, ids.toList(), links);
}
