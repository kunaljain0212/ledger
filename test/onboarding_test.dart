import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/money/money.dart';
import 'package:ledger/core/money/money_formatter.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/app_settings.dart';
import 'package:ledger/data/firestore/firestore_refs.dart';
import 'package:ledger/data/firestore/shared_providers.dart';
import 'package:ledger/data/firestore/transaction_writer.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/features/home/home_screen.dart';
import 'package:ledger/features/onboarding/onboarding_gate.dart';
import 'package:ledger/features/transactions/add_transaction_screen.dart';

void main() {
  tearDown(() => Money.ledgerCurrency = 'INR');

  group('onboarding gate', () {
    test('routes each stage to its screen', () {
      expect(onboardingRedirect(OnboardingStage.off, '/'), isNull);
      expect(onboardingRedirect(OnboardingStage.loading, '/'), '/splash');
      expect(onboardingRedirect(OnboardingStage.loading, '/splash'), isNull);
      expect(onboardingRedirect(OnboardingStage.signedOut, '/'), '/welcome');
      expect(onboardingRedirect(OnboardingStage.signedOut, '/add'), '/welcome');
      expect(onboardingRedirect(OnboardingStage.signedOut, '/sign-in'), isNull);
      expect(onboardingRedirect(OnboardingStage.setup, '/'), '/setup');
      expect(onboardingRedirect(OnboardingStage.setup, '/onboarding'), isNull);
      expect(onboardingRedirect(OnboardingStage.ready, '/welcome'), '/');
      expect(onboardingRedirect(OnboardingStage.ready, '/setup'), '/');
      expect(onboardingRedirect(OnboardingStage.ready, '/add'), isNull);
    });

    test('returning users are never sent through setup again', () {
      // Seeded before onboarding shipped (schemaVersion 1, no flag).
      expect(onboardingDone({'seeded': true, 'schemaVersion': 1}), isTrue);
      expect(onboardingDone({'seeded': true}), isTrue);
      // New user, seeded but setup not finished.
      expect(onboardingDone({'seeded': true, 'schemaVersion': 2}), isFalse);
      expect(onboardingDone({'onboardingComplete': true}), isTrue);
      expect(onboardingDone(null), isFalse);
    });
  });

  group('ledger currency', () {
    test('normalises stored values, including the old display string', () {
      expect(normalizeCurrency('₹ INR'), 'INR');
      expect(normalizeCurrency('USD'), 'USD');
      expect(normalizeCurrency('xyz'), 'INR');
      expect(normalizeCurrency(null), 'INR');
      expect(AppSettings.fromSettings({'currency': '₹ INR'}).currency, 'INR');
      expect(currencyForRegion('IN'), 'INR');
      expect(currencyForRegion('US'), 'USD');
      expect(currencyForRegion(null), 'INR');
    });

    test('the setting drives Money defaults and formatting', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(appSettingsProvider.notifier)
          .setLocal(const AppSettings(currency: 'USD'));
      expect(Money(123456).currency, 'USD');
      expect(MoneyFormatter.magnitude(Money(12345600)), r'$123,456');
      expect(MoneyFormatter.ledgerSymbol, r'$');
    });
  });

  test('a first expense needs no account and moves no balance', () async {
    final db = FakeFirebaseFirestore();
    final refs = FirestoreRefs(db, 'u1');
    final txn = LedgerTransaction(
      id: 't1',
      kind: TransactionKind.expense,
      title: 'Coffee',
      amountMinor: 25000,
      date: DateTime(2026, 10, 20),
    );
    await TransactionWriter(db, refs).create(txn);

    final saved = await refs.transactions.doc('t1').get();
    expect(saved.data()?['amountMinor'], 25000);
    expect(saved.data()?['source'], isNull);

    final summary = NetWorthSummary.from(
      InMemoryLedgerRepository(LedgerData(
          accounts: const [],
          subAccounts: const [],
          tags: const [],
          transactions: [txn])),
      month: DateTime(2026, 10),
    );
    expect(summary.monthSpending.minorUnits, 25000);
    expect(summary.assets.minorUnits, 0);
  });

  testWidgets('an empty dashboard invites the first transaction, never ₹0',
      (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(InMemoryLedgerRepository(
            const LedgerData(
                accounts: [], subAccounts: [], tags: [], transactions: []))),
        sharedUserProvider.overrideWithValue(null),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: HomeScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Not set up yet'), findsOneWidget);
    expect(find.text('Your financial picture starts here.'), findsOneWidget);
    expect(find.text('Add your first transaction'), findsOneWidget);
    expect(find.text('₹0'), findsNothing);
    expect(find.text('Recent'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with no accounts, Save needs only an amount', (tester) async {
    tester.view.physicalSize = const Size(400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(InMemoryLedgerRepository(
            const LedgerData(
                accounts: [], subAccounts: [], tags: [], transactions: []))),
      ],
      child: MaterialApp(
          theme: AppTheme.light(), home: const AddTransactionScreen()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No account yet · add one'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Enter an amount above ₹0'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '250');
    // Drop the validation snack so the next one shows immediately.
    ScaffoldMessenger.of(tester.element(find.text('Save'))).clearSnackBars();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    // Validation passes without an account; the (absent) writer is reached.
    expect(find.text('Choose the account it came from'), findsNothing);
    expect(find.text('Enter an amount above ₹0'), findsNothing);
    expect(find.text("Not signed in — can't save yet."), findsOneWidget);
  });
}
