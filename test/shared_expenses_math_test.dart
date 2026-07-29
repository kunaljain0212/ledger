import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/domain/shared/balance_math.dart';
import 'package:ledger/domain/shared/shared_models.dart';
import 'package:ledger/domain/shared/split_math.dart';

SharedExpense _expense({
  required String id,
  required String creator,
  required String other,
  required int total,
  required Map<String, int> shares,
  DateTime? date,
  ShareState otherState = ShareState.confirmed,
  SharedExpenseState state = SharedExpenseState.confirmed,
  String currency = 'INR',
}) =>
    SharedExpense(
      id: id,
      connectionId: connectionIdFor(creator, other),
      memberUids: [creator, other],
      creatorId: creator,
      title: id,
      currency: currency,
      totalMinor: total,
      date: date ?? DateTime(2026, 1, 1),
      splitMethod: SplitMethod.equal,
      shares: [
        for (final e in shares.entries)
          ParticipantShare(
            uid: e.key,
            amountMinor: e.value,
            state: e.key == other ? otherState : ShareState.confirmed,
          ),
      ],
      state: state,
    );

void main() {
  group('computeShares — equal', () {
    test('ROUND-RULE: ₹100 among 3 → payer absorbs the +1 paise', () {
      final r = computeShares(
        totalMinor: 10000,
        method: SplitMethod.equal,
        participants: const [
          SplitParticipant('payer'),
          SplitParticipant('b'),
          SplitParticipant('c'),
        ],
        payerId: 'payer',
      );
      expect(r.shares['b'], 3333);
      expect(r.shares['c'], 3333);
      expect(r.shares['payer'], 3334); // remainder to payer
      expect(r.totalMinor, 10000);
      expect(r.remainderUid, 'payer');
      expect(r.remainderMinor, 1);
    });

    test('shares always sum to the exact total (SPLIT-001)', () {
      for (final total in [10000, 10001, 99999, 7, 100000000]) {
        final r = computeShares(
          totalMinor: total,
          method: SplitMethod.equal,
          participants: const [
            SplitParticipant('p'),
            SplitParticipant('b'),
            SplitParticipant('c'),
            SplitParticipant('d'),
          ],
          payerId: 'p',
        );
        expect(r.totalMinor, total, reason: 'total $total');
      }
    });

    test('payer excluded → remainder goes to first participant', () {
      final r = computeShares(
        totalMinor: 10000,
        method: SplitMethod.equal,
        participants: const [SplitParticipant('b'), SplitParticipant('c'),
          SplitParticipant('d')],
        payerId: 'payer', // not in the list
      );
      expect(r.shares['b'], 3334);
      expect(r.shares['c'], 3333);
      expect(r.shares['d'], 3333);
      expect(r.remainderUid, 'b');
    });
  });

  group('computeShares — ratio', () {
    test('1:1:2 of ₹100 → 25/25/50 with remainder to payer', () {
      final r = computeShares(
        totalMinor: 10000,
        method: SplitMethod.ratio,
        participants: const [
          SplitParticipant('payer', weight: 1),
          SplitParticipant('b', weight: 1),
          SplitParticipant('c', weight: 2),
        ],
        payerId: 'payer',
      );
      expect(r.shares['b'], 2500);
      expect(r.shares['c'], 5000);
      expect(r.shares['payer'], 2500);
      expect(r.totalMinor, 10000);
    });

    test('ratio remainder assigned to payer (₹100 @ 1:1:1)', () {
      final r = computeShares(
        totalMinor: 10000,
        method: SplitMethod.ratio,
        participants: const [
          SplitParticipant('payer', weight: 1),
          SplitParticipant('b', weight: 1),
          SplitParticipant('c', weight: 1),
        ],
        payerId: 'payer',
      );
      expect(r.shares['payer'], 3334);
      expect(r.totalMinor, 10000);
    });
  });

  group('computeShares — exact + validation', () {
    test('remainingFor drives the live validator to zero', () {
      final parts = const [
        SplitParticipant('p', exactMinor: 7000),
        SplitParticipant('b', exactMinor: 3000),
      ];
      expect(remainingFor(10000, parts), 0);
      expect(remainingFor(10001, parts), 1);
      expect(remainingFor(9000, parts), -1000);
    });

    test('zeroNonPayerShares flags a non-payer with a zero share (SPLIT-004)',
        () {
      final r = computeShares(
        totalMinor: 100,
        method: SplitMethod.exact,
        participants: const [
          SplitParticipant('p', exactMinor: 100),
          SplitParticipant('b', exactMinor: 0),
        ],
        payerId: 'p',
      );
      expect(zeroNonPayerShares(r, 'p'), ['b']);
    });
  });

  group('friendBalances', () {
    test('S1 unequal: friend owes me ₹30 after I paid', () {
      // I (asha) paid, rohan share ₹30.
      final e = _expense(
        id: 'dinner',
        creator: 'asha',
        other: 'rohan',
        total: 13000,
        shares: {'asha': 10000, 'rohan': 3000},
      );
      final b = friendBalances(
        myUid: 'asha',
        friendUid: 'rohan',
        expenses: [e],
        settlements: [],
      );
      expect(b.single.netMinor, 3000); // rohan owes asha ₹30
      expect(b.single.friendOwesMe, true);
    });

    test('disputed share is excluded from net, surfaced as disputed', () {
      final e = _expense(
        id: 'dinner',
        creator: 'asha',
        other: 'rohan',
        total: 13000,
        shares: {'asha': 10000, 'rohan': 3000},
        otherState: ShareState.disputed,
      );
      final b = friendBalances(
        myUid: 'asha',
        friendUid: 'rohan',
        expenses: [e],
        settlements: [],
      ).single;
      expect(b.netMinor, 0);
      expect(b.disputedMinor, 3000);
    });

    test('confirmed settlement clears the balance', () {
      final e = _expense(
        id: 'dinner',
        creator: 'asha',
        other: 'rohan',
        total: 13000,
        shares: {'asha': 10000, 'rohan': 3000},
      );
      final s = Settlement(
        id: 's1',
        connectionId: connectionIdFor('asha', 'rohan'),
        memberUids: const ['asha', 'rohan'],
        fromUid: 'rohan',
        toUid: 'asha',
        initiatorUid: 'rohan',
        amountMinor: 3000,
        currency: 'INR',
        method: SettlementMethod.account,
        state: SettlementState.confirmed,
      );
      final b = friendBalances(
        myUid: 'asha',
        friendUid: 'rohan',
        expenses: [e],
        settlements: [s],
      );
      expect(b.single.netMinor, 0);
    });

    test('S2 netting: A owes B ₹200 net across two expenses', () {
      // Rohan paid 1000, asha share 500 → asha owes rohan 500.
      final e1 = _expense(
        id: 'e1',
        creator: 'rohan',
        other: 'asha',
        total: 100000,
        shares: {'rohan': 50000, 'asha': 50000},
        date: DateTime(2026, 1, 1),
      );
      // Asha paid 1400, rohan share 700 → rohan owes asha 700.
      final e2 = _expense(
        id: 'e2',
        creator: 'asha',
        other: 'rohan',
        total: 140000,
        shares: {'asha': 70000, 'rohan': 70000},
        date: DateTime(2026, 1, 2),
      );
      final b = friendBalances(
        myUid: 'asha',
        friendUid: 'rohan',
        expenses: [e1, e2],
        settlements: [],
      ).single;
      // rohan owes me 70000, I owe rohan 50000 → net +20000 (rohan owes me ₹200).
      expect(b.netMinor, 20000);
    });

    test('multi-currency stays as separate rows (BALANCE-001)', () {
      final inr = _expense(
        id: 'inr',
        creator: 'asha',
        other: 'rohan',
        total: 50000,
        shares: {'asha': 0, 'rohan': 50000},
        currency: 'INR',
      );
      final usd = _expense(
        id: 'usd',
        creator: 'rohan',
        other: 'asha',
        total: 4000,
        shares: {'rohan': 0, 'asha': 4000},
        currency: 'USD',
      );
      final b = friendBalances(
        myUid: 'asha',
        friendUid: 'rohan',
        expenses: [inr, usd],
        settlements: [],
      );
      expect(b.length, 2);
      expect(b.firstWhere((x) => x.currency == 'INR').netMinor, 50000);
      expect(b.firstWhere((x) => x.currency == 'USD').netMinor, -4000);
    });
  });

  group('previewAllocation', () {
    test('FIFO oldest-first over what I owe', () {
      final e1 = _expense(
        id: 'old',
        creator: 'rohan',
        other: 'asha',
        total: 100000,
        shares: {'rohan': 50000, 'asha': 50000},
        date: DateTime(2026, 1, 1),
      );
      final e2 = _expense(
        id: 'new',
        creator: 'rohan',
        other: 'asha',
        total: 100000,
        shares: {'rohan': 50000, 'asha': 50000},
        date: DateTime(2026, 2, 1),
      );
      // Asha owes rohan 50000 + 50000; pays 40000 → clears part of oldest only.
      final allocs = previewAllocation(
        payerUid: 'asha',
        friendUid: 'rohan',
        amountMinor: 40000,
        expenses: [e2, e1], // deliberately unsorted
      );
      expect(allocs.length, 1);
      expect(allocs.single.expenseId, 'old');
      expect(allocs.single.amountMinor, 40000);
      expect(allocs.single.type, AllocationType.payment);
    });

    test('mutual offset cancels opposite obligations first (S2)', () {
      // Asha owes rohan 50000 (e1); rohan owes asha 70000 (e2).
      final e1 = _expense(
        id: 'e1',
        creator: 'rohan',
        other: 'asha',
        total: 100000,
        shares: {'rohan': 50000, 'asha': 50000},
        date: DateTime(2026, 1, 1),
      );
      final e2 = _expense(
        id: 'e2',
        creator: 'asha',
        other: 'rohan',
        total: 140000,
        shares: {'asha': 70000, 'rohan': 70000},
        date: DateTime(2026, 1, 2),
      );
      final allocs = previewAllocation(
        payerUid: 'asha',
        friendUid: 'rohan',
        amountMinor: 20000,
        expenses: [e1, e2],
      );
      // Offset 50000 of e1 against e2, then pay nothing more toward my debts
      // (my only debt e1 fully offset).
      final offset = allocs.where((a) => a.type == AllocationType.offset);
      expect(offset.isNotEmpty, true);
      expect(offset.first.expenseId, 'e1');
      expect(offset.first.amountMinor, 50000);
    });
  });
}
