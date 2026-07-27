import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/csv_export.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/tag.dart';

void main() {
  group('csvField', () {
    test('passes plain values through and maps null to empty', () {
      expect(csvField('Groceries'), 'Groceries');
      expect(csvField(null), '');
    });

    test('quotes commas, quotes and newlines per RFC 4180', () {
      expect(csvField('Rent, July'), '"Rent, July"');
      expect(csvField('He said "hi"'), '"He said ""hi"""');
      expect(csvField('line1\nline2'), '"line1\nline2"');
    });
  });

  group('csvAmount', () {
    test('renders minor units as rupees with 2 decimals', () {
      expect(csvAmount(124500), '1245.00');
      expect(csvAmount(9), '0.09');
      expect(csvAmount(0), '0.00');
      expect(csvAmount(-350075), '-3500.75');
    });
  });

  group('transactionsCsv', () {
    LedgerRepository repo() => InMemoryLedgerRepository(LedgerData(
          accounts: const [
            Account(id: 'acc1', name: 'HDFC Bank', type: AccountType.bank),
          ],
          subAccounts: const [
            SubAccount(
                id: 'sub1',
                accountId: 'acc1',
                name: 'Savings',
                currentBalanceMinor: 500000),
          ],
          tags: const [Tag(id: 'tag1', name: 'Food')],
          transactions: [
            LedgerTransaction(
              id: 't1',
              kind: TransactionKind.expense,
              title: 'Lunch, with team',
              description: 'Team outing',
              amountMinor: 45050,
              date: DateTime(2026, 7, 20),
              source: const AccountRef(accountId: 'acc1', subAccountId: 'sub1'),
              tagId: 'tag1',
              recurringRuleId: 'rule1',
              statementId: 'stmt1',
            ),
            LedgerTransaction(
              id: 't2',
              kind: TransactionKind.income,
              title: 'Salary',
              amountMinor: 10000000,
              date: DateTime(2026, 7, 1),
              destination:
                  const AccountRef(accountId: 'acc1', subAccountId: 'sub1'),
            ),
          ],
        ));

    test('serialises header, resolution, signs and flags', () {
      final lines = transactionsCsv(repo()).trim().split('\n');
      expect(lines, hasLength(3));
      expect(lines.first, kTransactionCsvHeader.join(','));
      // Newest first: the expense (20 Jul) precedes the income (1 Jul).
      expect(
          lines[1],
          '2026-07-20,"Lunch, with team",Team outing,expense,450.50,-450.50,'
          'INR,HDFC Bank,Savings,,,Food,yes,stmt1');
      expect(lines[2],
          '2026-07-01,Salary,,income,100000.00,100000.00,INR,,,HDFC Bank,Savings,,no,');
    });

    test('accountsCsv lists one row per sub-account with balances', () {
      final lines = accountsCsv(repo()).trim().split('\n');
      expect(lines, hasLength(2));
      expect(lines.first, kAccountCsvHeader.join(','));
      expect(lines[1], 'HDFC Bank,Bank,,Savings,5000.00,INR,no');
    });
  });
}
