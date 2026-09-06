import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/recurring_rule.dart';
import 'package:ledger/domain/models/tag.dart';
import 'package:ledger/data/insights.dart';
import 'package:ledger/domain/txn_filters.dart';
import 'package:ledger/features/statistics/statistics_screen.dart';
import 'package:ledger/widgets/money_text.dart';

/// Pins the Insights window, so a test asserts against the period it means
/// rather than whatever "this month" happens to be on the day it runs.
class _PinnedFilter extends InsightsFilterNotifier {
  _PinnedFilter(this.filter);
  final TxnFilters filter;

  @override
  TxnFilters build() => filter;
}

Widget _host(Widget child, {TxnFilters? filter}) => ProviderScope(
      overrides: [
        if (filter != null)
          insightsFilterProvider.overrideWith(() => _PinnedFilter(filter)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: child),
      ),
    );

void main() {
  final size = const Size(430, 1400);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  Future<void> pumpStats(WidgetTester tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // Six months of monthly bars: the fixtures span more than one month, and a
    // monthly ranking is what the bar chart's month-over-month tooltip is about.
    await tester.pumpWidget(_host(const StatisticsScreen(),
        filter: TxnFilters(range: RangePreset.sixMonths.range())));
    await tester.pumpAndSettle();
  }

  testWidgets('Tapping an income-vs-spending bar shows a tooltip with values',
      (tester) async {
    await pumpStats(tester);

    expect(find.byKey(const Key('monthFlowTooltip')), findsNothing);

    // Tap the last (current) month's column.
    await tester.tap(find.byKey(const Key('statsMonthBar5')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('monthFlowTooltip')), findsOneWidget);
    // The tooltip carries a net line and, for a non-first bar, a change-vs-
    // previous-month line ("… vs <previous month abbreviation>").
    expect(find.textContaining('Net '), findsOneWidget);
    const abbr = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final now = DateTime.now();
    final prevLabel = abbr[DateTime(now.year, now.month - 1).month - 1];
    expect(find.textContaining('vs $prevLabel'), findsOneWidget);
    // The tooltip's own income/spending rows (trailing space distinguishes
    // them from the legend and the section header).
    expect(find.text('Income '), findsOneWidget);
    expect(find.text('Spending '), findsOneWidget);

    // Tapping the same column again dismisses the tooltip.
    await tester.tap(find.byKey(const Key('statsMonthBar5')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('monthFlowTooltip')), findsNothing);
  });

  testWidgets('Tapping another bar moves the highlight and tooltip',
      (tester) async {
    await pumpStats(tester);

    await tester.tap(find.byKey(const Key('statsMonthBar4')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('monthFlowTooltip')), findsOneWidget);

    await tester.tap(find.byKey(const Key('statsMonthBar2')));
    await tester.pumpAndSettle();
    // Still exactly one tooltip, now for the newly selected bar.
    expect(find.byKey(const Key('monthFlowTooltip')), findsOneWidget);
  });

  testWidgets('Tapping the net-worth chart shows a month tooltip; drag scrubs',
      (tester) async {
    await pumpStats(tester);

    expect(find.byKey(const Key('netWorthTooltip')), findsNothing);

    final chart = find.byKey(const Key('statsNetWorthChart'));
    expect(chart, findsOneWidget);
    final rect = tester.getRect(chart);

    // Tap near the right edge → selects the latest month, whose value is the
    // current net worth of the sample fixture (₹8,09,500, also in the hero).
    await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('netWorthTooltip')), findsOneWidget);
    expect(find.text('₹8,09,500'), findsNWidgets(2));

    // Scrub to the left edge → tooltip follows to the earliest month and stays
    // visible after the drag ends.
    await tester.dragFrom(
        Offset(rect.right - 2, rect.center.dy), Offset(-(rect.width - 4), 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('netWorthTooltip')), findsOneWidget);

    // Tapping the selected point again dismisses.
    await tester.tapAt(Offset(rect.left + 2, rect.center.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('netWorthTooltip')), findsNothing);
  });

  testWidgets('largest shared expense displays only the payer personal share',
      (tester) async {
    tester.view.physicalSize = const Size(430, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final shared = LedgerTransaction(
      id: 'shared-rent',
      kind: TransactionKind.expense,
      title: 'Shared rent',
      amountMinor: 2600000,
      personalShareMinor: 1300000,
      sharedExpenseId: 'rent',
      date: currentMonth,
      source: const AccountRef(
          accountId: 'bank', subAccountId: 'savings', label: 'Bank · Savings'),
    );
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [],
      subAccounts: const [],
      tags: const [],
      transactions: [shared],
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [ledgerRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StatisticsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    final amount = tester.widget<MoneyText>(
        find.byKey(const Key('largestExpenseAmount_shared-rent')));
    expect(amount.money.minorUnits, 1300000);
  });

  testWidgets('Other row expands into the exact per-tag breakdown',
      (tester) async {
    tester.view.physicalSize = const Size(430, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [],
      subAccounts: const [],
      tags: [for (var i = 1; i <= 7; i++) Tag(id: 't$i', name: 'Tag $i')],
      transactions: [
        for (var i = 1; i <= 7; i++)
          LedgerTransaction(
              id: 'e$i',
              kind: TransactionKind.expense,
              title: 'e$i',
              amountMinor: (800 - i * 100) * 100,
              date: currentMonth,
              tagId: 't$i'),
      ],
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [ledgerRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StatisticsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    // Collapsed: top 5 tags plus the fold row; the tail is not listed.
    expect(find.text('Tag 5'), findsOneWidget);
    expect(find.text('Tag 6'), findsNothing);
    expect(find.text('Other · 2 tags'), findsOneWidget);

    await tester.tap(find.byKey(const Key('statsTagExpand')));
    await tester.pumpAndSettle();

    // Expanded: every tag by name, no bucket.
    expect(find.text('Tag 6'), findsOneWidget);
    expect(find.text('Tag 7'), findsOneWidget);
    expect(find.text('Other · 2 tags'), findsNothing);

    await tester.tap(find.byKey(const Key('statsTagCollapse')));
    await tester.pumpAndSettle();
    expect(find.text('Tag 7'), findsNothing);
    expect(find.text('Other · 2 tags'), findsOneWidget);
  });

  testWidgets('tag rows show the change vs the previous period', (tester) async {
    tester.view.physicalSize = const Size(430, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // Pin a complete current-month window. The screen's default is month-to-date,
    // whose equally-long comparison window may only cover the tail of the prior
    // month and would make a fixture on its 4th unrelated to this assertion.
    final range = DateTimeRange(
      start: currentMonth,
      end: DateTime(currentMonth.year, currentMonth.month + 1, 0),
    );
    final prevMonth = previousWindow(range).start;
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [],
      subAccounts: const [],
      tags: const [Tag(id: 'dine', name: 'Dining'), Tag(id: 'gym', name: 'Gym')],
      transactions: [
        LedgerTransaction(
            id: 'prev',
            kind: TransactionKind.expense,
            title: 'prev',
            amountMinor: 10000,
            date: prevMonth,
            tagId: 'dine'),
        LedgerTransaction(
            id: 'now',
            kind: TransactionKind.expense,
            title: 'now',
            amountMinor: 15000,
            date: currentMonth,
            tagId: 'dine'),
        LedgerTransaction(
            id: 'gym',
            kind: TransactionKind.expense,
            title: 'gym',
            amountMinor: 5000,
            date: currentMonth,
            tagId: 'gym'),
      ],
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(repo),
        insightsFilterProvider.overrideWith(
          () => _PinnedFilter(TxnFilters(range: range)),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StatisticsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('+50%'), findsOneWidget); // Dining 100 → 150
    expect(find.text('new'), findsOneWidget); // Gym had no previous spend
  });

  testWidgets('still-to-come lists committed recurring charges',
      (tester) async {
    tester.view.physicalSize = const Size(430, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: const [],
      subAccounts: const [],
      tags: const [],
      transactions: const [],
      recurringRules: [
        RecurringRule(
            id: 'rent',
            kind: TransactionKind.expense,
            title: 'Rent',
            amountMinor: 1300000,
            anchorDay: 1,
            nextOccurrence: currentMonth),
        RecurringRule(
            id: 'paused',
            kind: TransactionKind.expense,
            title: 'Gym membership',
            amountMinor: 200000,
            anchorDay: 1,
            nextOccurrence: currentMonth,
            state: RecurringState.paused),
      ],
    ));

    await tester.pumpWidget(ProviderScope(
      overrides: [ledgerRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StatisticsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Still to come'), findsOneWidget);
    expect(find.text('Rent'), findsOneWidget);
    expect(find.text('₹13,000'), findsNWidgets(2)); // row + section total
    expect(find.text('Gym membership'), findsNothing); // paused
    expect(find.text('View all recurring'), findsOneWidget);
  });
}
