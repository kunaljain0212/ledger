import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/recurring_rule.dart';
import 'package:ledger/features/recurring/recurring_screen.dart';
import 'package:ledger/features/shell/app_shell.dart';
import 'package:ledger/features/home/home_screen.dart';
import 'package:ledger/features/statistics/statistics_screen.dart';
import 'package:ledger/features/transactions/transactions_screen.dart';

Widget _host(Widget child, {LedgerRepository? repo}) => ProviderScope(
      overrides: [
        if (repo != null) ledgerRepositoryProvider.overrideWithValue(repo),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
    );

/// Row titles in the order they are rendered (the meta line also starts with
/// "Expense", so match the title shape exactly).
List<String?> _titles(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data)
    .where((d) => d != null && RegExp(r'^Expense \d+$').hasMatch(d))
    .toList();

Future<void> pumpShell(WidgetTester tester) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    child: MaterialApp(theme: AppTheme.light(), home: const AppShell()),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('tapping the active tab scrolls it home', () {
    testWidgets('a scrolled tab animates back to the top on re-tap',
        (tester) async {
      tester.view.physicalSize = const Size(430, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(theme: AppTheme.light(), home: const AppShell()),
      ));
      await tester.pumpAndSettle();

      final list = find
          .descendant(
              of: find.byType(TransactionsScreen),
              matching: find.byType(Scrollable))
          .first;

      // Switch to Activity. It opens unfiltered, so the whole fixture ledger is
      // there and the list is long enough to scroll.
      await tester.tap(find.text('Activity'));
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, -320));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(list).position.pixels,
          greaterThan(0));

      // Re-tapping the tab you are already on returns it to the top.
      await tester.tap(find.text('Activity'));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(list).position.pixels, 0);
    });
  });

  group('Activity sorting', () {
    LedgerRepository repoWith(List<int> amounts) => InMemoryLedgerRepository(
          LedgerData(
            accounts: const [
              Account(id: 'bank', name: 'Bank', type: AccountType.bank)
            ],
            subAccounts: const [
              SubAccount(id: 'sav', accountId: 'bank', name: 'Savings')
            ],
            tags: const [],
            transactions: [
              for (final (i, a) in amounts.indexed)
                LedgerTransaction(
                  id: 'e$i',
                  kind: TransactionKind.expense,
                  title: 'Expense $a',
                  amountMinor: a,
                  // Descending dates so the default order is not the amount
                  // order — the sort has to be doing the work.
                  date: DateTime(2026, 8, 10 - i),
                  source: const AccountRef(
                      accountId: 'bank', subAccountId: 'sav', label: 'Bank'),
                ),
            ],
          ),
        );

    Future<void> pickSort(WidgetTester tester, String label) async {
      await tester.tap(find.text('Sort'));
      await tester.pumpAndSettle();
      // The sort sheet commits on tap — there is nothing else in it to confirm.
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('highest amount first ranks the list and drops day headers',
        (tester) async {
      tester.view.physicalSize = const Size(430, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_host(const TransactionsScreen(),
          repo: repoWith([10000, 90000, 50000])));
      await tester.pumpAndSettle();

      await pickSort(tester, 'Highest amount first');

      // One flat run, labelled with the ordering instead of a date.
      expect(find.text('HIGHEST AMOUNT FIRST · 3'), findsOneWidget);
      final titles = _titles(tester);
      expect(titles, ['Expense 90000', 'Expense 50000', 'Expense 10000']);
    });

    testWidgets('lowest amount first reverses that ranking', (tester) async {
      tester.view.physicalSize = const Size(430, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_host(const TransactionsScreen(),
          repo: repoWith([10000, 90000, 50000])));
      await tester.pumpAndSettle();

      await pickSort(tester, 'Lowest amount first');
      final titles = _titles(tester);
      expect(titles, ['Expense 10000', 'Expense 50000', 'Expense 90000']);
    });
  });

  testWidgets('the filter sheet stays on screen and keeps Apply reachable',
      (tester) async {
    // The sheet is `isScrollControlled`, so before it was capped the criteria
    // list pushed its own title up behind the status bar.
    const height = 900.0;
    tester.view.physicalSize = const Size(430, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const TransactionsScreen(),
        repo: InMemoryLedgerRepository(LedgerData.sample())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();

    // The sheet's own header, not the chip that opened it.
    final title = find.text('Filters').last;
    expect(tester.getTopLeft(title).dy, greaterThan(0));
    // Commit and reset are both pinned outside the scrolling criteria, so a
    // long filter list can never hide either one.
    final apply = find.byKey(const Key('filterSheetApply'));
    expect(tester.getBottomLeft(apply).dy, lessThan(height));
    expect(tester.getTopLeft(apply).dy,
        greaterThan(tester.getTopLeft(title).dy));
    expect(find.byKey(const Key('filterSheetReset')), findsOneWidget);
    // Sort moved out of this sheet and onto its own chip.
    expect(find.text('Highest amount first'), findsNothing);
  });

  group('recurring schedules can be deleted', () {
    RecurringRule rule(String id, RecurringState state) => RecurringRule(
          id: id,
          kind: TransactionKind.expense,
          title: id,
          amountMinor: 100000,
          anchorDay: 1,
          nextOccurrence: DateTime(2026, 9),
          state: state,
        );

    testWidgets('every schedule offers Delete, including ended ones',
        (tester) async {
      tester.view.physicalSize = const Size(430, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repo = InMemoryLedgerRepository(LedgerData(
        accounts: const [],
        subAccounts: const [],
        tags: const [],
        transactions: const [],
        recurringRules: [
          rule('active-rule', RecurringState.enabled),
          rule('paused-rule', RecurringState.paused),
          rule('ended-rule', RecurringState.ended),
        ],
      ));

      await tester.pumpWidget(ProviderScope(
        overrides: [ledgerRepositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
            theme: AppTheme.light(), home: const RecurringScreen()),
      ));
      await tester.pumpAndSettle();

      // An ended schedule used to vanish from every list, leaving its document
      // permanently undeletable.
      expect(find.text('ENDED · 1'), findsOneWidget);
      expect(find.text('ended-rule'), findsOneWidget);
      // One Delete per schedule: the active card, the paused row, the ended row.
      expect(find.text('Delete'), findsNWidgets(3));
      // An ended schedule must not offer Resume (it would backfill every entry
      // it skipped).
      expect(find.text('Resume'), findsOneWidget);
    });

    testWidgets('deleting asks first and says what survives', (tester) async {
      // The screen's own Delete needs a signed-in writer, so the confirmation
      // itself is exercised directly — it is the part that must never lie about
      // what a delete touches.
      bool? answer;
      await tester.pumpWidget(_host(Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            answer = await confirmDeleteRule(
                context, rule('Rent', RecurringState.enabled));
          },
          child: const Text('go'),
        ),
      )));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text('Delete this schedule?'), findsOneWidget);
      expect(find.textContaining('stay in your ledger'), findsOneWidget);

      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(answer, isFalse);
    });
  });

  group('the shell keeps handing its tabs fresh arguments', () {
    testWidgets('a request from Home reaches the Activity tab',
        (tester) async {
      await pumpShell(tester);
      tester
          .widget<HomeScreen>(find.byType(HomeScreen))
          .onOpenActivity
          ?.call(const ActivityViewRequest(kindFilter: 'Expenses'));
      await tester.pumpAndSettle();

      expect(
          tester
              .widget<TransactionsScreen>(find.byType(TransactionsScreen))
              .request
              .kindFilter,
          'Expenses');
    });
  });

  group('Insights drills into a filtered list', () {
    /// Fires the callback Insights hands its chart taps to, without depending on
    /// which tags the fixture ledger happens to contain.
    Future<void> drill(WidgetTester tester) async {
      tester
          .widget<StatisticsScreen>(find.byType(StatisticsScreen))
          .onOpenActivity
          ?.call(const ActivityViewRequest(kindFilter: 'Expenses'));
      await tester.pumpAndSettle();
    }

    testWidgets('the drill-down is a route, and the bottom bar survives it',
        (tester) async {
      await pumpShell(tester);
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();

      await drill(tester);

      // A list pushed over the tabs — a real route, which is what gives it the
      // iOS edge-swipe back gesture. The tab's own list is offstage beneath it.
      expect(find.byIcon(Icons.adaptive.arrow_back), findsOneWidget);
      expect(find.byType(StatisticsScreen, skipOffstage: false), findsOneWidget);
      // The tabs stay reachable underneath.
      expect(find.text('Insights'), findsWidgets);

      await tester.tap(find.byIcon(Icons.adaptive.arrow_back));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.adaptive.arrow_back), findsNothing);
      expect(find.byType(StatisticsScreen), findsOneWidget);
    });

    testWidgets('on iOS the edge swipe backs out of it', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pumpShell(tester);
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();
      await drill(tester);
      expect(find.byIcon(Icons.adaptive.arrow_back), findsOneWidget);

      // The gesture the whole push exists for: drag in from the left edge.
      await tester.dragFrom(const Offset(3, 400), const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.adaptive.arrow_back), findsNothing);
      expect(find.byType(StatisticsScreen), findsOneWidget);
      // Cleared here rather than in a tear-down: the framework asserts the
      // foundation debug vars are unset the moment the body returns.
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('tapping any tab dismisses it', (tester) async {
      await pumpShell(tester);
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();
      await drill(tester);
      expect(find.byIcon(Icons.adaptive.arrow_back), findsOneWidget);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.adaptive.arrow_back), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
    });
  });
}
