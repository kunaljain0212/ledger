import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/firestore/transaction_writer.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/recurrence.dart';

AccountRef _ref(String a, String s) => AccountRef(accountId: a, subAccountId: s);

LedgerTransaction _txn(TransactionKind kind,
        {AccountRef? src, AccountRef? dst, int amount = 10000}) =>
    LedgerTransaction(
      id: 'x',
      kind: kind,
      title: 't',
      amountMinor: amount,
      date: DateTime(2026, 7, 1),
      source: src,
      destination: dst,
    );

void main() {
  group('balance deltas (financial invariants)', () {
    test('expense debits the source only', () {
      final d = TransactionWriter.balanceDeltas(
          _txn(TransactionKind.expense, src: _ref('hdfc', 'sav')));
      expect(d, {_ref('hdfc', 'sav'): -10000});
    });

    test('income credits the destination only', () {
      final d = TransactionWriter.balanceDeltas(
          _txn(TransactionKind.income, dst: _ref('hdfc', 'sal')));
      expect(d, {_ref('hdfc', 'sal'): 10000});
    });

    test('transfer debits source and credits destination (nets to zero)', () {
      final d = TransactionWriter.balanceDeltas(_txn(TransactionKind.transfer,
          src: _ref('hdfc', 'sav'), dst: _ref('hdfc', 'fd')));
      expect(d[_ref('hdfc', 'sav')], -10000);
      expect(d[_ref('hdfc', 'fd')], 10000);
      expect(d.values.reduce((a, b) => a + b), 0);
    });

    test('refund credits destination (reduces card outstanding)', () {
      final d = TransactionWriter.balanceDeltas(
          _txn(TransactionKind.refund, dst: _ref('card', 'bal')));
      expect(d, {_ref('card', 'bal'): 10000});
    });
  });

  group('update net deltas (edit re-diff)', () {
    test('same accounts, amount raised → net is the difference on the source', () {
      final prev = _txn(TransactionKind.expense, src: _ref('hdfc', 'sav'), amount: 10000);
      final next = _txn(TransactionKind.expense, src: _ref('hdfc', 'sav'), amount: 15000);
      final net = TransactionWriter.updateNetDeltas(prev, next);
      // Old debited −10000; new debits −15000; net change = −5000.
      expect(net[_ref('hdfc', 'sav')], -5000);
    });

    test('source account changed → old reversed, new applied', () {
      final prev = _txn(TransactionKind.expense, src: _ref('hdfc', 'sav'), amount: 10000);
      final next = _txn(TransactionKind.expense, src: _ref('icici', 'sav'), amount: 10000);
      final net = TransactionWriter.updateNetDeltas(prev, next);
      expect(net[_ref('hdfc', 'sav')], 10000); // reversed the old debit
      expect(net[_ref('icici', 'sav')], -10000); // applied the new debit
    });

    test('kind changed expense→income on the same account nets +2×', () {
      final prev = _txn(TransactionKind.expense, src: _ref('hdfc', 'sav'), amount: 10000);
      final next = _txn(TransactionKind.income, dst: _ref('hdfc', 'sav'), amount: 10000);
      final net = TransactionWriter.updateNetDeltas(prev, next);
      // Reverse −10000 (→ +10000) then credit +10000 = +20000.
      expect(net[_ref('hdfc', 'sav')], 20000);
    });

    test('identical transaction nets to zero everywhere', () {
      final t = _txn(TransactionKind.transfer,
          src: _ref('hdfc', 'sav'), dst: _ref('hdfc', 'fd'), amount: 5000);
      final net = TransactionWriter.updateNetDeltas(t, t);
      expect(net.values.every((v) => v == 0), isTrue);
    });
  });

  group('NetWorthSummary (analytics rules)', () {
    final repo = InMemoryLedgerRepository(LedgerData.sample());
    final s = NetWorthSummary.from(repo, month: DateTime(2026, 7));

    test('net worth = assets − card outstanding = ₹8,09,500', () {
      expect(s.netWorth.minorUnits, 80950000);
    });

    test('assets exclude credit-card available credit', () {
      expect(s.assets.minorUnits, 92515000); // 9,25,150
      expect(s.liabilities.minorUnits, 11565000); // 1,15,650 card debt
    });

    test('July income counts only income entries (salary ₹1,20,000)', () {
      expect(s.monthIncome.minorUnits, 12000000);
    });

    test('spending excludes transfers/adjustments; refund nets down', () {
      // Expenses: 2460+318+1870+640+32000 = 37288; refund −1299 = 36* ...
      // transfers (18500, 25000) and adjustment (320) excluded.
      const expenses = 2460 + 318 + 1870 + 640 + 32000;
      const refund = 1299;
      expect(s.monthSpending.minorUnits, (expenses - refund) * 100);
    });

    test('a wider range sums income/spending across every month in it', () {
      // The sample ledger is all July, so a 3-month window ending in July must
      // reproduce the single-month July totals exactly.
      final range = NetWorthSummary.from(repo,
          month: DateTime(2026, 7), startMonth: DateTime(2026, 5));
      expect(range.monthIncome.minorUnits, s.monthIncome.minorUnits);
      expect(range.monthSpending.minorUnits, s.monthSpending.minorUnits);
      // A window entirely before the data is empty.
      final empty = NetWorthSummary.from(repo,
          month: DateTime(2026, 4), startMonth: DateTime(2026, 1));
      expect(empty.monthIncome.minorUnits, 0);
      expect(empty.monthSpending.minorUnits, 0);
    });
  });

  group('net-worth signs & card utilisation', () {
    LedgerData data({required int cardBalanceMinor, bool archiveBankSub = false}) =>
        LedgerData(
          accounts: const [
            Account(id: 'bank', name: 'Bank', type: AccountType.bank),
            Account(
              id: 'card',
              name: 'Card',
              type: AccountType.creditCard,
              card: CreditCardInfo(limitMinor: 10000000),
            ),
          ],
          subAccounts: [
            SubAccount(
              id: 'sav',
              accountId: 'bank',
              name: 'Savings',
              currentBalanceMinor: 5000000,
              archived: archiveBankSub,
            ),
            SubAccount(
              id: 'cardSub',
              accountId: 'card',
              name: 'Card',
              currentBalanceMinor: cardBalanceMinor,
            ),
          ],
          tags: const [],
          transactions: const [],
        );

    test('card debt (negative balance) is a positive liability', () {
      final repo = InMemoryLedgerRepository(data(cardBalanceMinor: -200000));
      final s = NetWorthSummary.from(repo, month: DateTime(2026, 7));
      expect(s.liabilities.minorUnits, 200000);
      expect(s.netWorth.minorUnits, 5000000 - 200000);
    });

    test('a card in credit ADDS to net worth (never abs()ed into debt)', () {
      final repo = InMemoryLedgerRepository(data(cardBalanceMinor: 150000));
      final s = NetWorthSummary.from(repo, month: DateTime(2026, 7));
      expect(s.liabilities.minorUnits, -150000); // negative liability
      expect(s.netWorth.minorUnits, 5000000 + 150000);
    });

    test('utilisation counts real debt against the limit', () {
      final repo = InMemoryLedgerRepository(data(cardBalanceMinor: -2500000));
      final stats = Statistics.from(repo, month: DateTime(2026, 7));
      expect(stats.cardUtilPct, 25);
    });

    test('utilisation clamps at 0 for a card in credit (never inflates)', () {
      final repo = InMemoryLedgerRepository(data(cardBalanceMinor: 2500000));
      final stats = Statistics.from(repo, month: DateTime(2026, 7));
      expect(stats.cardUtilPct, 0);
    });

    test('archived sub-account balances still count in account totals', () {
      final repo = InMemoryLedgerRepository(
          data(cardBalanceMinor: 0, archiveBankSub: true));
      expect(repo.accountBalance('bank').minorUnits, 5000000);
      final s = NetWorthSummary.from(repo, month: DateTime(2026, 7));
      expect(s.assets.minorUnits, 5000000);
    });
  });

  group('accountBalanceAsOf (historical reconstruction)', () {
    LedgerTransaction dated(TransactionKind k, DateTime d,
            {AccountRef? src, AccountRef? dst, int amount = 0}) =>
        LedgerTransaction(
            id: '${k.name}_${d.millisecondsSinceEpoch}',
            kind: k,
            title: 't',
            amountMinor: amount,
            date: d,
            source: src,
            destination: dst);

    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [Account(id: 'bank', name: 'Bank', type: AccountType.bank)],
      subAccounts: const [
        SubAccount(id: 'sav', accountId: 'bank', name: 'Savings', currentBalanceMinor: 5000000),
      ],
      tags: const [],
      transactions: [
        dated(TransactionKind.income, DateTime(2026, 8, 3),
            dst: _ref('bank', 'sav'), amount: 100000),
        dated(TransactionKind.expense, DateTime(2026, 8, 10),
            src: _ref('bank', 'sav'), amount: 30000),
        // A downward balance correction (source-only adjustment) in August.
        dated(TransactionKind.adjustment, DateTime(2026, 8, 20),
            src: _ref('bank', 'sav'), amount: 50000),
      ],
    ));

    test('walks August movements back out of the July-end balance', () {
      // Current 5,000,000; August net = +100,000 − 30,000 − 50,000 = +20,000.
      expect(repo.accountBalanceAsOf('bank', DateTime(2026, 7, 31)).minorUnits, 4980000);
    });

    test('an as-on date on/after the last movement equals the live balance', () {
      expect(repo.accountBalanceAsOf('bank', DateTime(2026, 8, 31)).minorUnits, 5000000);
      expect(repo.accountBalanceAsOf('bank', DateTime(2026, 8, 20)).minorUnits, 5000000);
    });
  });

  group('currentMonth derivation', () {
    test('is the first day of the recurrence-today month', () {
      final today = recurrenceToday();
      expect(currentMonth, DateTime(today.year, today.month));
      expect(currentMonth.day, 1);
    });
  });

  group('StatsPeriod.range', () {
    final anchor = DateTime(2026, 7);
    test('this month is a single-month window', () {
      expect(StatsPeriod.thisMonth.range(anchor), (anchor, anchor));
    });
    test('last month steps back one month, inclusive', () {
      expect(StatsPeriod.lastMonth.range(anchor),
          (DateTime(2026, 6), DateTime(2026, 6)));
    });
    test('6 months spans the trailing half-year up to the anchor', () {
      expect(StatsPeriod.sixMonths.range(anchor),
          (DateTime(2026, 2), anchor));
    });
    test('this year starts in January of the anchor year', () {
      expect(StatsPeriod.thisYear.range(anchor), (DateTime(2026, 1), anchor));
    });
  });

  group('transaction ordering (day desc, createdAt desc within a day)', () {
    LedgerTransaction t(String id, DateTime date, {DateTime? createdAt}) =>
        LedgerTransaction(
          id: id,
          kind: TransactionKind.expense,
          title: id,
          amountMinor: 100,
          date: date,
          createdAt: createdAt,
        );

    test('newer day comes first regardless of createdAt', () {
      final repo = InMemoryLedgerRepository(LedgerData(
        accounts: const [],
        subAccounts: const [],
        tags: const [],
        transactions: [
          t('old', DateTime(2026, 8, 1), createdAt: DateTime(2026, 8, 1, 23)),
          t('new', DateTime(2026, 8, 2), createdAt: DateTime(2026, 8, 2, 1)),
        ],
      ));
      expect(repo.transactions.map((x) => x.id).toList(), ['new', 'old']);
    });

    test('within a day, later createdAt wins even when date is midnight', () {
      final midnight = DateTime(2026, 8, 3);
      final repo = InMemoryLedgerRepository(LedgerData(
        accounts: const [],
        subAccounts: const [],
        tags: const [],
        transactions: [
          t('first', midnight, createdAt: DateTime(2026, 8, 3, 9)),
          t('third', midnight, createdAt: DateTime(2026, 8, 3, 17)),
          t('second', midnight, createdAt: DateTime(2026, 8, 3, 12)),
        ],
      ));
      expect(repo.transactions.map((x) => x.id).toList(),
          ['third', 'second', 'first']);
    });
  });
}
