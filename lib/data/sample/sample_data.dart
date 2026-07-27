import '../../core/money/money.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/models/tag.dart';

/// Development fixtures mirroring the design reference exactly. These seed the
/// in-memory repository used for UI development; they must never be written to
/// a production user account (see docs/ROADMAP.md — replaced by the Firestore
/// adapter + real onboarding in later phases).
abstract final class SampleData {
  static int _r(num rupees) => Money.fromMajor(rupees).minorUnits;

  static final List<Account> accounts = [
    const Account(
      id: 'hdfc',
      name: 'HDFC Bank',
      type: AccountType.bank,
      colorTone: AppTone.bank,
      sortOrder: 0,
    ),
    const Account(
      id: 'icici',
      name: 'ICICI Bank',
      type: AccountType.bank,
      colorTone: AppTone.bankAlt,
      sortOrder: 1,
    ),
    const Account(
      id: 'cash',
      name: 'Cash Wallet',
      type: AccountType.cash,
      colorTone: AppTone.cash,
      sortOrder: 2,
    ),
    const Account(
      id: 'zerodha',
      name: 'Zerodha',
      type: AccountType.investment,
      colorTone: AppTone.invest,
      sortOrder: 3,
    ),
    const Account(
      id: 'groww',
      name: 'Groww',
      type: AccountType.investment,
      colorTone: AppTone.investAlt,
      sortOrder: 4,
    ),
    Account(
      id: 'iciciCard',
      name: 'ICICI Credit Card',
      type: AccountType.creditCard,
      colorTone: AppTone.bankAlt,
      sortOrder: 5,
      card: CreditCardInfo(
        limitMinor: _r(200000),
        statementDay: 18,
        dueDay: 5,
        last4: '4417',
        nickname: 'Amazon Pay',
      ),
    ),
    Account(
      id: 'amex',
      name: 'Amex Platinum Travel',
      type: AccountType.creditCard,
      colorTone: AppTone.cardAlt,
      sortOrder: 6,
      card: CreditCardInfo(limitMinor: _r(500000), statementDay: 21, dueDay: 22),
    ),
  ];

  static final List<SubAccount> subAccounts = [
    SubAccount(
        id: 'hdfc_sav',
        accountId: 'hdfc',
        name: 'Savings',
        currentBalanceMinor: _r(124500),
        metaLine: 'Updated 24 Jul'),
    SubAccount(
        id: 'hdfc_fd',
        accountId: 'hdfc',
        name: 'Fixed Deposit',
        currentBalanceMinor: _r(300000),
        metaLine: 'Matures 12 Mar 2027 · updated 18 Jul',
        sortOrder: 1),
    SubAccount(
        id: 'hdfc_sal',
        accountId: 'hdfc',
        name: 'Salary Account',
        currentBalanceMinor: _r(18200),
        metaLine: 'Updated 1 Jul',
        sortOrder: 2),
    SubAccount(
        id: 'icici_sav',
        accountId: 'icici',
        name: 'Savings',
        currentBalanceMinor: _r(68300)),
    SubAccount(
        id: 'cash_main',
        accountId: 'cash',
        name: 'Available Cash',
        currentBalanceMinor: _r(4250)),
    SubAccount(
        id: 'zer_stocks',
        accountId: 'zerodha',
        name: 'Stocks',
        currentBalanceMinor: _r(215000)),
    SubAccount(
        id: 'zer_cash',
        accountId: 'zerodha',
        name: 'Available Cash',
        currentBalanceMinor: _r(8400),
        sortOrder: 1),
    SubAccount(
        id: 'groww_mf',
        accountId: 'groww',
        name: 'Mutual Funds',
        currentBalanceMinor: _r(186500)),
    // Credit-card outstanding is modelled as a negative balance on a default sub.
    SubAccount(
        id: 'icici_card_bal',
        accountId: 'iciciCard',
        name: 'Outstanding',
        currentBalanceMinor: -_r(31450)),
    SubAccount(
        id: 'amex_bal',
        accountId: 'amex',
        name: 'Outstanding',
        currentBalanceMinor: -_r(84200)),
  ];

  static List<Tag> tags = Tag.seedDefaults();

  static String _tagId(String name) =>
      'default_${name.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '')}';

  static final DateTime _jul = DateTime(2026, 7);

  static final List<LedgerTransaction> transactions = [
    _txn('BigBasket Groceries', TransactionKind.expense, 2460, 26,
        src: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
        tag: 'Groceries'),
    _txn('Uber to office', TransactionKind.expense, 318, 26,
        src: _ref('iciciCard', 'icici_card_bal', 'ICICI Credit Card'),
        tag: 'Transport'),
    _txn('Electricity Bill', TransactionKind.expense, 1870, 25,
        src: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
        tag: 'Utilities & Bills'),
    _txn('Swiggy — dinner', TransactionKind.expense, 640, 25,
        src: _ref('iciciCard', 'icici_card_bal', 'ICICI Credit Card'),
        tag: 'Dining'),
    _txn('Myntra return refund', TransactionKind.refund, 1299, 21,
        dst: _ref('iciciCard', 'icici_card_bal', 'ICICI Credit Card'),
        tag: 'Shopping'),
    _txn('Credit card payment', TransactionKind.transfer, 18500, 21,
        src: _ref('hdfc', 'hdfc_sav', 'HDFC Savings'),
        dst: _ref('iciciCard', 'icici_card_bal', 'ICICI Card')),
    _txn('Transfer to Fixed Deposit', TransactionKind.transfer, 25000, 18,
        src: _ref('hdfc', 'hdfc_sav', 'HDFC Savings'),
        dst: _ref('hdfc', 'hdfc_fd', 'HDFC FD')),
    _txn('Savings balance correction', TransactionKind.adjustment, 320, 18,
        dst: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings')),
    _txn('Rent — Koramangala', TransactionKind.expense, 32000, 15,
        src: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
        tag: 'Rent & Housing'),
    _txn('July salary', TransactionKind.income, 120000, 1,
        dst: _ref('hdfc', 'hdfc_sal', 'HDFC Bank · Salary'),
        tag: 'Salary & Income'),
  ];

  static final DateTime _aug = DateTime(2026, 8);

  static final List<RecurringRule> recurringRules = [
    RecurringRule(
      id: 'rec_rent',
      kind: TransactionKind.expense,
      title: 'Rent — Koramangala',
      amountMinor: _r(32000),
      tagId: _tagId('Rent & Housing'),
      source: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
      anchorDay: 1,
      nextOccurrence: _aug,
      routeLabel: 'HDFC Bank · Savings → expense',
      mode: RecurringMode.automatic,
      reviewState: RecurrenceReviewState.auto,
    ),
    RecurringRule(
      id: 'rec_sip',
      kind: TransactionKind.transfer,
      title: 'SIP — Nifty 50 index',
      amountMinor: _r(15000),
      source: _ref('hdfc', 'hdfc_sav', 'HDFC Savings'),
      destination: _ref('groww', 'groww_mf', 'Groww · Mutual Funds'),
      anchorDay: 5,
      nextOccurrence: _aug.add(const Duration(days: 4)),
      routeLabel: 'HDFC Savings → Groww · Mutual Funds',
      mode: RecurringMode.reviewBeforeAdding,
      reviewState: RecurrenceReviewState.review,
      note:
          'HDFC Savings will be short by ₹2,100 on 5 Aug. Nothing is created automatically — you will be asked to confirm.',
    ),
    RecurringRule(
      id: 'rec_lic',
      kind: TransactionKind.expense,
      title: 'LIC premium',
      amountMinor: _r(4800),
      tagId: _tagId('Utilities & Bills'),
      source: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
      anchorDay: 31,
      nextOccurrence: DateTime(2026, 7, 31),
      routeLabel: 'HDFC Bank · Savings → expense',
      mode: RecurringMode.automatic,
      reviewState: RecurrenceReviewState.auto,
      note: 'Shorter months fall back to the last day — 28 Feb, 30 Apr, 30 Jun.',
    ),
    RecurringRule(
      id: 'rec_maid',
      kind: TransactionKind.expense,
      title: 'Maid salary',
      amountMinor: _r(4000),
      source: _ref('kotak', 'kotak_sav', 'Kotak Savings (archived)'),
      anchorDay: 3,
      nextOccurrence: _aug.add(const Duration(days: 2)),
      routeLabel: 'Kotak Savings (archived) → expense',
      mode: RecurringMode.automatic,
      state: RecurringState.attention,
      reviewState: RecurrenceReviewState.blocked,
      note:
          'The source account was archived on 14 Jul. Pick a new source or end the schedule — no entries are being created.',
    ),
    RecurringRule(
      id: 'rec_netflix',
      kind: TransactionKind.expense,
      title: 'Netflix',
      amountMinor: _r(649),
      tagId: _tagId('Entertainment'),
      source: _ref('iciciCard', 'icici_card_bal', 'ICICI Credit Card'),
      anchorDay: 12,
      nextOccurrence: _aug.add(const Duration(days: 11)),
      routeLabel: 'ICICI Credit Card → expense',
      mode: RecurringMode.automatic,
      reviewState: RecurrenceReviewState.auto,
    ),
    RecurringRule(
      id: 'rec_broadband',
      kind: TransactionKind.expense,
      title: 'Broadband — ACT Fibernet',
      amountMinor: _r(1180),
      tagId: _tagId('Utilities & Bills'),
      source: _ref('hdfc', 'hdfc_sav', 'HDFC Bank · Savings'),
      anchorDay: 28,
      nextOccurrence: _aug.add(const Duration(days: 27)),
      routeLabel: 'HDFC Bank · Savings → expense',
      mode: RecurringMode.automatic,
      state: RecurringState.paused,
      reviewState: RecurrenceReviewState.auto,
      note: 'Paused 12 Jul · monthly on 28th',
    ),
  ];

  static final List<CardStatement> statements = [
    CardStatement(
      id: 'icici_2026-06-19',
      cardAccountId: 'iciciCard',
      periodStart: DateTime(2026, 6, 19),
      periodEnd: DateTime(2026, 7, 18),
      statementMinor: _r(37770),
      paidMinor: _r(18500),
      dueDate: DateTime(2026, 8, 5),
      generatedAt: DateTime(2026, 7, 18),
      transactionIds: const [],
    ),
    CardStatement(
      id: 'icici_2026-05-19',
      cardAccountId: 'iciciCard',
      periodStart: DateTime(2026, 5, 19),
      periodEnd: DateTime(2026, 6, 18),
      statementMinor: _r(24180),
      paidMinor: _r(24180),
      dueDate: DateTime(2026, 7, 5),
      generatedAt: DateTime(2026, 6, 18),
    ),
    CardStatement(
      id: 'icici_2026-04-19',
      cardAccountId: 'iciciCard',
      periodStart: DateTime(2026, 4, 19),
      periodEnd: DateTime(2026, 5, 18),
      statementMinor: _r(41260),
      paidMinor: _r(41260),
      dueDate: DateTime(2026, 6, 5),
      generatedAt: DateTime(2026, 5, 18),
    ),
  ];

  static AccountRef _ref(String a, String s, String label) =>
      AccountRef(accountId: a, subAccountId: s, label: label);

  static LedgerTransaction _txn(
    String title,
    TransactionKind kind,
    num rupees,
    int day, {
    AccountRef? src,
    AccountRef? dst,
    String? tag,
  }) {
    return LedgerTransaction(
      id: 't_${title.hashCode.toUnsigned(20)}_$day',
      kind: kind,
      title: title,
      amountMinor: _r(rupees),
      date: _jul.add(Duration(days: day - 1)),
      source: src,
      destination: dst,
      tagId: tag == null ? null : _tagId(tag),
      createdAt: _jul.add(Duration(days: day - 1)),
    );
  }
}

/// Account/tag badge tones as ARGB int pairs `[bg, fg]`.
abstract final class AppTone {
  static const List<int> bank = [0xFFE4EAF6, 0xFF2A4A7C];
  static const List<int> bankAlt = [0xFFFBE7E2, 0xFF9C4630];
  static const List<int> cash = [0xFFEDECE6, 0xFF4C4F47];
  static const List<int> invest = [0xFFE7EEF9, 0xFF31558A];
  static const List<int> investAlt = [0xFFE6F1EA, 0xFF1F5D3F];
  static const List<int> cardAlt = [0xFFE3EAF0, 0xFF2C4655];
}
