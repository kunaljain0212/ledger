import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/shared_providers.dart';
import 'package:ledger/data/firestore/shared_writer.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/shared/shared_models.dart' as shared;
import 'package:ledger/domain/shared/shared_models.dart'
    show ParticipantShare, ShareState, SharedExpense;
import 'package:ledger/domain/shared/split_math.dart';
import 'package:ledger/features/transactions/transaction_detail_screen.dart';

const _me = SharedUser(uid: 'me', name: 'Kunal Jain', email: 'me@x.com');

shared.Connection _connection() => const shared.Connection(
      id: 'ketan_me',
      memberUids: ['ketan', 'me'],
      profiles: {
        'me': (name: 'Kunal Jain', email: 'me@x.com'),
        'ketan': (name: 'Ketan Rao', email: 'ketan@x.com'),
      },
      state: shared.ConnectionState.active,
    );

SharedExpense _expense({
  String creator = 'ketan',
  ShareState myState = ShareState.confirmed,
  ShareState otherState = ShareState.confirmed,
  String? otherDisputeNote,
}) =>
    SharedExpense(
      id: 'x',
      connectionId: 'ketan_me',
      memberUids: const ['ketan', 'me'],
      creatorId: creator,
      title: 'Dinner — Goa trip',
      currency: 'INR',
      totalMinor: 360600,
      date: DateTime(2026, 7, 25),
      splitMethod: SplitMethod.equal,
      shares: [
        ParticipantShare(
          uid: 'ketan',
          amountMinor: 240400,
          state: otherState,
          disputeNote: otherDisputeNote,
        ),
        ParticipantShare(uid: 'me', amountMinor: 120200, state: myState),
      ],
      payerAccountLabel: creator == 'me' ? 'HDFC · Savings' : null,
    );

/// The participant's own ledger row: no account, amount is their share.
LedgerTransaction _shareTxn() => LedgerTransaction(
      id: 't_se_share_x_me',
      kind: TransactionKind.expense,
      title: 'Dinner — Goa trip',
      amountMinor: 120200,
      sharedExpenseId: 'x',
      date: DateTime(2026, 7, 25),
    );

/// The payer's own ledger row: full bill on the account, share recorded.
LedgerTransaction _payerTxn() => LedgerTransaction(
      id: 't_se_x',
      kind: TransactionKind.expense,
      title: 'Dinner — Goa trip',
      amountMinor: 360600,
      personalShareMinor: 120200,
      sharedExpenseId: 'x',
      date: DateTime(2026, 7, 25),
      source: const AccountRef(
          accountId: 'hdfc', subAccountId: 'sav', label: 'HDFC · Savings'),
    );

Future<void> _pump(
  WidgetTester tester, {
  required LedgerTransaction txn,
  required SharedExpense expense,
}) async {
  tester.view.physicalSize = const Size(430, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final repo = InMemoryLedgerRepository(LedgerData(
    accounts: const [
      Account(id: 'hdfc', name: 'HDFC', type: AccountType.bank)
    ],
    subAccounts: const [
      SubAccount(
          id: 'sav', accountId: 'hdfc', name: 'Savings', currentBalanceMinor: 500000)
    ],
    tags: const [],
    transactions: [txn],
  ));

  await tester.pumpWidget(ProviderScope(
    overrides: [
      ledgerRepositoryProvider.overrideWithValue(repo),
      sharedUserProvider.overrideWithValue(_me),
      sharedLedgerProvider.overrideWith((ref) => SharedLedger(
            connections: [_connection()],
            expenses: [expense],
            settlements: const [],
            incomingInvites: const [],
            sentInvites: const [],
          )),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: TransactionDetailScreen(txnId: txn.id),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a participant sees the whole bill, their share and no account move',
      (tester) async {
    await _pump(tester, txn: _shareTxn(), expense: _expense());

    expect(find.text('SPLIT EXPENSE'), findsOneWidget);
    // The hero is the full bill even though this row only holds the share.
    expect(find.text('₹3,606'), findsOneWidget);
    expect(find.text('Your share ₹1,202 of ₹3,606'), findsOneWidget);

    expect(find.text('Split 2 ways · equally'), findsOneWidget);
    expect(find.text('Ketan Rao paid the full bill · nothing left your accounts'),
        findsOneWidget);
    expect(find.text('paid the bill'), findsOneWidget);
    expect(find.text('your share'), findsOneWidget);
    expect(find.text('Your share is ₹1,202, paid by Ketan Rao'), findsOneWidget);

    // The old screen showed an empty balance effect, which read as "no effect".
    expect(find.textContaining('No account moved'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the payer sees what the bill cost them versus what is theirs',
      (tester) async {
    await _pump(tester,
        txn: _payerTxn(), expense: _expense(creator: 'me'));

    expect(find.text('You paid the full bill from HDFC · Savings'),
        findsOneWidget);
    // Never "total − your share": the figure is the other shares themselves.
    expect(find.text("₹2,404 of this bill is other people's shares"),
        findsOneWidget);
    expect(find.textContaining('only your own share counts'), findsOneWidget);
    expect(find.textContaining('No account moved'), findsNothing);
  });

  testWidgets('a disputed share is struck through and counted in nothing',
      (tester) async {
    await _pump(tester,
        txn: _shareTxn(),
        expense: _expense(myState: ShareState.disputed));

    expect(find.text('Your share is disputed — not counted'), findsOneWidget);
    expect(find.text('You disputed your share'), findsOneWidget);
    expect(find.text('you disputed this'), findsOneWidget);
    final amount = tester.widget<Text>(find.text('₹1,202'));
    expect(amount.style?.decoration, TextDecoration.lineThrough);
    expect(find.textContaining('Unchanged while your share is disputed'),
        findsOneWidget);
  });

  testWidgets('the payer sees when the other participant disputes their share',
      (tester) async {
    await _pump(
      tester,
      txn: _payerTxn(),
      expense: _expense(
        creator: 'me',
        otherState: ShareState.disputed,
        otherDisputeNote: 'I only had water',
      ),
    );

    expect(find.text('Ketan Rao disputed their ₹2,404 share'), findsOneWidget);
    expect(find.textContaining('excluded from the balance'), findsOneWidget);
    expect(find.textContaining('Reason: I only had water'), findsOneWidget);
  });

  testWidgets('a shared row still offers only the actions that exist',
      (tester) async {
    await _pump(tester, txn: _shareTxn(), expense: _expense());

    // Real writers back these two; nothing else is offered for a participant.
    expect(find.text('Dispute share'), findsOneWidget);
    expect(find.text('Duplicate'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(find.text('History'), findsNothing);
    expect(find.text('Remind who owes you'), findsNothing);
  });
}
