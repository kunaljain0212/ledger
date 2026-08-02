import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/shared_providers.dart';
import 'package:ledger/data/firestore/shared_writer.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/shared/shared_models.dart';
import 'package:ledger/features/recurring/edit_recurring_screen.dart';

/// Drives the recurring editor's split-with-friend section with an injected
/// signed-in user + one connection — the headless stand-in for the emulator
/// path (which is auth-gated). Verifies the toggle reveals the split UI and the
/// live equal-split math renders.
void main() {
  const me = SharedUser(uid: 'me', name: 'Me', email: 'me@x.com');
  final conn = Connection(
    id: 'me_friend',
    memberUids: const ['me', 'friend'],
    profiles: const {
      'me': (name: 'Me', email: 'me@x.com'),
      'friend': (name: 'Rohan', email: 'rohan@x.com'),
    },
    state: ConnectionState.active,
  );
  final ledger = SharedLedger(
    connections: [conn],
    expenses: const [],
    settlements: const [],
    incomingInvites: const [],
    sentInvites: const [],
  );

  Widget host() => ProviderScope(
        overrides: [
          ledgerRepositoryProvider
              .overrideWithValue(InMemoryLedgerRepository(LedgerData.sample())),
          sharedUserProvider.overrideWithValue(me),
          sharedLedgerProvider.overrideWith((ref) async => ledger),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: EditRecurringScreen()),
        ),
      );

  testWidgets('split toggle reveals friend + live equal split', (tester) async {
    tester.view.physicalSize = const Size(430, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    // Section present; off by default (no friend row yet).
    expect(find.text('Split with a friend'), findsOneWidget);
    expect(find.text('With'), findsNothing);

    await tester.tap(find.byKey(const Key('shared-toggle')));
    await tester.pumpAndSettle();

    // The single connection auto-selects → split rows appear.
    expect(find.text('With'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Rohan'), findsWidgets);

    // ₹1000 total, equal split → ₹500 each side.
    await tester.enterText(find.byType(TextField).first, '1000');
    await tester.pumpAndSettle();
    expect(find.textContaining('500'), findsWidgets);
  });

  testWidgets('toggle is disabled with no connections', (tester) async {
    tester.view.physicalSize = const Size(430, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider
            .overrideWithValue(InMemoryLedgerRepository(LedgerData.sample())),
        sharedUserProvider.overrideWithValue(me),
        sharedLedgerProvider.overrideWith((ref) async => SharedLedger.empty),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: EditRecurringScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Add a friend in Friends'), findsOneWidget);
    final toggle = tester.widget<Switch>(find.byKey(const Key('shared-toggle')));
    expect(toggle.onChanged, isNull); // disabled
  });
}
