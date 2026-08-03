import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/firestore/firestore_refs.dart';
import 'package:ledger/data/firestore/shared_providers.dart';
import 'package:ledger/data/firestore/shared_writer.dart';
import 'package:ledger/data/firestore/transaction_writer.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/shared/balance_math.dart';
import 'package:ledger/domain/shared/shared_models.dart';
import 'package:ledger/domain/shared/split_math.dart';
import 'package:ledger/features/friends/add_shared_expense_screen.dart';

/// End-to-end multi-user flows exercised against a shared in-memory Firestore,
/// with three real "accounts" (uids) writing through the actual [SharedWriter]
/// and [TransactionWriter] — the behavioural equivalent of three devices. Every
/// PRD scenario (invite→accept, all split methods, dispute, settle/confirm,
/// reject, netting, multi-currency, cancel, independence) is asserted on the
/// derived balances *and* the real account-balance effects.
void main() {
  late FakeFirebaseFirestore db;

  const asha = _U('asha', 'Asha', 'asha@x.com');
  const rohan = _U('rohan', 'Rohan', 'rohan@x.com');
  const meera = _U('meera', 'Meera', 'meera@x.com');

  setUp(() async {
    db = FakeFirebaseFirestore();
    // Seed each user's single sub-account (id "sub") so ledger balance effects
    // have a document to update.
    for (final u in [asha, rohan, meera]) {
      await db
          .collection('users')
          .doc(u.uid)
          .collection('accounts')
          .doc('acc')
          .collection('subAccounts')
          .doc('sub')
          .set({'currentBalanceMinor': 0, 'openingBalanceMinor': 0});
    }
  });

  SharedWriter writerFor(_U u) {
    final refs = FirestoreRefs(db, u.uid);
    return SharedWriter(
      refs,
      SharedUser(uid: u.uid, name: u.name, email: u.email),
      TransactionWriter(db, refs),
    );
  }

  AccountRef acctOf(_U u) => AccountRef(
    accountId: 'acc',
    subAccountId: 'sub',
    label: '${u.name} bank',
  );

  Future<int> balanceOf(_U u) async {
    final snap = await db
        .collection('users')
        .doc(u.uid)
        .collection('accounts')
        .doc('acc')
        .collection('subAccounts')
        .doc('sub')
        .get();
    return (snap.data()!['currentBalanceMinor'] as num).toInt();
  }

  Future<List<LedgerTransaction>> txnsOf(_U u) async {
    final snap = await db
        .collection('users')
        .doc(u.uid)
        .collection('transactions')
        .get();
    return [
      for (final d in snap.docs) LedgerTransaction.fromMap(d.id, d.data()),
    ].where((t) => !t.deleted).toList();
  }

  Future<SharedLedger> fetch(_U u) async => _fetch(db, u.uid, u.email);

  Future<Connection> connect(_U a, _U b) async {
    await writerFor(a).sendInvitation(b.email);
    final inbox = await fetch(b);
    final inv = inbox.incomingInvites.firstWhere((i) => i.fromUid == a.uid);
    await writerFor(b).acceptInvitation(inv);
    final led = await fetch(a);
    return led.connections.firstWhere((c) => c.memberUids.contains(b.uid));
  }

  // Simulates a user's next pull: reconcile their own ledger to the shared log.
  Future<void> reconcile(_U u) async =>
      writerFor(u).reconcileMyLedger((await fetch(u)).settlements);

  List<FriendBalance> bals(SharedLedger l, _U me, _U friend) => friendBalances(
    myUid: me.uid,
    friendUid: friend.uid,
    expenses: l.expenses,
    settlements: l.settlements,
  );

  test('F1–F2 invite is blind, accept forms a reciprocal connection', () async {
    await writerFor(asha).sendInvitation(rohan.email);

    // Sender sees a pending sent invite; nothing reveals rohan is registered.
    expect(
      (await fetch(asha)).sentInvites.single.status,
      InvitationStatus.pending,
    );
    // Meera (a different email) never sees it.
    expect((await fetch(meera)).incomingInvites, isEmpty);
    // Rohan sees it and accepts.
    final rInbox = await fetch(rohan);
    expect(rInbox.incomingInvites.single.fromName, 'Asha');
    await writerFor(rohan).acceptInvitation(rInbox.incomingInvites.single);

    final aConn = (await fetch(asha)).connections;
    final rConn = (await fetch(rohan)).connections;
    expect(aConn.single.id, rConn.single.id);
    expect(aConn.single.memberUids, containsAll([asha.uid, rohan.uid]));
  });

  test("can't invite yourself / bad email", () async {
    expect(
      () => writerFor(asha).sendInvitation(asha.email),
      throwsArgumentError,
    );
    expect(
      () => writerFor(asha).sendInvitation('not-an-email'),
      throwsArgumentError,
    );
  });

  test(
    'F3/S1 equal-ish expense: account −total, analytics = own share',
    () async {
      final conn = await connect(asha, rohan);
      // Asha pays ₹130; shares Asha 100 / Rohan 30 (exact).
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 13000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 10000),
          ParticipantShare(uid: 'rohan', amountMinor: 3000),
        ],
        payerAccount: acctOf(asha),
      );

      // Real cash: Asha's account moved by the full ₹130.
      expect(await balanceOf(asha), -13000);
      // Analytics attribute only Asha's ₹100 share.
      final aTxn = (await txnsOf(asha)).single;
      expect(aTxn.amountMinor, 13000);
      expect(aTxn.analyticsMinor, 10000);
      expect(aTxn.sharedExpenseId, isNotNull);
      // Rohan has no account movement.
      expect(await balanceOf(rohan), 0);
      // Both derive: Rohan owes Asha ₹30.
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 3000);
      expect(bals(await fetch(rohan), rohan, asha).single.netMinor, -3000);
    },
  );

  test(
    'AC-05 ratio 1:1 of ₹100 → payer absorbs the odd paise, sum exact',
    () async {
      final conn = await connect(asha, rohan);
      final r = computeShares(
        totalMinor: 10001,
        method: SplitMethod.ratio,
        participants: const [
          SplitParticipant('asha'),
          SplitParticipant('rohan'),
        ],
        payerId: 'asha',
      );
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Cab',
        currency: 'INR',
        totalMinor: 10001,
        date: DateTime(2026, 1, 2),
        method: SplitMethod.ratio,
        shares: [
          for (final e in r.shares.entries)
            ParticipantShare(uid: e.key, amountMinor: e.value),
        ],
        payerAccount: acctOf(asha),
      );
      final e = (await fetch(rohan)).expenses.single;
      expect(e.shares.fold(0, (s, p) => s + p.amountMinor), 10001);
      expect(e.shareFor('rohan')!.amountMinor, 5000);
      expect(e.shareFor('asha')!.amountMinor, 5001); // remainder to payer
    },
  );

  test('F7/AC-03 dispute excludes the share, withdraw restores it', () async {
    final conn = await connect(asha, rohan);
    final e = await writerFor(asha).createSharedExpense(
      connection: conn,
      title: 'Dinner',
      currency: 'INR',
      totalMinor: 13000,
      date: DateTime(2026, 1, 1),
      method: SplitMethod.exact,
      shares: const [
        ParticipantShare(uid: 'asha', amountMinor: 10000),
        ParticipantShare(uid: 'rohan', amountMinor: 3000),
      ],
      payerAccount: acctOf(asha),
    );

    // Rohan disputes his share.
    final rExpense = (await fetch(rohan)).expenses.single;
    await writerFor(
      rohan,
    ).setShareDispute(rExpense, disputed: true, note: 'I only had water');
    var b = bals(await fetch(asha), asha, rohan).single;
    expect(b.netMinor, 0);
    expect(b.disputedMinor, 3000);

    // Rohan withdraws → everything restored.
    await writerFor(rohan).setShareDispute(e, disputed: false);
    b = bals(await fetch(asha), asha, rohan).single;
    expect(b.netMinor, 3000);
    expect(b.disputedMinor, 0);
  });

  test(
    'F11/F13/AC-04 settle → confirm: balance clears, both accounts move',
    () async {
      final conn = await connect(asha, rohan);
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 13000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 10000),
          ParticipantShare(uid: 'rohan', amountMinor: 3000),
        ],
        payerAccount: acctOf(asha),
      );

      // Asha records the ₹30 payment received (she is the creditor/initiator).
      await writerFor(asha).recordSettlement(
        connection: conn,
        fromUid: rohan.uid,
        toUid: asha.uid,
        amountMinor: 3000,
        currency: 'INR',
        method: SettlementMethod.account,
        myAccount: acctOf(asha),
      );
      // Pending: net unchanged, shown as pending; no ledger entry until confirmed.
      var b = bals(await fetch(asha), asha, rohan).single;
      expect(b.netMinor, 3000);
      expect(b.pendingMinor, isNot(0));
      expect(await balanceOf(asha), -13000); // nothing optimistic

      // Rohan confirms from his bank.
      final pending = (await fetch(rohan)).settlements.single;
      await writerFor(rohan).confirmSettlement(
        pending,
        method: SettlementMethod.account,
        myAccount: acctOf(rohan),
      );

      // Balance clears immediately (derived from the confirmed settlement).
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 0);
      // Each side's account moves on their own next pull (reconcile).
      await reconcile(asha);
      await reconcile(rohan);
      expect(await balanceOf(asha), -10000); // net cash out = her own share
      expect(await balanceOf(rohan), -3000); // paid his share
      // No income/expense entries — settlements are transfer-class (INV-1).
      final settleTxns = (await txnsOf(
        rohan,
      )).where((t) => t.kind.name == 'settlement');
      expect(settleTxns.single.countsInAnalytics, false);
    },
  );

  test(
    'AC-13 rejected settlement voids the initiator optimistic entry',
    () async {
      final conn = await connect(asha, rohan);
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 6000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 3000),
          ParticipantShare(uid: 'rohan', amountMinor: 3000),
        ],
        payerAccount: acctOf(asha),
      );
      await writerFor(asha).recordSettlement(
        connection: conn,
        fromUid: rohan.uid,
        toUid: asha.uid,
        amountMinor: 3000,
        currency: 'INR',
        method: SettlementMethod.account,
        myAccount: acctOf(asha),
      );
      expect(await balanceOf(asha), -6000); // no entry while pending

      final pending = (await fetch(rohan)).settlements.single;
      await writerFor(rohan).rejectSettlement(pending);

      // Reconcile is a no-op for a rejected settlement — no phantom entry appears.
      await reconcile(asha);
      await reconcile(rohan);
      expect(await balanceOf(asha), -6000);
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 3000);
    },
  );

  test(
    'S2 netting across two directions → net ₹200 clears with a ₹200 payment',
    () async {
      final conn = await connect(asha, rohan);
      // Rohan paid ₹1000, Asha share ₹500.
      await writerFor(rohan).createSharedExpense(
        connection: conn,
        title: 'Groceries',
        currency: 'INR',
        totalMinor: 100000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'rohan', amountMinor: 50000),
          ParticipantShare(uid: 'asha', amountMinor: 50000),
        ],
        payerAccount: acctOf(rohan),
      );
      // Asha paid ₹1400, Rohan share ₹700.
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Trip',
        currency: 'INR',
        totalMinor: 140000,
        date: DateTime(2026, 1, 2),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 70000),
          ParticipantShare(uid: 'rohan', amountMinor: 70000),
        ],
        payerAccount: acctOf(asha),
      );
      // Net: Rohan owes Asha ₹200.
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 20000);

      // Rohan settles ₹200 → net zero.
      await writerFor(rohan).recordSettlement(
        connection: conn,
        fromUid: rohan.uid,
        toUid: asha.uid,
        amountMinor: 20000,
        currency: 'INR',
        method: SettlementMethod.outside,
      );
      final pending = (await fetch(asha)).settlements.single;
      await writerFor(
        asha,
      ).confirmSettlement(pending, method: SettlementMethod.outside);
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 0);
    },
  );

  test('S10 multi-currency stays as two independent balance rows', () async {
    final conn = await connect(asha, rohan);
    await writerFor(asha).createSharedExpense(
      connection: conn,
      title: 'Dinner',
      currency: 'INR',
      totalMinor: 5000,
      date: DateTime(2026, 1, 1),
      method: SplitMethod.exact,
      shares: const [
        ParticipantShare(uid: 'asha', amountMinor: 0),
        ParticipantShare(uid: 'rohan', amountMinor: 5000),
      ],
      payerAccount: acctOf(asha),
    );
    await writerFor(rohan).createSharedExpense(
      connection: conn,
      title: 'Hotel',
      currency: 'USD',
      totalMinor: 4000,
      date: DateTime(2026, 1, 3),
      method: SplitMethod.exact,
      shares: const [
        ParticipantShare(uid: 'rohan', amountMinor: 0),
        ParticipantShare(uid: 'asha', amountMinor: 4000),
      ],
      payerAccount: acctOf(rohan),
    );
    final b = bals(await fetch(asha), asha, rohan);
    expect(b.length, 2);
    expect(b.firstWhere((x) => x.currency == 'INR').netMinor, 5000);
    expect(b.firstWhere((x) => x.currency == 'USD').netMinor, -4000);
  });

  test(
    'F9/AC cancel reverts the balance and restores the payer account',
    () async {
      final conn = await connect(asha, rohan);
      final e = await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 13000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 10000),
          ParticipantShare(uid: 'rohan', amountMinor: 3000),
        ],
        payerAccount: acctOf(asha),
      );
      expect(await balanceOf(asha), -13000);
      await writerFor(asha).cancelSharedExpense(e);
      expect(await balanceOf(asha), 0); // account restored
      expect(
        bals(await fetch(asha), asha, rohan),
        isEmpty,
      ); // no active obligation
    },
  );

  group('in-place shared expense editing', () {
    test(
      'amount edit re-diffs balance by the delta and updates analytics share',
      () async {
        final conn = await connect(asha, rohan);
        final existing = await writerFor(asha).createSharedExpense(
          connection: conn,
          title: 'Weekend away',
          currency: 'INR',
          totalMinor: 29000,
          date: DateTime(2026, 1, 10),
          method: SplitMethod.exact,
          shares: const [
            ParticipantShare(uid: 'asha', amountMinor: 15000),
            ParticipantShare(uid: 'rohan', amountMinor: 14000),
          ],
          payerAccount: acctOf(asha),
          tagId: 'old-private-tag',
        );
        expect(await balanceOf(asha), -29000);

        await writerFor(asha).updateSharedExpense(
          existing: existing,
          title: 'Weekend trip',
          totalMinor: 26000,
          date: DateTime(2026, 1, 11),
          method: SplitMethod.exact,
          shares: const [
            ParticipantShare(uid: 'asha', amountMinor: 13000),
            ParticipantShare(uid: 'rohan', amountMinor: 13000),
          ],
          payerAccount: acctOf(asha),
          tagId: 'new-private-tag',
        );

        expect(await balanceOf(asha), -26000); // +3000, exactly the edit delta
        final stored = (await fetch(asha)).expenses.single;
        expect(stored.title, 'Weekend trip');
        expect(stored.totalMinor, 26000);
        expect(stored.date, DateTime(2026, 1, 11));
        expect(stored.tagId, isNull); // categories never enter the shared doc
        final payerEntry = (await txnsOf(asha)).single;
        expect(payerEntry.amountMinor, 26000);
        expect(payerEntry.personalShareMinor, 13000);
        expect(payerEntry.tagId, 'new-private-tag');
      },
    );

    test(
      'split-method edit stores new weights and preserves dispute state',
      () async {
        final conn = await connect(asha, rohan);
        final existing = await writerFor(asha).createSharedExpense(
          connection: conn,
          title: 'Stay',
          currency: 'INR',
          totalMinor: 12000,
          date: DateTime(2026, 2, 1),
          method: SplitMethod.equal,
          shares: const [
            ParticipantShare(uid: 'asha', amountMinor: 6000),
            ParticipantShare(
              uid: 'rohan',
              amountMinor: 6000,
              state: ShareState.disputed,
              disputeNote: 'Wrong split',
            ),
          ],
          payerAccount: acctOf(asha),
        );

        await writerFor(asha).updateSharedExpense(
          existing: existing,
          title: existing.title,
          totalMinor: 12000,
          date: existing.date,
          method: SplitMethod.ratio,
          shares: const [
            ParticipantShare(uid: 'asha', amountMinor: 8000, weight: 2),
            ParticipantShare(
              uid: 'rohan',
              amountMinor: 4000,
              weight: 1,
              state: ShareState.disputed,
              disputeNote: 'Wrong split',
            ),
          ],
          payerAccount: acctOf(asha),
        );

        final stored = (await fetch(asha)).expenses.single;
        expect(stored.splitMethod, SplitMethod.ratio);
        expect(stored.shareFor('asha')!.weight, 2);
        expect(stored.shareFor('rohan')!.amountMinor, 4000);
        expect(stored.shareFor('rohan')!.state, ShareState.disputed);
        expect(stored.shareFor('rohan')!.disputeNote, 'Wrong split');
        expect((await txnsOf(asha)).single.personalShareMinor, 8000);
        expect(await balanceOf(asha), -12000); // shares alone move no cash
      },
    );

    test('non-creator and cancelled expenses cannot be edited', () async {
      final conn = await connect(asha, rohan);
      final existing = await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 10000,
        date: DateTime(2026, 3, 1),
        method: SplitMethod.equal,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 5000),
          ParticipantShare(uid: 'rohan', amountMinor: 5000),
        ],
        payerAccount: acctOf(asha),
      );

      Future<SharedExpense> edit(SharedWriter writer, SharedExpense expense) =>
          writer.updateSharedExpense(
            existing: expense,
            title: expense.title,
            totalMinor: expense.totalMinor,
            date: expense.date,
            method: expense.splitMethod,
            shares: expense.shares,
            payerAccount: acctOf(asha),
          );

      await expectLater(edit(writerFor(rohan), existing), throwsStateError);
      await writerFor(asha).cancelSharedExpense(existing);
      final cancelled = (await fetch(asha)).expenses.single;
      await expectLater(edit(writerFor(asha), cancelled), throwsStateError);
      expect(await balanceOf(asha), 0);
    });

    test('edit hydration round-trips participant ratio math', () {
      final split = computeShares(
        totalMinor: 10001,
        method: SplitMethod.ratio,
        participants: const [
          SplitParticipant('asha', weight: 2),
          SplitParticipant('rohan', weight: 1),
        ],
        payerId: 'asha',
      );
      final expense = SharedExpense(
        id: 'se_hydrate',
        connectionId: 'asha_rohan',
        memberUids: const ['asha', 'rohan'],
        creatorId: 'asha',
        title: 'Ratio dinner',
        currency: 'INR',
        totalMinor: 10001,
        date: DateTime(2026, 4, 1),
        splitMethod: SplitMethod.ratio,
        shares: [
          ParticipantShare(
            uid: 'asha',
            amountMinor: split.shares['asha']!,
            weight: 2,
          ),
          ParticipantShare(
            uid: 'rohan',
            amountMinor: split.shares['rohan']!,
            weight: 1,
          ),
        ],
      );

      final hydrated = hydrateSharedExpense(expense, 'asha');
      final recomputed = computeShares(
        totalMinor: expense.totalMinor,
        method: expense.splitMethod,
        participants: [
          if (hydrated.payerIncluded)
            SplitParticipant(
              'asha',
              weight: hydrated.payerWeight,
              exactMinor: hydrated.payerExactMinor,
            ),
          SplitParticipant(
            'rohan',
            weight: hydrated.friendWeight,
            exactMinor: hydrated.friendExactMinor,
          ),
        ],
        payerId: 'asha',
      );
      expect(recomputed.shares, {
        for (final share in expense.shares) share.uid: share.amountMinor,
      });
    });
  });

  test(
    'pairwise balances are independent across friends (Meera vs Rohan)',
    () async {
      final rConn = await connect(asha, rohan);
      final mConn = await connect(asha, meera);
      await writerFor(asha).createSharedExpense(
        connection: rConn,
        title: 'R',
        currency: 'INR',
        totalMinor: 4000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 0),
          ParticipantShare(uid: 'rohan', amountMinor: 4000),
        ],
        payerAccount: acctOf(asha),
      );
      await writerFor(asha).createSharedExpense(
        connection: mConn,
        title: 'M',
        currency: 'INR',
        totalMinor: 6000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 0),
          ParticipantShare(uid: 'meera', amountMinor: 6000),
        ],
        payerAccount: acctOf(asha),
      );
      final l = await fetch(asha);
      expect(bals(l, asha, rohan).single.netMinor, 4000);
      expect(bals(l, asha, meera).single.netMinor, 6000);
      // Meera disputing her share leaves Rohan's untouched.
      final mExpense = (await fetch(meera)).expenses.single;
      await writerFor(meera).setShareDispute(mExpense, disputed: true);
      final l2 = await fetch(asha);
      expect(bals(l2, asha, rohan).single.netMinor, 4000);
      expect(bals(l2, asha, meera).single.netMinor, 0);
    },
  );

  group('participant share counts as their spend (phantom entry)', () {
    // Simulates a participant's next pull: book their own confirmed shares.
    Future<void> reconcileShares(_U u) async =>
        writerFor(u).reconcileMyShares((await fetch(u)).expenses);

    // The subset of a user's ledger that spending analytics attribute
    // (mirrors NetWorthSummary.from: skip non-counting kinds, sum share).
    Future<int> spendOf(_U u) async {
      var spend = 0;
      for (final t in await txnsOf(u)) {
        if (t.countsInAnalytics && t.kind == TransactionKind.expense) {
          spend += t.analyticsMinor;
        }
      }
      return spend;
    }

    Future<SharedExpense> dinner(Connection conn) =>
        writerFor(asha).createSharedExpense(
          connection: conn,
          title: 'Dinner',
          currency: 'INR',
          totalMinor: 13000,
          date: DateTime(2026, 1, 1),
          method: SplitMethod.exact,
          shares: const [
            ParticipantShare(uid: 'asha', amountMinor: 10000),
            ParticipantShare(uid: 'rohan', amountMinor: 3000),
          ],
          payerAccount: acctOf(asha),
          tagId: 'dining',
        );

    test(
      'booked at creation: account-less spend dated to the expense',
      () async {
        final conn = await connect(asha, rohan);
        await dinner(conn);
        await reconcileShares(rohan);

        final rTxn = (await txnsOf(rohan)).single;
        expect(rTxn.kind, TransactionKind.expense);
        expect(rTxn.amountMinor, 3000); // Rohan's ₹30 share
        expect(rTxn.analyticsMinor, 3000);
        expect(rTxn.source, isNull); // no account moved on Rohan's side
        expect(rTxn.destination, isNull);
        expect(rTxn.tagId, isNull); // creator's private tag is never inherited
        expect(rTxn.date, DateTime(2026, 1, 1)); // dinner date, not "now"
        expect(await balanceOf(rohan), 0); // balance untouched
        expect(await spendOf(rohan), 3000);
        // Idempotent: a second pull does not double-book.
        await reconcileShares(rohan);
        expect((await txnsOf(rohan)).length, 1);
      },
    );

    test(
      "each user's category is private and survives reconciliation",
      () async {
        final conn = await connect(asha, rohan);
        final expense = await dinner(conn);
        await reconcileShares(rohan);

        final payerTxn = (await txnsOf(asha)).single;
        final friendTxn = (await txnsOf(rohan)).single;
        expect(payerTxn.tagId, 'dining');
        expect(friendTxn.tagId, isNull);

        await TransactionWriter(
          db,
          FirestoreRefs(db, rohan.uid),
        ).updateTag(friendTxn, 'rohan-food');
        await reconcileShares(rohan);

        expect((await txnsOf(rohan)).single.tagId, 'rohan-food');
        final privateRow = await db
            .collection('users')
            .doc(rohan.uid)
            .collection('transactions')
            .doc(friendTxn.id)
            .get();
        expect(privateRow.data()!['tagIsPrivate'], isTrue);
        expect((await txnsOf(asha)).single.tagId, 'dining');
        expect((await fetch(asha)).expenses.single.id, expense.id);
        expect((await fetch(asha)).expenses.single.tagId, isNull);
      },
    );

    test('legacy inherited creator tag is cleared on the next pull', () async {
      final conn = await connect(asha, rohan);
      final expense = await dinner(conn);
      await reconcileShares(rohan);
      final friendTxn = (await txnsOf(rohan)).single;

      // Shape written by the previous app: creator tag on the shared document
      // and copied onto the participant row, with no private-tag marker.
      await db.collection('sharedExpenses').doc(expense.id).update({
        'tagId': 'dining',
      });
      await db
          .collection('users')
          .doc(rohan.uid)
          .collection('transactions')
          .doc(friendTxn.id)
          .update({'tagId': 'dining', 'tagIsPrivate': FieldValue.delete()});

      await reconcileShares(rohan);
      expect((await txnsOf(rohan)).single.tagId, isNull);
      final migrated = await db
          .collection('users')
          .doc(rohan.uid)
          .collection('transactions')
          .doc(friendTxn.id)
          .get();
      expect(migrated.data()!['tagIsPrivate'], isTrue);
    });

    test('dispute removes it from spend; withdraw restores it', () async {
      final conn = await connect(asha, rohan);
      await dinner(conn);
      await reconcileShares(rohan);
      expect(await spendOf(rohan), 3000);

      final e = (await fetch(rohan)).expenses.single;
      await writerFor(rohan).setShareDispute(e, disputed: true);
      await reconcileShares(rohan);
      expect(await spendOf(rohan), 0);

      await writerFor(rohan).setShareDispute(e, disputed: false);
      await reconcileShares(rohan);
      expect(await spendOf(rohan), 3000);
    });

    test('creator cancel removes the participant spend', () async {
      final conn = await connect(asha, rohan);
      final e = await dinner(conn);
      await reconcileShares(rohan);
      expect(await spendOf(rohan), 3000);

      await writerFor(asha).cancelSharedExpense(e);
      await reconcileShares(rohan);
      expect(await spendOf(rohan), 0);
    });

    test('payer is not double-booked by reconcile', () async {
      final conn = await connect(asha, rohan);
      await dinner(conn);
      await reconcileShares(asha); // creator: no phantom for own share
      final aTxns = await txnsOf(asha);
      expect(aTxns.length, 1); // only the inline t_se_ payer entry
      expect(await spendOf(asha), 10000); // Asha's ₹100 share, once
    });

    test(
      'settlement stays excluded — no double count with the phantom',
      () async {
        final conn = await connect(asha, rohan);
        await dinner(conn);
        await reconcileShares(rohan);
        // Rohan settles ₹30 from his bank; Asha confirms.
        await writerFor(rohan).recordSettlement(
          connection: conn,
          fromUid: rohan.uid,
          toUid: asha.uid,
          amountMinor: 3000,
          currency: 'INR',
          method: SettlementMethod.account,
          myAccount: acctOf(rohan),
        );
        final s = (await fetch(asha)).settlements.single;
        await writerFor(asha).confirmSettlement(s, myAccount: acctOf(asha));
        await reconcile(rohan); // writes Rohan's settlement cash entry

        // Cash: Rohan's account down ₹30. Spend: still only the ₹30 share, once.
        expect(await balanceOf(rohan), -3000);
        expect(await spendOf(rohan), 3000);
      },
    );
  });

  test(
    'convert-to-split: original expense replaced by a split, balance nets, no dupe',
    () async {
      final conn = await connect(asha, rohan);
      final txnWriter = TransactionWriter(db, FirestoreRefs(db, asha.uid));

      // A plain personal expense: Asha spends ₹130 from her account.
      final original = LedgerTransaction(
        id: 't_orig',
        kind: TransactionKind.expense,
        title: 'Dinner',
        amountMinor: 13000,
        date: DateTime(2026, 1, 1),
        source: acctOf(asha),
      );
      await txnWriter.create(original);
      expect(await balanceOf(asha), -13000);

      // Convert = create the shared expense, THEN delete the original — exactly
      // the order AddSharedExpenseScreen._save uses (create-then-delete, so a
      // failure can't lose the expense).
      await writerFor(asha).createSharedExpense(
        connection: conn,
        title: 'Dinner',
        currency: 'INR',
        totalMinor: 13000,
        date: DateTime(2026, 1, 1),
        method: SplitMethod.exact,
        shares: const [
          ParticipantShare(uid: 'asha', amountMinor: 10000),
          ParticipantShare(uid: 'rohan', amountMinor: 3000),
        ],
        payerAccount: acctOf(asha),
      );
      await txnWriter.delete(original);

      // Balance nets to the single split movement (original fully reversed).
      expect(await balanceOf(asha), -13000);
      // Only the shared-expense entry survives; the personal one is gone.
      final active = await txnsOf(asha);
      expect(active.length, 1);
      expect(active.single.sharedExpenseId, isNotNull);
      expect(active.single.analyticsMinor, 10000); // Asha's own share
      // Rohan owes Asha ₹30.
      expect(bals(await fetch(asha), asha, rohan).single.netMinor, 3000);
    },
  );
}

class _U {
  const _U(this.uid, this.name, this.email);
  final String uid;
  final String name;
  final String email;
}

/// Mirrors sharedLedgerProvider's queries for a given identity.
Future<SharedLedger> _fetch(
  FirebaseFirestore db,
  String uid,
  String email,
) async {
  final results = await Future.wait([
    db.collection('connections').where('memberUids', arrayContains: uid).get(),
    db
        .collection('sharedExpenses')
        .where('memberUids', arrayContains: uid)
        .get(),
    db.collection('settlements').where('memberUids', arrayContains: uid).get(),
    db
        .collection('invitations')
        .where('toEmailLower', isEqualTo: email.toLowerCase())
        .where('status', isEqualTo: 'pending')
        .get(),
    db.collection('invitations').where('fromUid', isEqualTo: uid).get(),
  ]);
  return SharedLedger(
    connections: [
      for (final d in results[0].docs) Connection.fromMap(d.id, d.data()),
    ]..removeWhere((c) => c.state == ConnectionState.removed),
    expenses: [
      for (final d in results[1].docs) SharedExpense.fromMap(d.id, d.data()),
    ],
    settlements: [
      for (final d in results[2].docs) Settlement.fromMap(d.id, d.data()),
    ],
    incomingInvites: [
      for (final d in results[3].docs) Invitation.fromMap(d.id, d.data()),
    ],
    sentInvites: [
      for (final d in results[4].docs) Invitation.fromMap(d.id, d.data()),
    ],
  );
}
