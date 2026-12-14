import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ledger/data/firestore/firebase_providers.dart';
import 'package:ledger/data/statement_transactions.dart';
import 'package:ledger/data/firestore/firestore_refs.dart';
import 'package:ledger/data/firestore/statement_reconciler.dart';
import 'package:ledger/data/firestore/statement_writer.dart';
import 'package:ledger/data/firestore/transaction_writer.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/card_statement.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/statement_reconciliation.dart';
import 'package:ledger/domain/statements.dart';

const _card = AccountRef(accountId: 'card', subAccountId: 'balance');
const _other = AccountRef(accountId: 'other', subAccountId: 'other-balance');
const _statementId = 'card_2026-11-15';
LedgerTransaction _entry(
  String id,
  int amount, {
  DateTime? date,
  TransactionKind kind = TransactionKind.expense,
  AccountRef account = _card,
  String? tagId,
}) => LedgerTransaction(
  id: id,
  kind: kind,
  title: id,
  amountMinor: amount,
  date: date ?? DateTime(2026, 12, 14, 23, 59),
  source: kind == TransactionKind.expense ? account : null,
  destination: kind == TransactionKind.refund || kind == TransactionKind.income
      ? account
      : null,
  tagId: tagId,
);

PlannedStatement _plan() => PlannedStatement(
  id: _statementId,
  cardAccountId: 'card',
  periodStart: DateTime(2026, 11, 15),
  periodEnd: DateTime(2026, 12, 14),
  statementDate: DateTime(2026, 12, 15),
  dueDate: DateTime(2027, 1, 2),
  statementMinor: 12000,
  openingMinor: 2000,
  includedTxnIds: const ['original'],
);

void main() {
  late FakeFirebaseFirestore db;
  late FirestoreRefs refs;
  late TransactionWriter writer;
  late StatementWriter statements;
  late StatementReconciler reconciler;
  Future<CardStatement> readStatement() async {
    final snap = await refs.cardStatements.doc(_statementId).get();
    return CardStatement.fromMap(snap.id, snap.data()!);
  }

  Future<int> balance() async =>
      (await refs.subAccounts('card').doc('balance').get()).get(
            'currentBalanceMinor',
          )
          as int;
  Future<void> generate() async {
    await writer.create(_entry('original', 10000, date: DateTime(2026, 12, 1)));
    await statements.create(_plan());
  }

  Future<void> unassigned(LedgerTransaction txn) =>
      refs.transactions.doc(txn.id).set({
        ...txn.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

  setUp(() async {
    db = FakeFirebaseFirestore();
    refs = FirestoreRefs(db, 'test-user');
    writer = TransactionWriter(db, refs);
    statements = StatementWriter(db, refs);
    reconciler = StatementReconciler(db, refs);
    for (final account in [_card, _other]) {
      await refs.accounts.doc(account.accountId).set({
        'name': account.accountId,
        'type': 'creditCard',
        'currency': 'INR',
        'card': {'statementDay': 15},
      });
      await refs.subAccounts(account.accountId).doc(account.subAccountId).set({
        'currentBalanceMinor': -2000,
        'openingBalanceMinor': -2000,
      });
    }
  });

  test(
    'save watches the deterministic cycle even before generation exists',
    () async {
      expect((await reconciler.candidatesFor(_entry('late', 4000))).ids, [
        _statementId,
      ]);
      expect(
        (await reconciler.candidatesFor(
          _entry('cut', 4000, date: DateTime(2026, 12, 15)),
        )).ids,
        ['card_2026-12-15'],
      );
      expect(
        (await reconciler.candidatesFor(
          _entry('january', 4000, date: DateTime(2027, 1, 14)),
        )).ids,
        ['card_2026-12-15'],
      );
    },
  );

  test('existing tagged cashback repairs the statement without moving money', () async {
    await generate();
    final cashback = _entry('cashback', 2000,
        kind: TransactionKind.income, tagId: 'rebates');
    await writer.create(cashback);
    await writer.create(_entry('other-income', 1000, kind: TransactionKind.income));
    await refs.tags.doc('rebates').set({'name': 'Cashback'});
    await reconciler.repairUnsettledStatements();
    await reconciler.repairUnsettledStatements();
    final saved = await readStatement();
    expect(saved.statementMinor, 10000);
    expect(saved.transactionIds, ['original', 'cashback']);
    expect(saved.paidMinor, 0);
    expect(await balance(), -9000);
    await writer.delete(cashback);
    expect((await readStatement()).statementMinor, 12000);
    expect(await balance(), -11000);
  });

  test(
    'a forgotten 14th purchase joins the statement cut on the 15th',
    () async {
      await generate();
      await writer.create(_entry('late', 4000));
      final statement = await readStatement();
      expect(statement.statementMinor, 16000);
      expect(statement.openingMinor, 2000);
      expect(statement.transactionIds, ['original', 'late']);
      expect(
        (await refs.transactions.doc('late').get()).get('statementId'),
        _statementId,
      );
      expect(await balance(), -16000);
      await writer.create(_entry('late', 4000));
      expect((await readStatement()).statementMinor, 16000);
      expect(await balance(), -16000);
    },
  );

  test(
    'partial payments, due date and opening balance survive a late entry',
    () async {
      await generate();
      await refs.cardStatements.doc(_statementId).update({'paidMinor': 5000});
      await writer.create(_entry('late', 4000));
      final statement = await readStatement();
      expect(statement.statementMinor, 16000);
      expect(statement.paidMinor, 5000);
      expect(statement.remaining.minorUnits, 11000);
      expect(statement.dueDate, DateTime(2027, 1, 2));
      expect(statement.openingMinor, 2000);
    },
  );

  test(
    'a backdated refund reduces the cycle total, not its payment allocation',
    () async {
      await generate();
      await refs.cardStatements.doc(_statementId).update({'paidMinor': 3000});
      await writer.create(_entry('refund', 2000, kind: TransactionKind.refund));
      expect((await readStatement()).statementMinor, 10000);
      expect((await readStatement()).paidMinor, 3000);
      expect(await balance(), -10000);
    },
  );

  test(
    'cut-day purchases and a different card do not enter the prior cycle',
    () async {
      await generate();
      await writer.create(
        _entry('new-cycle', 4000, date: DateTime(2026, 12, 15)),
      );
      await writer.create(_entry('other-card', 2000, account: _other));
      expect((await readStatement()).statementMinor, 12000);
      for (final id in ['new-cycle', 'other-card']) {
        expect(
          (await refs.transactions.doc(id).get()).get('statementId'),
          isNull,
        );
      }
    },
  );

  for (final closure in [
    {'paidMinor': 12000},
    {'paidMinor': 15000},
    {'markedPaid': true},
  ]) {
    test('settled statement stays closed: $closure', () async {
      await generate();
      await refs.cardStatements.doc(_statementId).update(closure);
      await writer.create(_entry('late', 4000));
      await reconciler.repairUnsettledStatements();
      expect((await readStatement()).statementMinor, 12000);
      expect(
        (await refs.transactions.doc('late').get()).get('statementId'),
        isNull,
      );
    });
  }

  test('zero-valued unpaid cycle can receive its first late charge', () async {
    final empty = PlannedStatement(
      id: _statementId,
      cardAccountId: 'card',
      periodStart: DateTime(2026, 11, 15),
      periodEnd: DateTime(2026, 12, 14),
      statementDate: DateTime(2026, 12, 15),
      dueDate: null,
      statementMinor: 0,
      includedTxnIds: const [],
    );
    await statements.create(empty);
    await writer.create(_entry('late', 4000));
    expect((await readStatement()).statementMinor, 4000);
    expect((await readStatement()).transactionIds, ['late']);
  });

  test(
    'repair finds old omissions from full history and runs idempotently',
    () async {
      await generate();
      await unassigned(_entry('previously-missed', 4000));
      // These newer entries would keep the backdated row outside a 200-row UI window.
      final batch = db.batch();
      for (var i = 0; i < 210; i++) {
        batch.set(
          refs.transactions.doc('newer-$i'),
          _entry('newer-$i', 1, date: DateTime(2026, 12, 16)).toMap(),
        );
      }
      await batch.commit();
      await reconciler.repairUnsettledStatements();
      await reconciler.repairUnsettledStatements();
      expect((await readStatement()).statementMinor, 16000);
      expect((await readStatement()).transactionIds, [
        'original',
        'previously-missed',
      ]);
      expect(
        (await refs.transactions.doc('previously-missed').get()).get(
          'statementId',
        ),
        _statementId,
      );
      // Repair updates statement membership only; it never applies balances again.
      expect(await balance(), -12000);
      final container = ProviderContainer(
        overrides: [firestoreRefsProvider.overrideWithValue(refs)],
      );
      addTearDown(container.dispose);
      final provider = statementTransactionsProvider(_statementId);
      container.listen(provider, (_, _) {});
      final members = await container.read(provider.future);
      expect(members.map((txn) => txn.id).toSet(), {
        'original',
        'previously-missed',
      });
    },
  );

  test(
    'repairs all pending refunds and charges together before deriving paid status',
    () async {
      await generate();
      await refs.cardStatements.doc(_statementId).update({'paidMinor': 10000});
      await unassigned(_entry('a-refund', 4000, kind: TransactionKind.refund));
      await unassigned(_entry('b-purchase', 5000));
      await unassigned(_entry('c-refund', 1000, kind: TransactionKind.refund));
      await reconciler.repairUnsettledStatements();
      final statement = await readStatement();
      expect(statement.statementMinor, 12000);
      expect(statement.paidMinor, 10000);
      expect(statement.transactionIds.toSet(), {
        'original',
        'a-refund',
        'b-purchase',
        'c-refund',
      });
    },
  );

  test(
    'repair relinks existing membership without counting it twice',
    () async {
      await generate();
      await refs.transactions.doc('original').update({'statementId': null});
      await reconciler.repairUnsettledStatements();
      expect((await readStatement()).statementMinor, 12000);
      expect(
        (await refs.transactions.doc('original').get()).get('statementId'),
        _statementId,
      );
    },
  );

  test(
    'undo/deletion uses saved linkage even when caller predates reconciliation',
    () async {
      await generate();
      final late = _entry('late', 4000);
      await writer.create(late);
      await writer.delete(late);
      await writer.delete(late);
      expect((await readStatement()).statementMinor, 12000);
      expect((await readStatement()).transactionIds, ['original']);
      expect(await balance(), -12000);
    },
  );

  test(
    'editing a date out of the cycle reverses its statement contribution',
    () async {
      await generate();
      final late = _entry('late', 4000);
      await writer.create(late);
      await writer.update(
        late,
        _entry('late', 6000, date: DateTime(2026, 12, 16)),
      );
      expect((await readStatement()).statementMinor, 12000);
      expect(
        (await refs.transactions.doc('late').get()).get('statementId'),
        isNull,
      );
      expect(await balance(), -18000);
    },
  );

  test(
    'a settled linked transaction cannot be edited/deleted by a stale caller',
    () async {
      await generate();
      final original = _entry('original', 10000, date: DateTime(2026, 12, 1));
      await refs.cardStatements.doc(_statementId).update({'paidMinor': 12000});
      await expectLater(writer.delete(original), throwsStateError);
      await expectLater(
        writer.update(original, _entry('original', 9000)),
        throwsStateError,
      );
      expect((await readStatement()).statementMinor, 12000);
      expect(await balance(), -12000);
      expect(
        (await refs.transactions.doc('original').get()).get('deleted'),
        false,
      );
    },
  );

  test('duplicate generation preserves existing payment allocations', () async {
    await generate();
    await refs.cardStatements.doc(_statementId).update({'paidMinor': 5000});
    await statements.create(_plan());
    expect((await readStatement()).paidMinor, 5000);
    expect((await readStatement()).statementMinor, 12000);
  });

  test(
    'generation rereads planned transactions rather than billing a deleted row',
    () async {
      await writer.create(_entry('original', 10000));
      await writer.delete(_entry('original', 10000));
      await statements.create(_plan());
      expect((await readStatement()).statementMinor, 2000);
      expect((await readStatement()).transactionIds, isEmpty);
    },
  );

  test('cycle membership uses inclusive local days across a short month', () {
    final february = CardStatement(
      id: 'feb',
      cardAccountId: 'card',
      periodStart: DateTime(2026, 1, 31),
      periodEnd: DateTime(2026, 2, 27),
      statementMinor: 0,
    );
    expect(
      belongsToStatement(
        february,
        _entry('end', 1, date: DateTime(2026, 2, 27, 23, 59)),
      ),
      true,
    );
    expect(
      belongsToStatement(
        february,
        _entry('cut', 1, date: DateTime(2026, 2, 28)),
      ),
      false,
    );
  });
}
