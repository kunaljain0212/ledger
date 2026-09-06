import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/firebase_providers.dart';
import 'package:ledger/data/firestore/transaction_search.dart';
import 'package:ledger/data/insights.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/tag.dart';
import 'package:ledger/domain/txn_filters.dart';
import 'package:ledger/features/statistics/statistics_screen.dart';
import 'package:ledger/features/transactions/transactions_screen.dart';
import 'package:ledger/widgets/async.dart';

AccountRef _on(String account) =>
    AccountRef(accountId: account, subAccountId: '${account}_main', label: account);

LedgerTransaction _spend(String id, int rupees, DateTime date,
        {String account = 'axis', String tag = 'dine'}) =>
    LedgerTransaction(
      id: id,
      kind: TransactionKind.expense,
      title: id,
      amountMinor: rupees * 100,
      date: date,
      tagId: tag,
      source: _on(account),
    );

/// Two cards, two tags, spend spread across the month — enough for a window
/// filter to have something to exclude.
LedgerRepository _repo() => InMemoryLedgerRepository(LedgerData(
      accounts: const [
        Account(id: 'axis', name: 'Axis Credit Card', type: AccountType.creditCard),
        Account(id: 'hdfc', name: 'HDFC Bank', type: AccountType.bank),
      ],
      subAccounts: const [
        SubAccount(id: 'axis_main', accountId: 'axis', name: 'Card'),
        SubAccount(id: 'hdfc_main', accountId: 'hdfc', name: 'Savings'),
      ],
      tags: const [
        Tag(id: 'dine', name: 'Dining'),
        Tag(id: 'fuel', name: 'Fuel'),
      ],
      transactions: [
        // Before the 15th — outside the window under test.
        _spend('early-axis', 1000, DateTime(2026, 8, 3)),
        // Inside, on the Axis card.
        _spend('axis-dine', 400, DateTime(2026, 8, 16)),
        _spend('axis-fuel', 250, DateTime(2026, 8, 20), tag: 'fuel'),
        // Inside, but on another account.
        _spend('hdfc-dine', 9000, DateTime(2026, 8, 22), account: 'hdfc'),
      ],
    ));

/// A search service that never answers — stands in for the gap between a filter
/// change and the callable's reply.
class _NeverAnswers implements TransactionSearchApi {
  @override
  Future<TxnPage> page(TxnCriteria criteria, {String? cursor, int limit = 50}) =>
      Completer<TxnPage>().future;
}

/// Pins the window so the assertions don't move with the calendar.
class _PinnedFilter extends InsightsFilterNotifier {
  _PinnedFilter(this.filter);
  final TxnFilters filter;

  @override
  TxnFilters build() => filter;
}

Future<void> _pumpInsights(WidgetTester tester, TxnFilters filter,
    {LedgerRepository? repo}) async {
  tester.view.physicalSize = const Size(430, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      ledgerRepositoryProvider.overrideWithValue(repo ?? _repo()),
      insightsFilterProvider.overrideWith(() => _PinnedFilter(filter)),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: const Scaffold(body: StatisticsScreen()),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  final midMonth = DateTimeRange(
      start: DateTime(2026, 8, 15), end: DateTime(2026, 8, 28));

  testWidgets('Insights answers a mid-month, single-account question',
      (tester) async {
    await _pumpInsights(
        tester, TxnFilters(range: midMonth, accountId: 'axis'));

    // ₹400 + ₹250 on the card inside the window; the ₹1,000 before the 15th and
    // the ₹9,000 on the other account are both out.
    expect(find.text('₹650 total'), findsOneWidget);
    expect(find.text('Dining'), findsOneWidget);
    expect(find.text('Fuel'), findsOneWidget);
    // The window is named on the cards, so the figures say what they are about.
    expect(find.textContaining('15 Aug – 28 Aug'), findsWidgets);
  });

  testWidgets('a filter past the dates hides the position cards',
      (tester) async {
    await _pumpInsights(
        tester, TxnFilters(range: midMonth, accountId: 'axis'));

    // Net worth and card utilisation are positions, not sums over the filtered
    // rows — they would be answering a different question than the one asked.
    expect(find.textContaining('NET WORTH'), findsNothing);
    expect(find.text('Credit cards'), findsNothing);
    // The account it is narrowed to is spelled out instead.
    expect(find.textContaining('Axis Credit Card'), findsOneWidget);
  });

  testWidgets('a plain date window keeps them', (tester) async {
    await _pumpInsights(tester, TxnFilters(range: midMonth));

    expect(find.textContaining('NET WORTH'), findsOneWidget);
    expect(find.text('Credit cards'), findsOneWidget);
  });

  test('the previous window is the same length, immediately before', () {
    final stats = Statistics.from(_repo(),
        range: midMonth,
        filter: const TxnFilters(accountId: 'axis'),
        now: DateTime(2026, 8, 28));
    // 15–28 Aug compares with 1–14 Aug, where the card spent ₹1,000 on Dining.
    final dining = stats.tagSpends.firstWhere((t) => t.label == 'Dining');
    expect(dining.minor, 40000);
    expect(dining.prevMinor, 100000);
    // Averaged over the 14 days of the window, not over days with a purchase.
    expect(stats.daysRecorded, 14);
    expect(stats.avgDailyMinor, (65000 / 14).round());
  });

  test('server aggregates render the same shape as local derivation', () {
    final stats = Statistics.fromAggregates(
      _repo(),
      range: midMonth,
      aggregates: TxnAggregates(
        byTag: const {'dine': 40000, TxnAggregates.uncategorizedTag: 1000},
        byDay: {DateTime(2026, 8, 16): const DayFlow(0, 40000)},
        largest: [_spend('axis-dine', 400, DateTime(2026, 8, 16))],
      ),
      prevByTag: const {'dine': 100000},
      incomeMinor: 0,
      spendingMinor: 41000,
      now: DateTime(2026, 8, 28),
    );

    expect(stats.tagSpends.map((t) => t.label).toList(),
        ['Dining', 'Uncategorized']);
    expect(stats.tagSpends.first.prevMinor, 100000);
    expect(stats.spendTotalMinor, 41000);
    expect(stats.largest.single.id, 'axis-dine');
    // 14 days → one bar per day, and the flow lands on the right one.
    expect(stats.buckets.length, 14);
    expect(stats.buckets[1].spendingMinor, 40000);
  });

  testWidgets('tapping a tag bar opens Activity in the same window',
      (tester) async {
    tester.view.physicalSize = const Size(430, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(_repo()),
        monthToDateTotalsProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: TransactionsScreen(
            request: ActivityViewRequest(
                tagIds: const {'dine'},
                tagLabel: 'Dining',
                range: midMonth,
                accountId: 'axis'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // The bar was drawn from the Axis card between the 15th and the 28th, so
    // those are the rows behind it — not every Dining charge ever made.
    expect(find.text('axis-dine'), findsOneWidget);
    expect(find.text('hdfc-dine'), findsNothing); // another account
    expect(find.text('early-axis'), findsNothing); // before the window
  });

  testWidgets('the Activity month card ignores the list filters',
      (tester) async {
    // Wide enough for the whole chip row: Filters and Sort lead it, so the kind
    // chips start past the right edge of a phone.
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(_repo()),
        // What the card's own query answered, over the month so far.
        monthToDateTotalsProvider.overrideWith((ref) async =>
            const TxnTotals(count: 4, incomeMinor: 500000, spendingMinor: 106500)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: TransactionsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('THIS MONTH SO FAR'), findsOneWidget);
    expect(find.textContaining('1,065'), findsOneWidget);

    // Narrowing the list to income leaves the card exactly where it was — the
    // list's filters and the card's window are separate things now.
    await tester.tap(find.text('Income'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1,065'), findsOneWidget);
    expect(find.textContaining('5,000'), findsWidgets);
  });

  group('a query in flight shimmers instead of showing the last answer', () {
    testWidgets('Insights', (tester) async {
      tester.view.physicalSize = const Size(430, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          ledgerRepositoryProvider.overrideWithValue(_repo()),
          authUidProvider.overrideWithValue('u1'),
          transactionSearchProvider.overrideWithValue(_NeverAnswers()),
          insightsFilterProvider
              .overrideWith(() => _PinnedFilter(TxnFilters(range: midMonth))),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: StatisticsScreen()),
        ),
      ));
      await tester.pump();

      expect(find.byType(ShimmerBox), findsWidgets);
      // No figure from the local fallback is passed off as the answer.
      expect(find.textContaining('total'), findsNothing);
      // The window's own controls stay live, so the filter can be changed again.
      expect(find.text('Filters'), findsOneWidget);
    });

    testWidgets('Activity', (tester) async {
      tester.view.physicalSize = const Size(430, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          ledgerRepositoryProvider.overrideWithValue(_repo()),
          authUidProvider.overrideWithValue('u1'),
          transactionSearchProvider.overrideWithValue(_NeverAnswers()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: TransactionsScreen()),
        ),
      ));
      await tester.pump();
      await tester.pump();

      expect(find.byType(ShimmerBox), findsWidgets);
      // Rows from the streamed window are not shown under a filter the server
      // has not answered yet.
      expect(find.text('axis-dine'), findsNothing);
    });
  });
}
