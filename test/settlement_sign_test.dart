import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';

// signedAmount must follow cash direction for a one-sided settlement:
// creditor (received, destination set) → positive; debtor (paid, source set) → negative.
void main() {
  const acct = AccountRef(accountId: 'a', subAccountId: 's');
  LedgerTransaction settle({AccountRef? source, AccountRef? destination}) =>
      LedgerTransaction(
        id: 't',
        kind: TransactionKind.settlement,
        title: 'Settlement',
        amountMinor: 300,
        currency: 'INR',
        date: DateTime(2026, 7, 29),
        source: source,
        destination: destination,
      );

  test('creditor settlement is positive', () {
    expect(settle(destination: acct).signedAmount.minorUnits, 300);
  });

  test('debtor settlement is negative', () {
    expect(settle(source: acct).signedAmount.minorUnits, -300);
  });
}
