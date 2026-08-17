import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/card_statement.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/statements.dart';

AccountRef _card(String cardId) =>
    AccountRef(accountId: cardId, subAccountId: '${cardId}_bal', label: cardId);
AccountRef _asset() =>
    const AccountRef(accountId: 'hdfc', subAccountId: 'hdfc_sav', label: 'HDFC');

LedgerTransaction _txn({
  required String id,
  required TransactionKind kind,
  required int rupees,
  required DateTime date,
  AccountRef? source,
  AccountRef? destination,
  String? statementId,
}) =>
    LedgerTransaction(
      id: id,
      kind: kind,
      title: id,
      amountMinor: rupees * 100,
      date: date,
      source: source,
      destination: destination,
      statementId: statementId,
    );

CardStatement _stmt({
  required String id,
  required DateTime periodStart,
  required DateTime periodEnd,
  int statementMinor = 100000,
  int paidMinor = 0,
  bool markedPaid = false,
}) =>
    CardStatement(
      id: id,
      cardAccountId: 'card',
      periodStart: periodStart,
      periodEnd: periodEnd,
      statementMinor: statementMinor,
      paidMinor: paidMinor,
      markedPaid: markedPaid,
    );

void main() {
  group('statementChargeDelta', () {
    test('purchase on card is a positive charge', () {
      final t = _txn(
          id: 'a', kind: TransactionKind.expense, rupees: 500,
          date: DateTime(2026, 7, 1), source: _card('card'));
      expect(statementChargeDelta(t, 'card'), 50000);
    });

    test('refund to card reduces the charge', () {
      final t = _txn(
          id: 'a', kind: TransactionKind.refund, rupees: 200,
          date: DateTime(2026, 7, 1), destination: _card('card'));
      expect(statementChargeDelta(t, 'card'), -20000);
    });

    test('bill payment (transfer into card) is not a charge', () {
      final t = _txn(
          id: 'a', kind: TransactionKind.transfer, rupees: 1000,
          date: DateTime(2026, 7, 1), source: _asset(), destination: _card('card'));
      expect(statementChargeDelta(t, 'card'), 0);
    });

    test('expense on a different account is not this card\'s charge', () {
      final t = _txn(
          id: 'a', kind: TransactionKind.expense, rupees: 500,
          date: DateTime(2026, 7, 1), source: _asset());
      expect(statementChargeDelta(t, 'card'), 0);
    });
  });

  group('firstStatementDateAfter', () {
    test('advances to the next day-18 anchor', () {
      expect(firstStatementDateAfter(DateTime(2026, 7, 10), 18),
          DateTime(2026, 7, 18));
      expect(firstStatementDateAfter(DateTime(2026, 7, 18), 18),
          DateTime(2026, 8, 18));
    });

    test('clamps day 31 to the last valid day of short months', () {
      expect(firstStatementDateAfter(DateTime(2026, 2, 1), 31),
          DateTime(2026, 2, 28));
    });
  });

  group('plannedStatements', () {
    test('no statementDay-less card generates nothing (guarded by caller)', () {
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 0,
        existing: const [], cardTxns: const [], today: DateTime(2026, 7, 20),
      );
      expect(out, isEmpty);
    });

    test('generates the closed cycle after the last statement, once', () {
      final existing = [
        _stmt(
            id: 'card_2026-05-18',
            periodStart: DateTime(2026, 5, 18),
            periodEnd: DateTime(2026, 6, 17)),
      ];
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 6, 20), source: _card('card')),
        _txn(id: 'r1', kind: TransactionKind.refund, rupees: 100,
            date: DateTime(2026, 6, 25), destination: _card('card')),
        // A payment in the cycle must not inflate the frozen amount.
        _txn(id: 'pay', kind: TransactionKind.transfer, rupees: 1000,
            date: DateTime(2026, 6, 22), source: _asset(), destination: _card('card')),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18, dueDay: 5,
        existing: existing, cardTxns: txns, today: DateTime(2026, 7, 20),
      );
      expect(out.length, 1);
      final s = out.single;
      expect(s.id, 'card_2026-06-18');
      expect(s.periodStart, DateTime(2026, 6, 18));
      expect(s.periodEnd, DateTime(2026, 7, 17));
      expect(s.statementMinor, 30000 - 10000); // purchase − refund, no payment
      expect(s.includedTxnIds, ['p1', 'r1']);
      expect(s.dueDate, DateTime(2026, 8, 5)); // dueDay of the next month
    });

    test('is idempotent — a matching existing id is not regenerated', () {
      final existing = [
        _stmt(
            id: 'card_2026-06-18',
            periodStart: DateTime(2026, 6, 18),
            periodEnd: DateTime(2026, 7, 17)),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18,
        existing: existing, cardTxns: const [], today: DateTime(2026, 7, 20),
      );
      expect(out, isEmpty);
    });

    test('a cycle that has not closed yet is not generated', () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 7, 20), source: _card('card')),
      ];
      // today is before the 18 Aug statement date → nothing closes.
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18,
        existing: const [], cardTxns: txns, today: DateTime(2026, 8, 10),
      );
      expect(out, isEmpty);
    });

    test('excludes transactions already frozen into a statement', () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 6, 20), source: _card('card'), statementId: 'old'),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18,
        existing: const [], cardTxns: txns, today: DateTime(2026, 7, 20),
      );
      // The only txn is already frozen → the cycle still generates but empty.
      expect(out.length, 1);
      expect(out.single.statementMinor, 0);
      expect(out.single.includedTxnIds, isEmpty);
    });

    test('a card set up mid-cycle bills its opening balance once', () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 6, 20), source: _card('card')),
        _txn(id: 'p2', kind: TransactionKind.expense, rupees: 500,
            date: DateTime(2026, 7, 20), source: _card('card')),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18,
        existing: const [], cardTxns: txns, today: DateTime(2026, 8, 20),
        openingChargeMinor: 1000000, // ₹10,000 already outstanding at setup
      );
      expect(out.length, 2);
      // First cycle: setup balance + its charges; later cycles txns only.
      expect(out.first.openingMinor, 1000000);
      expect(out.first.statementMinor, 1000000 + 30000);
      expect(out.last.openingMinor, 0);
      expect(out.last.statementMinor, 50000);
      // Nothing is left unbilled: every charge lands in exactly one statement.
      expect(out.fold<int>(0, (a, s) => a + s.statementMinor), 1000000 + 80000);
    });

    test('an opening balance is ignored once the card has a statement', () {
      final existing = [
        _stmt(
            id: 'card_2026-05-18',
            periodStart: DateTime(2026, 5, 18),
            periodEnd: DateTime(2026, 6, 17)),
      ];
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 6, 20), source: _card('card')),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 18,
        existing: existing, cardTxns: txns, today: DateTime(2026, 7, 20),
        openingChargeMinor: 1000000,
      );
      expect(out.single.openingMinor, 0);
      expect(out.single.statementMinor, 30000);
    });

    test('every cycle of a 12th-cut / 22nd-due card is due 10 days after its cut',
        () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 7, 20), source: _card('card')),
        _txn(id: 'p2', kind: TransactionKind.expense, rupees: 400,
            date: DateTime(2026, 8, 20), source: _card('card')),
        _txn(id: 'p3', kind: TransactionKind.expense, rupees: 500,
            date: DateTime(2026, 9, 20), source: _card('card')),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 12, dueDay: 22,
        existing: const [], cardTxns: txns, today: DateTime(2026, 10, 15),
      );
      expect(out.length, 3);
      // Cut 12 Aug / 12 Sep / 12 Oct — each due the 22nd of the same month.
      expect(out[0].periodStart, DateTime(2026, 7, 12));
      expect(out[0].periodEnd, DateTime(2026, 8, 11));
      expect(out[0].dueDate, DateTime(2026, 8, 22));
      expect(out[1].periodStart, DateTime(2026, 8, 12));
      expect(out[1].periodEnd, DateTime(2026, 9, 11));
      expect(out[1].dueDate, DateTime(2026, 9, 22));
      expect(out[2].periodStart, DateTime(2026, 9, 12));
      expect(out[2].periodEnd, DateTime(2026, 10, 11));
      expect(out[2].dueDate, DateTime(2026, 10, 22));
      // Every due date lands 10 days after its own cut, never a month later.
      for (final s in out) {
        expect(s.dueDate!.difference(s.statementDate).inDays, 10);
      }
    });

    test('a dueDay before the statement day rolls to the next month', () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 7, 20), source: _card('card')),
      ];
      // statementDay 12 + dueDay 5 can only mean 5 Sep for a 12 Aug cut.
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 12, dueDay: 5,
        existing: const [], cardTxns: txns, today: DateTime(2026, 8, 13),
      );
      expect(out.single.dueDate, DateTime(2026, 9, 5));
    });

    test('a dueDay after the statement day is due the same month', () {
      final txns = [
        _txn(id: 'p1', kind: TransactionKind.expense, rupees: 300,
            date: DateTime(2026, 7, 20), source: _card('card')),
      ];
      final out = plannedStatements(
        cardAccountId: 'card', statementDay: 12, dueDay: 22,
        existing: const [], cardTxns: txns, today: DateTime(2026, 8, 13),
      );
      expect(out.single.periodEnd, DateTime(2026, 8, 11));
      expect(out.single.dueDate, DateTime(2026, 8, 22));
    });
  });

  group('splitPaymentOldestFirst', () {
    test('fills oldest first, capped at each remaining', () {
      final stmts = [
        _stmt(id: 'a', periodStart: DateTime(2026, 5), periodEnd: DateTime(2026, 6),
            statementMinor: 30000, paidMinor: 0),
        _stmt(id: 'b', periodStart: DateTime(2026, 6), periodEnd: DateTime(2026, 7),
            statementMinor: 50000, paidMinor: 0),
      ];
      final allocs = splitPaymentOldestFirst(stmts, 40000);
      expect(allocs.map((a) => (a.statementId, a.amountMinor)).toList(),
          [('a', 30000), ('b', 10000)]);
    });

    test('overpayment lands on the last statement as credit', () {
      final stmts = [
        _stmt(id: 'a', periodStart: DateTime(2026, 5), periodEnd: DateTime(2026, 6),
            statementMinor: 30000, paidMinor: 0),
      ];
      final allocs = splitPaymentOldestFirst(stmts, 50000);
      expect(allocs.single.statementId, 'a');
      expect(allocs.single.amountMinor, 50000); // exceeds owed → advance credit
    });

    test('non-positive amount or no statements yields nothing', () {
      expect(splitPaymentOldestFirst(const [], 1000), isEmpty);
      final stmts = [
        _stmt(id: 'a', periodStart: DateTime(2026, 5), periodEnd: DateTime(2026, 6)),
      ];
      expect(splitPaymentOldestFirst(stmts, 0), isEmpty);
    });
  });
}
