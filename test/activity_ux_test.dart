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

      // Switch to Activity. It opens on the current month, and the fixture's
      // entries are older, so drop that window to get a list long enough to
      // scroll at all.
      await tester.tap(find.text('Activity'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(TransactionsScreen),
          matching: find.byIcon(Icons.close)));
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
      await tester.tap(find.byIcon(Icons.tune));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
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
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();

    final title = find.text('Filter & sort');
    final top = tester.getTopLeft(title).dy;
    // Header is on screen, and the whole sheet fits in 70% of the viewport.
    expect(top, greaterThan(0));
    expect(top, greaterThan(height * 0.3 - 1));
    // Apply is pinned, so a long filter list can never hide it.
    expect(tester.getBottomLeft(find.text('Apply')).dy, lessThan(height));

    // Scrolling happens inside the sheet: the criteria move, the header doesn't.
    final sheetList = find
        .descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(Column))
        .first;
    await tester.drag(sheetList, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, top);
    expect(find.text('Apply'), findsOneWidget);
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
}
