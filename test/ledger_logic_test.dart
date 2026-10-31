import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/firestore/transaction_writer.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/recurring_rule.dart';
import 'package:ledger/domain/models/tag.dart';
import 'package:ledger/domain/recurrence.dart';
import 'package:ledger/domain/shared/split_math.dart';
import 'package:ledger/domain/txn_filters.dart';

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

/// The whole calendar month — what `Statistics.from(month:)` used to mean before
/// the window became a day range.
DateTimeRange monthRange(int year, int month, [int? throughMonth]) =>
    DateTimeRange(
        start: DateTime(year, month),
        end: DateTime(year, (throughMonth ?? month) + 1, 0));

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
      final stats = Statistics.from(repo, range: monthRange(2026, 7));
      expect(stats.cardUtilPct, 25);
    });

    test('utilisation clamps at 0 for a card in credit (never inflates)', () {
      final repo = InMemoryLedgerRepository(data(cardBalanceMinor: 2500000));
      final stats = Statistics.from(repo, range: monthRange(2026, 7));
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

    test('net-worth sparkline ignores income booked after today', () {
      // Live balance 5,000,000 already includes a 400,000 salary dated tomorrow.
      final r = InMemoryLedgerRepository(LedgerData(
        accounts: [Account(id: 'bank', name: 'Bank', type: AccountType.bank)],
        subAccounts: [
          SubAccount(id: 'sav', accountId: 'bank', name: 'Savings', currentBalanceMinor: 5000000),
        ],
        tags: const [],
        transactions: [
          dated(TransactionKind.expense, DateTime(2026, 10, 5),
              src: _ref('bank', 'sav'), amount: 100000),
          dated(TransactionKind.income, DateTime(2026, 11, 1),
              dst: _ref('bank', 'sav'), amount: 400000),
        ],
      ));
      final s = Statistics.from(r,
          range: monthRange(2026, 10), now: DateTime.utc(2026, 10, 31, 6));
      expect(s.summary.netWorth.minorUnits, 5000000); // headline: live balance
      expect(s.netWorthSeries.last, 4600000); // as of 31 Oct
      expect(s.netWorthSeries[4], 4700000); // end of Sep, before the expense
    });
  });

  group('currentMonth derivation', () {
    test('is the first day of the recurrence-today month', () {
      final today = recurrenceToday();
      expect(currentMonth, DateTime(today.year, today.month));
      expect(currentMonth.day, 1);
    });
  });

  group('RangePreset', () {
    final now = DateTime(2026, 7, 15);
    test('this month runs from the 1st to today, not to month end', () {
      final r = RangePreset.thisMonth.range(now);
      expect(r.start, DateTime(2026, 7));
      expect(r.end, DateTime(2026, 7, 15));
    });
    test('last month is the whole previous calendar month', () {
      final r = RangePreset.lastMonth.range(now);
      expect(r.start, DateTime(2026, 6));
      expect(r.end, DateTime(2026, 6, 30));
    });
    test('6 months spans the trailing half-year up to today', () {
      expect(RangePreset.sixMonths.range(now).start, DateTime(2026, 2));
    });
    test('this year starts in January', () {
      expect(RangePreset.thisYear.range(now).start, DateTime(2026, 1));
    });
    test('recognises its own ranges, and nothing else', () {
      expect(RangePreset.of(RangePreset.last7.range(now), now),
          RangePreset.last7);
      expect(
          RangePreset.of(
              DateTimeRange(
                  start: DateTime(2026, 7, 15), end: DateTime(2026, 7, 28)),
              now),
          isNull);
    });
  });

  group('previousWindow', () {
    test('is the same number of days, ending the day before', () {
      // 15–28 Aug is 14 days, so it compares with 1–14 Aug.
      final prev = previousWindow(DateTimeRange(
          start: DateTime(2026, 8, 15), end: DateTime(2026, 8, 28)));
      expect(prev.start, DateTime(2026, 8));
      expect(prev.end, DateTime(2026, 8, 14));
    });
  });

  group('flowBuckets', () {
    test('one bar per day for a short window, gaps kept', () {
      final b = flowBuckets(
        DateTimeRange(start: DateTime(2026, 8, 1), end: DateTime(2026, 8, 3)),
        {DateTime(2026, 8, 2): (0, 5000)},
      );
      expect(b.map((m) => m.label).toList(), ['1', '2', '3']);
      expect(b.map((m) => m.spendingMinor).toList(), [0, 5000, 0]);
    });
    test('one bar per calendar month once the window passes a season', () {
      final b = flowBuckets(
        DateTimeRange(start: DateTime(2026, 1), end: DateTime(2026, 12, 31)),
        {DateTime(2026, 3, 4): (100, 200)},
      );
      expect(b.length, 12);
      expect(b[2].label, 'Mar');
      expect(b[2].spendingMinor, 200);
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

  group('spending by tag', () {
    // 8 tags: t1..t7 spend 700..100, t8 spends then refunds the same amount.
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [Account(id: 'bank', name: 'Bank', type: AccountType.bank)],
      subAccounts: const [
        SubAccount(id: 'sav', accountId: 'bank', name: 'Savings'),
      ],
      tags: [
        for (var i = 1; i <= 8; i++) Tag(id: 't$i', name: 'Tag $i'),
      ],
      transactions: [
        for (var i = 1; i <= 7; i++)
          LedgerTransaction(
              id: 'e$i',
              kind: TransactionKind.expense,
              title: 'e$i',
              amountMinor: (800 - i * 100) * 100,
              date: DateTime(2026, 7, 5),
              tagId: 't$i',
              source: _ref('bank', 'sav')),
        LedgerTransaction(
            id: 'e8',
            kind: TransactionKind.expense,
            title: 'e8',
            amountMinor: 50000,
            date: DateTime(2026, 7, 6),
            tagId: 't8',
            source: _ref('bank', 'sav')),
        LedgerTransaction(
            id: 'r8',
            kind: TransactionKind.refund,
            title: 'r8',
            amountMinor: 50000,
            date: DateTime(2026, 7, 7),
            tagId: 't8',
            destination: _ref('bank', 'sav')),
      ],
    ));
    final stats = Statistics.from(repo, range: monthRange(2026, 7));

    test('every spending tag is returned ranked, no Other bucket', () {
      expect(stats.tagSpends.map((t) => t.label).toList(),
          ['Tag 1', 'Tag 2', 'Tag 3', 'Tag 4', 'Tag 5', 'Tag 6', 'Tag 7']);
      expect(stats.tagSpends.map((t) => t.minor).toList(),
          [70000, 60000, 50000, 40000, 30000, 20000, 10000]);
      // The total is unchanged by un-bucketing: it is still the whole spend.
      expect(stats.spendTotalMinor, 280000);
      // Each row filters activity to exactly one tag.
      expect(stats.tagSpends.every((t) => t.tagIds.length == 1), isTrue);
    });

    test('a tag whose refunds cancel its spend is dropped', () {
      expect(stats.tagSpends.any((t) => t.label == 'Tag 8'), isFalse);
    });

    test('tags below the fold share the Other grey', () {
      final tail = stats.tagSpends.skip(Statistics.topTagCount);
      expect(tail.every((t) => t.colorArgb == Statistics.otherColorArgb), isTrue);
    });

    test('each tag carries its spend in the equally long window before', () {
      final repo = InMemoryLedgerRepository(LedgerData(
        accounts: const [],
        subAccounts: const [],
        tags: const [Tag(id: 'dine', name: 'Dining'), Tag(id: 'gym', name: 'Gym')],
        transactions: [
          // Dining: ₹100 in June, ₹150 in July → +50%.
          LedgerTransaction(
              id: 'jun',
              kind: TransactionKind.expense,
              title: 'jun',
              amountMinor: 10000,
              date: DateTime(2026, 6, 4),
              tagId: 'dine'),
          LedgerTransaction(
              id: 'jul',
              kind: TransactionKind.expense,
              title: 'jul',
              amountMinor: 15000,
              date: DateTime(2026, 7, 4),
              tagId: 'dine'),
          // Gym only exists in July → new, no previous spend.
          LedgerTransaction(
              id: 'gym',
              kind: TransactionKind.expense,
              title: 'gym',
              amountMinor: 5000,
              date: DateTime(2026, 7, 6),
              tagId: 'gym'),
        ],
      ));
      final july = Statistics.from(repo, range: monthRange(2026, 7));
      final dining = july.tagSpends.firstWhere((t) => t.label == 'Dining');
      expect(dining.minor, 15000);
      expect(dining.prevMinor, 10000);
      expect(july.tagSpends.firstWhere((t) => t.label == 'Gym').prevMinor, 0);

      // A 2-month window (Jun–Jul) compares against Apr–May, which is empty.
      final twoMonths = Statistics.from(repo, range: monthRange(2026, 6, 7));
      expect(twoMonths.tagSpends.firstWhere((t) => t.label == 'Dining').prevMinor, 0);
    });
  });

  group('upcoming committed spend', () {
    RecurringRule rule(
      String id, {
      int amount = 100000,
      DateTime? next,
      RecurringInterval interval = RecurringInterval.monthly,
      RecurringState state = RecurringState.enabled,
      TransactionKind kind = TransactionKind.expense,
      DateTime? endDate,
      List<SplitParticipant> split = const [],
    }) =>
        RecurringRule(
          id: id,
          kind: kind,
          title: id,
          amountMinor: amount,
          interval: interval,
          anchorDay: (next ?? DateTime(2026, 7, 25)).day,
          nextOccurrence: next ?? DateTime(2026, 7, 25),
          state: state,
          endDate: endDate,
          splitParticipants: split,
        );

    Statistics statsFor(List<RecurringRule> rules) => Statistics.from(
        InMemoryLedgerRepository(LedgerData(
          accounts: const [],
          subAccounts: const [],
          tags: const [],
          transactions: const [],
          recurringRules: rules,
        )),
        range: monthRange(2026, 7),
        now: DateTime(2026, 7, 10, 12));

    test('counts every occurrence due before the window ends', () {
      // Daily from 29 Jul → 29, 30, 31 (3 × ₹100) plus one monthly ₹1,000.
      final stats = statsFor([
        rule('rent'),
        rule('coffee',
            amount: 10000,
            interval: RecurringInterval.daily,
            next: DateTime(2026, 7, 29)),
      ]);
      expect(stats.upcoming.length, 4);
      expect(stats.upcomingTotalMinor, 100000 + 3 * 10000);
      // Soonest first.
      expect(stats.upcoming.first.date, DateTime(2026, 7, 25));
    });

    test('paused, ended, and non-expense rules are excluded', () {
      expect(
          statsFor([
            rule('paused', state: RecurringState.paused),
            rule('ended', state: RecurringState.ended),
            rule('moved', kind: TransactionKind.transfer),
            rule('salary', kind: TransactionKind.income),
          ]).upcoming,
          isEmpty);
    });

    test('an end date stops the walk', () {
      final stats = statsFor([
        rule('coffee',
            amount: 10000,
            interval: RecurringInterval.daily,
            next: DateTime(2026, 7, 29),
            endDate: DateTime(2026, 7, 30)),
      ]);
      expect(stats.upcoming.length, 2);
    });

    test('a split rule counts only this user\'s share', () {
      final stats = statsFor([
        rule('rent',
            split: const [SplitParticipant('me'), SplitParticipant('flatmate')]),
      ]);
      expect(stats.upcomingTotalMinor, 50000);
    });

    test('a window that already closed has nothing still to come', () {
      final stats = Statistics.from(
          InMemoryLedgerRepository(LedgerData(
            accounts: const [],
            subAccounts: const [],
            tags: const [],
            transactions: const [],
            recurringRules: [rule('rent')],
          )),
          range: monthRange(2026, 6),
          now: DateTime(2026, 7, 10, 12));
      expect(stats.upcoming, isEmpty);
    });
  });
}
