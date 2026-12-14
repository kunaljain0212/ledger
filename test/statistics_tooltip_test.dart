import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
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
  final size = const Size(430, 1800);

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

  testWidgets('Tapping a net-worth point toggles its tooltip', (tester) async {
    await pumpStats(tester);

    final chart = find.byKey(const Key('statsNetWorthChart'));
    final label = find.descendant(
      of: chart,
      matching: find.text(DateFormat.MMM().format(currentMonth)),
    );
    final point = Offset(tester.getCenter(label).dx, tester.getCenter(chart).dy);

    await tester.tapAt(point);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('netWorthTooltip')), findsOneWidget);
    expect(find.text('₹8,09,500'), findsNWidgets(2));

    await tester.tapAt(point);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('netWorthTooltip')), findsNothing);
  });

  testWidgets('Net worth pans and scrubs in both directions on one axis row',
      (tester) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final repo = InMemoryLedgerRepository(LedgerData(
      accounts: [Account(id: 'bank', name: 'Bank', type: AccountType.bank)],
      subAccounts: [
        SubAccount(id: 'cash', accountId: 'bank', name: 'Cash', currentBalanceMinor: 100000),
      ],
      tags: const [],
      transactions: [
        for (var month = 7; month <= 11; month++)
          LedgerTransaction(
            id: 'income-$month',
            kind: TransactionKind.income,
            title: 'Income',
            amountMinor: 10000,
            date: DateTime(2026, month, 15),
            destination: const AccountRef(accountId: 'bank', subAccountId: 'cash'),
          ),
      ],
    ));
    final stats = Statistics.from(repo,
        range: DateTimeRange(start: DateTime(2026, 12), end: DateTime(2026, 12, 6)),
        now: DateTime.utc(2026, 12, 6, 6));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(repo),
        insightsStatsProvider.overrideWithValue(stats),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: StatisticsScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    final chart = find.byKey(const Key('statsNetWorthChart'));
    final scroll = tester.widget<SingleChildScrollView>(
        find.byKey(const Key('netWorthTimelineScroll'))).controller!;
    final rect = tester.getRect(chart);
    Finder axisLabel(String text) =>
        find.descendant(of: chart, matching: find.text(text));
    final projectedMonths = ['Mar 27', 'Jun 27', 'Sep 27', 'Dec 27'];
    final labelY = tester.getCenter(axisLabel('Dec')).dy;
    for (final label in ['Jul', 'Aug', 'Sep', 'Oct', 'Nov', ...projectedMonths]) {
      expect(tester.getCenter(axisLabel(label)).dy, labelY);
    }
    final december = tester.getCenter(axisLabel('Dec')).dx;
    final november = tester.getCenter(axisLabel('Nov')).dx;
    final march = tester.getCenter(axisLabel('Mar 27')).dx;
    expect(march - december, closeTo(3 * (december - november), 0.01));
    expect(rect.contains(tester.getCenter(axisLabel('Mar 27'))), isTrue);
    expect(rect.contains(tester.getCenter(axisLabel('Dec 27'))), isFalse);

    await tester.tapAt(Offset(march, rect.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('PROJECTED · MAR 27'), findsOneWidget);
    expect(find.text('₹1,300'), findsOneWidget);

    // A swipe shifts the time window toward later projections.
    final initialOffset = scroll.offset;
    await tester.drag(chart, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(initialOffset));

    // Holding at an edge continues to pan while the tooltip inspects points.
    final gesture = await tester.startGesture(rect.center);
    await tester.pump(const Duration(milliseconds: 550));
    await gesture.moveTo(Offset(rect.right - 3, rect.center.dy));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, .01));
    expect(find.text('PROJECTED · DEC 27'), findsOneWidget);
    expect(find.text('₹2,200'), findsOneWidget);

    await gesture.moveTo(Offset(rect.left + 3, rect.center.dy));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(scroll.offset, 0);
    expect(find.text('JUL'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.drag(chart, const Offset(-180, 0));
    await tester.pumpAndSettle();
    final laterOffset = scroll.offset;
    await tester.drag(chart, const Offset(140, 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, lessThan(laterOffset));
    expect(tester.takeException(), isNull);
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
