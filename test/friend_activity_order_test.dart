import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/domain/shared/shared_models.dart';
import 'package:ledger/domain/shared/split_math.dart';
import 'package:ledger/features/friends/friend_activity_order.dart';

void main() {
  SharedExpense expense(String id, DateTime createdAt) => SharedExpense(
        id: id,
        connectionId: 'a_b',
        memberUids: const ['a', 'b'],
        creatorId: 'a',
        title: id,
        currency: 'INR',
        totalMinor: 1000,
        date: DateTime(2026, 9, 12),
        splitMethod: SplitMethod.equal,
        shares: const [
          ParticipantShare(uid: 'a', amountMinor: 500),
          ParticipantShare(uid: 'b', amountMinor: 500),
        ],
        createdAt: createdAt,
      );

  Settlement settlement(String id, DateTime createdAt) => Settlement(
        id: id,
        connectionId: 'a_b',
        memberUids: const ['a', 'b'],
        fromUid: 'b',
        toUid: 'a',
        initiatorUid: 'b',
        amountMinor: 500,
        currency: 'INR',
        method: SettlementMethod.outside,
        state: SettlementState.confirmed,
        createdAt: createdAt,
      );

  test('interleaves expenses and settlements newest creation first', () {
    final firstExpense = expense('Dinner', DateTime.utc(2026, 9, 12, 10));
    final payment = settlement('Payment', DateTime.utc(2026, 9, 12, 11));
    final latestExpense = expense('dinner', DateTime.utc(2026, 9, 12, 12));

    final ordered = orderFriendActivity(
      [firstExpense, latestExpense],
      [payment],
    );

    expect(
      ordered.map((item) => item.expense?.id ?? item.settlement?.id),
      ['dinner', 'Payment', 'Dinner'],
    );
  });
}
