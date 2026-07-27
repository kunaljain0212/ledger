import '../domain/models/account.dart';
import '../domain/models/card_statement.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/models/recurring_rule.dart';
import '../domain/models/tag.dart';
import 'sample/sample_data.dart';

/// An immutable bundle of everything the ledger UI reads. Held by a Riverpod
/// notifier so that swapping the whole object (e.g. from a Firestore snapshot)
/// rebuilds dependents, while the [LedgerRepository] surface stays synchronous.
class LedgerData {
  const LedgerData({
    required this.accounts,
    required this.subAccounts,
    required this.tags,
    required this.transactions,
    this.recurringRules = const [],
    this.statements = const [],
    this.loaded = true,
    this.hasMoreTransactions = false,
  });

  final List<Account> accounts;
  final List<SubAccount> subAccounts;
  final List<Tag> tags;
  final List<LedgerTransaction> transactions;
  final List<RecurringRule> recurringRules;
  final List<CardStatement> statements;

  /// False until the first Firestore snapshot arrives (drives loading states).
  final bool loaded;

  /// True when the transaction window is capped and older rows remain unloaded,
  /// so the feature can offer real load-on-scroll paging.
  final bool hasMoreTransactions;

  /// Empty starting point used while Firestore loads, when signed in.
  factory LedgerData.empty() => const LedgerData(
        accounts: [],
        subAccounts: [],
        tags: [],
        transactions: [],
        loaded: false,
      );

  /// The design fixtures, used for local dev / tests when Firebase is absent.
  factory LedgerData.sample() => LedgerData(
        accounts: SampleData.accounts,
        subAccounts: SampleData.subAccounts,
        tags: SampleData.tags,
        transactions: SampleData.transactions,
        recurringRules: SampleData.recurringRules,
        statements: SampleData.statements,
      );

  LedgerData copyWith({
    List<Account>? accounts,
    List<SubAccount>? subAccounts,
    List<Tag>? tags,
    List<LedgerTransaction>? transactions,
    List<RecurringRule>? recurringRules,
    List<CardStatement>? statements,
    bool? loaded,
    bool? hasMoreTransactions,
  }) =>
      LedgerData(
        accounts: accounts ?? this.accounts,
        subAccounts: subAccounts ?? this.subAccounts,
        tags: tags ?? this.tags,
        transactions: transactions ?? this.transactions,
        recurringRules: recurringRules ?? this.recurringRules,
        statements: statements ?? this.statements,
        loaded: loaded ?? this.loaded,
        hasMoreTransactions: hasMoreTransactions ?? this.hasMoreTransactions,
      );
}
