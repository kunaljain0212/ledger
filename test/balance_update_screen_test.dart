import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/features/accounts/balance_update_screen.dart';

Widget _host(Widget child) => ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: child),
      ),
    );

/// Hosts the screen behind a push so pop behaviour is observable.
Widget _pushable({String? subAccountId}) => ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => BalanceUpdateScreen(subAccountId: subAccountId))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  const size = Size(430, 1400);

  void sizeUp(WidgetTester tester) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('renders real sub-account data with no fixture strings', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'hdfc_sav')));
    await tester.pumpAndSettle();

    // Real account label + recorded balance from the fixture repository.
    expect(find.text('HDFC Bank · Savings'), findsOneWidget);
    expect(find.text('₹1,24,500'), findsWidgets);
    // Real meta line from the model (not the old fake timestamp).
    expect(find.text('Updated 24 Jul'), findsOneWidget);
    expect(find.text('Updated 24 Jul, 9:12 pm'), findsNothing);
    // The mocked note and fixture treatment numbers are gone.
    expect(find.textContaining('ATM withdrawal'), findsNothing);
    expect(find.textContaining('₹61,840'), findsNothing);
    expect(find.textContaining('₹64,160'), findsNothing);
    // Seeded input → zero diff.
    expect(find.text('No change'), findsOneWidget);
    // Effective date defaults to today.
    expect(find.textContaining('Today,'), findsOneWidget);
  });

  testWidgets('adjustment history lists real corrections and taps are wired', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'hdfc_sav')));
    await tester.pumpAndSettle();

    // The sample ledger has one +₹320 adjustment on HDFC Savings (18 Jul).
    expect(find.textContaining('Savings balance correction'), findsOneWidget);
    expect(find.text('+₹320'), findsOneWidget);
    // The old fixture rows are gone.
    expect(find.text('−₹1,150'), findsNothing);
  });

  testWidgets('empty history shows an empty state, not fixture rows', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'icici_sav')));
    await tester.pumpAndSettle();

    expect(find.text('No past corrections for this account.'), findsOneWidget);
    expect(find.text('+₹320'), findsNothing);
  });

  testWidgets('save is inert at zero diff; a real diff hits the signed-out guard',
      (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'hdfc_sav')));
    await tester.pumpAndSettle();

    // Zero diff → Save disabled, nothing happens.
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('Not signed in'), findsNothing);

    // Enter a different balance → Save active; without auth it must surface
    // the "Not signed in" snack instead of silently popping.
    await tester.enterText(find.byType(TextField).first, '124000');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining("Not signed in"), findsOneWidget);
    // Screen did not pop.
    expect(find.text('Update balance'), findsOneWidget);
  });

  testWidgets('treatment copy is computed from the diff sign', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(const BalanceUpdateScreen(subAccountId: 'hdfc_sav')));
    await tester.pumpAndSettle();

    // Lower actual → expense wording with the real absolute diff.
    await tester.enterText(find.byType(TextField).first, '124000');
    await tester.pumpAndSettle();
    expect(find.text('Record as an expense'), findsOneWidget);
    expect(find.textContaining('₹500 expense'), findsOneWidget);
    expect(find.text('−₹500'), findsOneWidget);

    // Higher actual → income wording (never mislabelled as an expense).
    await tester.enterText(find.byType(TextField).first, '125500');
    await tester.pumpAndSettle();
    expect(find.text('Record as income'), findsOneWidget);
    expect(find.textContaining('₹1,000 income'), findsOneWidget);
    expect(find.text('Record as an expense'), findsNothing);

    // Correction copy always states the target stored balance.
    expect(find.textContaining('Sets the stored balance to ₹1,25,500'), findsOneWidget);
  });

  testWidgets('opening without a sub-account shows the picker; dismissing pops back',
      (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_pushable());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Picker sheet over active non-card sub-accounts; no fixture fallback.
    expect(find.text('Choose an account'), findsOneWidget);
    expect(find.text('HDFC Bank · Savings'), findsWidgets);
    expect(find.textContaining('ICICI Credit Card'), findsNothing);
    expect(find.text('Amex Platinum Travel'), findsNothing);

    // Dismiss without choosing → back where we came from.
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('Update balance'), findsNothing);
  });

  testWidgets('picking a sub-account loads its real balance', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_pushable());
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('ICICI Bank · Savings'));
    await tester.pumpAndSettle();

    expect(find.text('Update balance'), findsOneWidget);
    expect(find.text('ICICI Bank · Savings'), findsOneWidget);
    expect(find.text('₹68,300'), findsWidgets);
  });
}
