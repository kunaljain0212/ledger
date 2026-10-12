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
import 'package:ledger/features/friends/friend_detail_screen.dart';

const _me = SharedUser(uid: 'me', name: 'Me', email: 'me@example.com');

SharedExpense _expense({
  required String id,
  required String title,
  required DateTime createdAt,
  ShareState friendState = ShareState.confirmed,
}) => SharedExpense(
  id: id,
  connectionId: 'friend_me',
  memberUids: const ['friend', 'me'],
  creatorId: 'me',
  title: title,
  currency: 'INR',
  totalMinor: 100000,
  date: DateTime(2026, 9, 12),
  splitMethod: SplitMethod.equal,
  shares: [
    ParticipantShare(uid: 'friend', amountMinor: 50000, state: friendState),
    const ParticipantShare(uid: 'me', amountMinor: 50000),
  ],
  createdAt: createdAt,
);

void main() {
  testWidgets('friend activity is chronological and review callout fits', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final older = _expense(
      id: 'older',
      title: 'Dinner',
      createdAt: DateTime.utc(2026, 9, 12, 10),
    );
    final newer = _expense(
      id: 'newer',
      title: 'dinner',
      createdAt: DateTime.utc(2026, 9, 12, 12),
      friendState: ShareState.disputed,
    );
    final payment = Settlement(
      id: 'payment',
      connectionId: 'friend_me',
      memberUids: const ['friend', 'me'],
      fromUid: 'me',
      toUid: 'friend',
      initiatorUid: 'me',
      amountMinor: 50000,
      currency: 'INR',
      method: SettlementMethod.outside,
      state: SettlementState.confirmed,
      createdAt: DateTime.utc(2026, 9, 12, 11),
    );
    final ledger = SharedLedger(
      connections: const [
        Connection(
          id: 'friend_me',
          memberUids: ['friend', 'me'],
          profiles: {
            'friend': (name: 'testfr2', email: 'testfr2@gmail.com'),
            'me': (name: 'Me', email: 'me@example.com'),
          },
          state: ConnectionState.active,
        ),
      ],
      expenses: [older, newer],
      settlements: [payment],
      incomingInvites: const [],
      sentInvites: const [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ledgerRepositoryProvider.overrideWithValue(
            InMemoryLedgerRepository(LedgerData.empty()),
          ),
          sharedUserProvider.overrideWithValue(_me),
          sharedLedgerProvider.overrideWith((ref) async => ledger),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const FriendDetailScreen(connectionId: 'friend_me'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Needs review'), findsOneWidget);
    expect(find.textContaining('excluded until resolved'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(find.text('Dinner'), 200);
    final newestY = tester.getTopLeft(find.text('dinner')).dy;
    final paymentY = tester.getTopLeft(find.text('You paid testfr2')).dy;
    final oldestY = tester.getTopLeft(find.text('Dinner')).dy;
    expect(newestY, lessThan(paymentY));
    expect(paymentY, lessThan(oldestY));
    expect(tester.takeException(), isNull);
  });
}
