import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/features/accounts/account_detail_screen.dart';
import 'package:ledger/features/accounts/accounts_screen.dart';
import 'package:ledger/features/accounts/balance_update_screen.dart';
import 'package:ledger/features/app_lock/lock_screen.dart';
import 'package:ledger/features/app_lock/lock_controller.dart';
import 'package:ledger/features/app_lock/pin_service.dart';
import 'package:ledger/features/app_lock/set_pin_screen.dart';
import 'package:ledger/features/credit_cards/card_detail_screen.dart';
import 'package:ledger/features/credit_cards/statement_detail_screen.dart';
import 'package:ledger/features/credit_cards/statements_screen.dart';
import 'package:ledger/features/home/home_screen.dart';
import 'package:ledger/features/more/edge_cases_screen.dart';
import 'package:ledger/features/more/more_screen.dart';
import 'package:ledger/features/onboarding/onboarding_screen.dart';
import 'package:ledger/features/recurring/recurring_screen.dart';
import 'package:ledger/features/statistics/statistics_screen.dart';
import 'package:ledger/features/tags/tags_screen.dart';
import 'package:ledger/features/transactions/add_transaction_screen.dart';
import 'package:ledger/features/transactions/transaction_detail_screen.dart';
import 'package:ledger/features/transactions/transactions_screen.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/data/sample/sample_data.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/recurring_rule.dart';

Widget _host(Widget child) => ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: child),
      ),
    );

void main() {
  // Larger surface so fixed-height design screens lay out without overflow.
  final size = const Size(430, 1400);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets('Lock screen renders', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(LockScreen(onUnlock: () {})));
    expect(find.text('Ledger is locked'), findsOneWidget);
  });

  testWidgets('Home screen renders net worth', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(const HomeScreen()));
    // Net worth ₹8,09,500 = assets 9,25,150 − card debt 1,15,650.
    expect(find.text('₹8,09,500'), findsOneWidget);
    expect(find.text('NET WORTH'), findsOneWidget);
  });

  testWidgets('Accounts, Statistics, Activity and Add render', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const AccountsScreen()));
    expect(find.text('Accounts'), findsOneWidget);

    await tester.pumpWidget(_host(const StatisticsScreen()));
    expect(find.text('Statistics'), findsOneWidget);

    await tester.pumpWidget(_host(const TransactionsScreen()));
    expect(find.text('Transactions'), findsOneWidget);

    await tester.pumpWidget(_host(const AddTransactionScreen()));
    expect(find.text('New transaction'), findsOneWidget);
  });

  testWidgets('Detail & secondary screens render', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const AccountDetailScreen(accountId: 'hdfc')));
    expect(find.text('HDFC Bank'), findsWidgets);

    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'hdfc_sav')));
    expect(find.text('Update balance'), findsOneWidget);

    await tester.pumpWidget(_host(const TransactionDetailScreen(txnId: 't_')));
    // Unknown id → graceful fallback, no crash.
    await tester.pumpWidget(_host(const CardDetailScreen()));
    expect(find.text('ICICI Credit Card'), findsOneWidget);

    await tester.pumpWidget(_host(const StatementsScreen()));
    expect(find.text('Statements'), findsOneWidget);

    await tester.pumpWidget(_host(const StatementDetailScreen()));
    expect(find.text('Record payment'), findsOneWidget);

    await tester.pumpWidget(_host(const RecurringScreen()));
    expect(find.text('Recurring'), findsOneWidget);

    await tester.pumpWidget(_host(const TagsScreen()));
    expect(find.text('Tags'), findsOneWidget);

    await tester.pumpWidget(_host(const MoreScreen()));
    expect(find.text('More'), findsWidgets);

    await tester.pumpWidget(_host(const EdgeCasesScreen()));
    expect(find.text('Edge cases'), findsOneWidget);

    await tester.pumpWidget(_host(OnboardingScreen(onDone: () {})));
    expect(find.text('Add your first account'), findsOneWidget);
  });

  testWidgets('Record payment sheet opens from statement detail', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const StatementDetailScreen()));
    await tester.tap(find.text('Record payment'));
    await tester.pumpAndSettle();
    // The sheet renders its transfer explainer and a Pay CTA.
    expect(find.textContaining('recorded as a transfer'), findsOneWidget);
    expect(find.textContaining('Pay ₹'), findsOneWidget);
  });

  testWidgets('Recurring review queue surfaces a due review occurrence', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // A review-before-adding rule whose occurrence is long past due.
    final review = RecurringRule(
      id: 'rev',
      kind: TransactionKind.expense,
      title: 'SIP review demo',
      amountMinor: 500000,
      source: const AccountRef(accountId: 'hdfc', subAccountId: 'hdfc_sav', label: 'HDFC · Savings'),
      nextOccurrence: DateTime(2020, 1, 1),
      mode: RecurringMode.reviewBeforeAdding,
      state: RecurringState.enabled,
    );
    // Only this rule: the sample fixture's own review rule (`rec_sip`, due
    // 5 Aug 2026) joins the queue once the real clock passes its date, so
    // keeping it here would make the expected card count drift with time.
    final data = LedgerData.sample().copyWith(recurringRules: [review]);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(InMemoryLedgerRepository(data)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: RecurringScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('AWAITING REVIEW'), findsOneWidget);
    // Appears in the review queue (and also as an upcoming schedule).
    expect(find.text('SIP review demo'), findsWidgets);
    expect(find.text('Approve & add'), findsOneWidget);
    expect(find.text('Skip this one'), findsOneWidget);
  });

  testWidgets('More screen drops removed rows and shows live counts', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const MoreScreen()));
    // Removed rows must be gone.
    expect(find.text('Delete all data'), findsNothing);
    expect(find.text('Cloud backup'), findsNothing);
    // Data section: live CSV export and the notifications toggle (default off).
    expect(find.text('Export data'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    // Live counts and wired preferences remain.
    expect(find.text('Recurring transactions'), findsOneWidget);
    expect(find.text('Currency'), findsOneWidget);
    expect(find.text('Change passcode'), findsOneWidget);
  });

  testWidgets('Transactions search filters the list', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const TransactionsScreen()));
    // Activity opens on the current month, and the fixture's entries are older —
    // so the list starts scoped, with the window named.
    expect(find.text('This month'), findsOneWidget);
    expect(find.text('Uber to office'), findsNothing);

    // Searching is an explicit "find it anywhere", so it steps over the default
    // window (the chip goes with it) and reaches the older entry.
    await tester.tap(find.byIcon(Icons.search).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'uber');
    await tester.pumpAndSettle();

    expect(find.text('This month'), findsNothing);
    expect(find.text('Uber to office'), findsOneWidget);
    expect(find.text('Electricity Bill'), findsNothing);
  });

  testWidgets('Activity opens with dashboard kind and tag filters', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(const TransactionsScreen(
      key: ValueKey('income-activity'),
      request: ActivityViewRequest(kindFilter: 'Income'),
    )));
    // A kind hand-off keeps the default month, so reach past it the way a user
    // would — by dismissing the window chip.
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pumpAndSettle();
    expect(find.text('July salary'), findsOneWidget);
    expect(find.text('Uber to office'), findsNothing);

    await tester.pumpWidget(_host(TransactionsScreen(
      key: const ValueKey('tag-activity'),
      request: ActivityViewRequest(
        tagIds: {SampleData.transactions.first.tagId},
        tagLabel: 'Groceries',
      ),
    )));
    expect(find.text('Groceries'), findsWidgets);
    expect(find.text('BigBasket Groceries'), findsOneWidget);
    expect(find.text('Uber to office'), findsNothing);
  });

  testWidgets('Home marks balance corrections as not income', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final adjustment = LedgerTransaction(
      id: 'latest_adjustment',
      kind: TransactionKind.adjustment,
      title: 'Savings balance correction',
      amountMinor: 32000,
      date: DateTime(2027, 1, 1),
      destination: const AccountRef(
        accountId: 'hdfc',
        subAccountId: 'hdfc_sav',
        label: 'HDFC Bank · Savings',
      ),
    );
    final data = LedgerData.sample().copyWith(transactions: [
      adjustment,
      ...SampleData.transactions,
    ]);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(InMemoryLedgerRepository(data)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: HomeScreen()),
      ),
    ));

    expect(find.text('Savings balance correction'), findsOneWidget);
    expect(find.text('NOT INCOME'), findsOneWidget);
  });

  testWidgets('Set-passcode screen renders the new-code stage', (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        pinServiceProvider.overrideWithValue(PinService(InMemorySecureStore())),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: SetPinScreen()),
      ),
    ));
    await tester.pumpAndSettle();
    // No PIN configured in tests → the flow starts at "choose a new passcode".
    expect(find.text('Choose a new passcode'), findsOneWidget);
  });
}
