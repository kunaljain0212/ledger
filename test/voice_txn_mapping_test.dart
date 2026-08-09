import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/tag.dart';
import 'package:ledger/features/transactions/voice_capture_screen.dart';

LedgerRepository _repo() => InMemoryLedgerRepository(
      LedgerData.empty().copyWith(
        accounts: const [
          Account(id: 'a_hdfc', name: 'HDFC', type: AccountType.bank),
        ],
        subAccounts: const [
          SubAccount(id: 's_sav', accountId: 'a_hdfc', name: 'Savings'),
          SubAccount(id: 's_curr', accountId: 'a_hdfc', name: 'Current'),
        ],
        tags: const [
          Tag(id: 't_transport', name: 'Transport'),
          Tag(id: 'default_uncategorized', name: 'Misc', isDefault: true),
        ],
      ),
    );

void main() {
  test('maps a valid parse to an expense drawing from the named account', () {
    final txn = buildVoiceTransaction({
      'kind': 'expense',
      'amountMinor': 12000,
      'tagId': 't_transport',
      'subAccountId': 's_sav',
      'title': 'Auto ride',
      'confidence': 0.9,
    }, _repo());

    expect(txn.kind, TransactionKind.expense);
    expect(txn.amountMinor, 12000); // positive magnitude
    expect(txn.source?.subAccountId, 's_sav');
    expect(txn.destination, isNull);
    expect(txn.tagId, 't_transport');
    expect(txn.title, 'Auto ride');
  });

  test('income lands in destination, not source', () {
    final txn = buildVoiceTransaction({
      'kind': 'income',
      'amountMinor': 500000,
      'subAccountId': 's_sav',
      'title': 'Salary',
      'confidence': 0.8,
    }, _repo());

    expect(txn.destination?.subAccountId, 's_sav');
    expect(txn.source, isNull);
  });

  test('transfer maps both ends: source -> destination, no tag', () {
    final txn = buildVoiceTransaction({
      'kind': 'transfer',
      'amountMinor': 500000,
      'subAccountId': 's_sav',
      'toSubAccountId': 's_curr',
      'tagId': 't_transport', // ignored for transfers
      'title': 'Move to current',
      'confidence': 0.9,
    }, _repo());

    expect(txn.kind, TransactionKind.transfer);
    expect(txn.source?.subAccountId, 's_sav');
    expect(txn.destination?.subAccountId, 's_curr');
    expect(txn.tagId, isNull);
  });

  test('unknown account/tag ids are dropped so the form forces a pick', () {
    final txn = buildVoiceTransaction({
      'kind': 'expense',
      'amountMinor': 999,
      'tagId': 'nope',
      'subAccountId': 'nope',
      'title': 'Mystery',
      'confidence': 0.3,
    }, _repo());

    expect(txn.source, isNull);
    expect(txn.tagId, isNull);
  });

  test('negative or missing amount never flips sign; defaults are safe', () {
    final txn = buildVoiceTransaction({
      'kind': 'garbage',
      'amountMinor': -700,
      'confidence': 0.1,
    }, _repo());

    expect(txn.kind, TransactionKind.expense); // bad kind → expense
    expect(txn.amountMinor, 700); // abs magnitude
    expect(txn.currency, 'INR');
    expect(txn.title, TransactionKind.expense.label); // missing title → label
  });

  group('resolveSplitTarget', () {
    const live = {'c_rohan', 'c_amit'};

    test('returns the connection id for a matched split', () {
      expect(
        resolveSplitTarget(
            {'isSplit': true, 'connectionId': 'c_rohan'}, live),
        'c_rohan',
      );
    });

    test('null when not a split', () {
      expect(
        resolveSplitTarget(
            {'isSplit': false, 'connectionId': 'c_rohan'}, live),
        isNull,
      );
    });

    test('null when the friend is not a live connection', () {
      expect(
        resolveSplitTarget({'isSplit': true, 'connectionId': 'c_x'}, live),
        isNull,
      );
    });
  });

  group('isAutoCreatable', () {
    LedgerTransaction expense(
            {String sub = 's_sav',
            int amount = 12000,
            String kind = 'expense',
            String? tag = 't_transport'}) =>
        buildVoiceTransaction({
          'kind': kind,
          'amountMinor': amount,
          'subAccountId': sub,
          'tagId': ?tag,
          'title': 'x',
          'confidence': 0.9,
        }, _repo());

    test('confident + resolved account → auto-creates', () {
      expect(isAutoCreatable(expense(), 0.9), isTrue);
    });

    test('low confidence → review', () {
      expect(isAutoCreatable(expense(), 0.5), isFalse);
    });

    test('unresolved account (no source) → review', () {
      expect(isAutoCreatable(expense(sub: 'nope'), 0.95), isFalse);
    });

    test('zero amount → review', () {
      expect(isAutoCreatable(expense(amount: 0), 0.95), isFalse);
    });

    test('income with a resolved destination → auto-creates', () {
      expect(isAutoCreatable(expense(kind: 'income'), 0.9), isTrue);
    });

    test('uncategorized parse → review even when confident', () {
      expect(isAutoCreatable(expense(tag: null), 0.99), isFalse);
      expect(isAutoCreatable(expense(kind: 'income', tag: null), 0.99), isFalse);
    });

    test('transfer with only one account → review', () {
      expect(isAutoCreatable(expense(kind: 'transfer'), 0.99), isFalse);
    });

    test('transfer with two distinct accounts → auto-creates', () {
      final txn = buildVoiceTransaction({
        'kind': 'transfer',
        'amountMinor': 500000,
        'subAccountId': 's_sav',
        'toSubAccountId': 's_curr',
        'title': 'x',
        'confidence': 0.95,
      }, _repo());
      expect(isAutoCreatable(txn, 0.95), isTrue);
    });
  });

  group('suggested tag', () {
    Map<String, dynamic> parse({String? tagId, String? suggestion}) => {
          'kind': 'expense',
          'amountMinor': 12000,
          'tagId': tagId,
          'suggestedTagName': suggestion,
          'subAccountId': 's_sav',
          'title': 'Vet visit',
          'confidence': 0.95,
        };

    test('carries a new category when nothing matched', () {
      expect(voiceSuggestedTagName(parse(suggestion: 'Pet Care'), _repo()),
          'Pet Care');
    });

    test('a resolved tag wins over any suggestion', () {
      expect(
          voiceSuggestedTagName(
              parse(tagId: 't_transport', suggestion: 'Pet Care'), _repo()),
          isNull);
    });

    test('the Uncategorized placeholder still yields a suggestion', () {
      // Matched by its seeded id, so a renamed placeholder still counts.
      final json = parse(tagId: 'default_uncategorized', suggestion: 'Pet Care');
      expect(voiceSuggestedTagName(json, _repo()), 'Pet Care');
      // …and the draft is untagged, so it can never auto-save.
      final txn = buildVoiceTransaction(json, _repo());
      expect(txn.tagId, isNull);
      expect(isAutoCreatable(txn, 0.99), isFalse);
    });

    test('never proposes a category the user already has', () {
      expect(voiceSuggestedTagName(parse(suggestion: 'transport '), _repo()),
          isNull);
    });

    test('blank or absent suggestions are dropped', () {
      expect(voiceSuggestedTagName(parse(suggestion: '  '), _repo()), isNull);
      expect(voiceSuggestedTagName(parse(), _repo()), isNull);
    });
  });
}
