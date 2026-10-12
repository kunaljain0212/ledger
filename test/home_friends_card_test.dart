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
import 'package:ledger/domain/shared/split_math.dart';
import 'package:ledger/features/home/home_screen.dart';

void main() {
  testWidgets('Home keeps two balance metrics and adds a review status row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const me = SharedUser(uid: 'me', name: 'Me', email: 'me@example.com');
    final expense = SharedExpense(
      id: 'expense',
      connectionId: 'friend_me',
      memberUids: const ['friend', 'me'],
      creatorId: 'me',
      title: 'Dinner',
      currency: 'INR',
      totalMinor: 100000,
      date: DateTime(2026, 9, 12),
      splitMethod: SplitMethod.equal,
      shares: const [
        ParticipantShare(
          uid: 'friend',
          amountMinor: 50000,
          state: ShareState.disputed,
        ),
        ParticipantShare(uid: 'me', amountMinor: 50000),
      ],
    );
    final ledger = SharedLedger(
      connections: const [
        Connection(
          id: 'friend_me',
          memberUids: ['friend', 'me'],
          profiles: {
            'friend': (name: 'Friend', email: 'friend@example.com'),
            'me': (name: 'Me', email: 'me@example.com'),
          },
          state: ConnectionState.active,
        ),
      ],
      expenses: [expense],
      settlements: const [],
      incomingInvites: const [],
      sentInvites: const [],
    );
    const personalLedger = LedgerData(
      accounts: [],
      subAccounts: [],
      tags: [],
      transactions: [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ledgerRepositoryProvider.overrideWithValue(
            InMemoryLedgerRepository(personalLedger),
          ),
          sharedUserProvider.overrideWithValue(me),
          sharedLedgerProvider.overrideWith((ref) async => ledger),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: HomeScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('1 shared expense needs review'),
      200,
    );
    expect(find.text('Owed to you'), findsOneWidget);
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text('1 shared expense needs review'), findsOneWidget);
    expect(find.text('1 need review'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
