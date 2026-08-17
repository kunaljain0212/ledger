import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/shared_providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/widgets/transaction_row.dart';

/// A payer's own split entry: full bill on the account, share recorded.
LedgerTransaction _payerTxn() => LedgerTransaction(
      id: 't_se_x',
      kind: TransactionKind.expense,
      title: 'Dinner — Goa trip',
      amountMinor: 360600,
      personalShareMinor: 120000,
      sharedExpenseId: 'x',
      date: DateTime(2026, 7, 25),
      tagId: 'dine',
      source: const AccountRef(
          accountId: 'hdfc', subAccountId: 'sav', label: 'HDFC · Savings'),
    );

/// A participant's share entry: no account, amount is the share itself.
LedgerTransaction _participantTxn() => LedgerTransaction(
      id: 't_se_share_x_me',
      kind: TransactionKind.expense,
      title: 'Dinner — Goa trip',
      amountMinor: 120200,
      sharedExpenseId: 'x',
      date: DateTime(2026, 7, 25),
      tagId: 'dine',
    );

SplitRowInfo _info({
  bool iPaid = true,
  int ways = 3,
  int bill = 360600,
  int myShare = 120000,
  bool disputed = false,
}) =>
    SplitRowInfo(
      payerName: iPaid ? 'You' : 'Ketan Rao',
      iPaid: iPaid,
      ways: ways,
      billTotalMinor: bill,
      myShareMinor: myShare,
      currency: 'INR',
      myShareDisputed: disputed,
    );

Future<void> _pumpRow(
  WidgetTester tester,
  LedgerTransaction txn, {
  SplitRowInfo? split,
  bool hidden = false,
  double textScale = 1,
  double width = 320, // iPhone SE logical width — the narrowest supported
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: TransactionRow(
              txn,
              hidden: hidden,
              split: split,
              flag: transactionFlag(txn, split: split),
              meta: transactionMeta(txn, 'Dining', split: split),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a payer row shows the fork badge, who paid and their own share',
      (tester) async {
    await _pumpRow(tester, _payerTxn(), split: _info());

    expect(find.byType(SplitBadge), findsOneWidget);
    expect(find.text('Dining · you paid ₹3,606 · 3 ways'), findsOneWidget);
    // The row amount is the bill; the sub-amount is the share — never the same
    // number twice.
    expect(find.text('−₹3,606'), findsOneWidget);
    expect(find.text('yours ₹1,200'), findsOneWidget);
    expect(find.text('3'), findsOneWidget); // participant count badge
    expect(tester.takeException(), isNull);
  });

  testWidgets("a participant row names the payer and the bill", (tester) async {
    await _pumpRow(tester, _participantTxn(), split: _info(iPaid: false, myShare: 120200));

    expect(find.text('Dining · Ketan paid ₹3,606 · 3 ways'), findsOneWidget);
    // The row amount is already the share, so the sub-amount names the bill.
    expect(find.text('of ₹3,606'), findsOneWidget);
    expect(find.textContaining('yours'), findsNothing);
  });

  testWidgets('owing the whole bill reads "all yours" and fills the bar',
      (tester) async {
    // A friend paid and this user owes 100%: there is no second share, so "1
    // ways" is nonsense, quoting the bill repeats the row amount, and a bar with
    // a gap in it says somebody else is on the split when nobody is.
    await _pumpRow(tester, _participantTxn(),
        split: _info(iPaid: false, ways: 1, bill: 120200, myShare: 120200));

    expect(find.text('Dining · Ketan paid · all yours'), findsOneWidget);
    expect(find.textContaining('ways'), findsNothing);
    expect(find.textContaining('of ₹'), findsNothing);
    expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        1.0);
  });

  testWidgets('a partial share still stops short of a full bar', (tester) async {
    await _pumpRow(tester, _participantTxn(),
        split: _info(iPaid: false, myShare: 120200));

    expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        lessThan(1.0));
  });

  testWidgets('a disputed share is struck through and labelled', (tester) async {
    await _pumpRow(tester, _participantTxn(),
        split: _info(iPaid: false, myShare: 120200, disputed: true));

    expect(find.text('DISPUTED'), findsOneWidget);
    expect(find.text('share disputed'), findsOneWidget);
    final amount = tester.widget<Text>(find.text('−₹1,202'));
    expect(amount.style?.decoration, TextDecoration.lineThrough);
  });

  testWidgets('a two-digit participant count is not clipped', (tester) async {
    await _pumpRow(tester, _payerTxn(), split: _info(ways: 11));

    expect(find.text('11'), findsOneWidget);
    expect(find.text('Dining · you paid ₹3,606 · 11 ways'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden-balance mode masks the amounts and drops the ratio bar',
      (tester) async {
    await _pumpRow(tester, _payerTxn(), split: _info(), hidden: true);

    // A visible ratio would leak the split even with the numbers masked.
    expect(find.byType(FractionallySizedBox), findsNothing);
    expect(find.text('yours ₹1,200'), findsNothing);
    expect(find.text('−₹3,606'), findsNothing);
  });

  testWidgets('at 200% text scale the row grows and drops the bar',
      (tester) async {
    await _pumpRow(tester, _payerTxn(), split: _info(), textScale: 2);

    expect(find.byType(FractionallySizedBox), findsNothing);
    expect(find.byType(SplitBadge), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the share ratio is drawn even before the shared pull lands',
      (tester) async {
    // No SplitRowInfo yet: glyph and title only, with the bar row reserved so
    // the layout does not shift when the figures arrive.
    await _pumpRow(tester, _payerTxn());
    final withoutInfo = tester.getSize(find.byType(TransactionRow));

    await _pumpRow(tester, _payerTxn(), split: _info());
    expect(tester.getSize(find.byType(TransactionRow)), withoutInfo);
  });

  testWidgets('a settlement row never gets the split treatment', (tester) async {
    final settlement = LedgerTransaction(
      id: 't_settle_1_me',
      kind: TransactionKind.settlement,
      title: 'Settled with Ketan',
      amountMinor: 120200,
      // Settlement rows carry a *settlement* id in this field.
      sharedExpenseId: 's1',
      date: DateTime(2026, 7, 26),
      source: const AccountRef(
          accountId: 'hdfc', subAccountId: 'sav', label: 'HDFC · Savings'),
    );
    await _pumpRow(tester, settlement, split: _info());

    expect(find.byType(SplitBadge), findsNothing);
    expect(find.byType(FractionallySizedBox), findsNothing);
    expect(find.textContaining('ways'), findsNothing);
  });

  testWidgets('a transfer names both sides and drops the redundant word',
      (tester) async {
    final transfer = LedgerTransaction(
      id: 'tr',
      kind: TransactionKind.transfer,
      title: 'Card payment',
      amountMinor: 250000,
      date: DateTime(2026, 7, 20),
      source: const AccountRef(
          accountId: 'hdfc', subAccountId: 'sav', label: 'HDFC · Savings'),
      destination: const AccountRef(
          accountId: 'icici', subAccountId: 'cc', label: 'ICICI · Credit Card'),
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: TransactionRow(transfer,
            meta: transactionMeta(transfer, null),
            flag: transactionFlag(transfer)),
      ),
    ));

    expect(find.text('HDFC · Savings → ICICI · Credit Card'), findsOneWidget);
  });

  testWidgets('a 7-figure amount and a 100-char title keep the money intact',
      (tester) async {
    final txn = LedgerTransaction(
      id: 't_se_big',
      kind: TransactionKind.expense,
      title: 'Villa in Alibaug for the long weekend with everyone from college '
          'and their partners and two dogs',
      amountMinor: 100000000,
      personalShareMinor: 25000000,
      sharedExpenseId: 'big',
      date: DateTime(2026, 7, 25),
      source: const AccountRef(
          accountId: 'hdfc', subAccountId: 'sav', label: 'HDFC · Savings'),
    );
    await _pumpRow(tester, txn,
        split: _info(bill: 100000000, myShare: 25000000));

    expect(tester.takeException(), isNull);
    // The row amount must render whole, not squeezed by the title or the
    // sub-amount: measure it against the text's own intrinsic width.
    final amount = find.text('−₹10,00,000');
    expect(amount, findsOneWidget);
    final rendered = tester.renderObject<RenderBox>(amount).size.width;
    final widget = tester.widget<Text>(amount);
    final painter = TextPainter(
      text: TextSpan(text: widget.data, style: widget.style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    expect(rendered, greaterThanOrEqualTo(painter.width - 0.5));
  });

  test('a zero share reads as not the user\'s expense', () {
    // Removed from the split but the record stays.
    expect(
      transactionMeta(_payerTxn(), 'Dining', split: _info(myShare: 0)),
      'Dining · you paid ₹3,606 · 3 ways',
    );
  });
}
