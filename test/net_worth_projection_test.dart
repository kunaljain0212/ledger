import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/net_worth_projection.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';

const _account = AccountRef(accountId: 'bank', subAccountId: 'savings');

LedgerTransaction _credit(int month, int amount, {int day = 15}) =>
    LedgerTransaction(
      id: 'credit-$month-$day',
      kind: TransactionKind.income,
      title: 'Credit',
      amountMinor: amount,
      date: DateTime(2026, month, day),
      destination: _account,
    );

void main() {
  test(
    'projects the median completed-month change at three-month intervals',
    () {
      final result = projectNetWorth(
        currentMonth: DateTime(2026, 12),
        currentMinor: 100000,
        accountIds: const {'bank'},
        hasMoreTransactions: false,
        transactions: [
          _credit(5, 5000),
          _credit(6, 100),
          _credit(7, 200),
          _credit(8, 300),
          _credit(9, 400),
          _credit(10, 500),
          _credit(11, 50000),
          _credit(12, 100000),
          _credit(13, 50000),
          LedgerTransaction(
            id: 'correction',
            kind: TransactionKind.adjustment,
            title: 'Correction',
            amountMinor: 100000,
            date: DateTime(2026, 7, 20),
            destination: _account,
          ),
          LedgerTransaction(
            id: 'transfer',
            kind: TransactionKind.transfer,
            title: 'Move to another sub-account',
            amountMinor: 50000,
            date: DateTime(2026, 9, 20),
            source: _account,
            destination: const AccountRef(
              accountId: 'bank',
              subAccountId: 'fd',
            ),
          ),
        ],
      );

      // Median change is 350 minor units per month.
      expect(result.map((point) => point.amountMinor), [
        101050,
        102100,
        103150,
        104200,
      ]);
      expect(result.map((point) => point.month), [
        DateTime(2027, 3),
        DateTime(2027, 6),
        DateTime(2027, 9),
        DateTime(2027, 12),
      ]);
    },
  );

  test('does not treat months before the loaded history as zero growth', () {
    final result = projectNetWorth(
      currentMonth: DateTime(2026, 12),
      currentMinor: 100000,
      accountIds: const {'bank'},
      hasMoreTransactions: true,
      transactions: [_credit(10, 200), _credit(11, 1000)],
    );
    expect(result, isEmpty);
  });
}
