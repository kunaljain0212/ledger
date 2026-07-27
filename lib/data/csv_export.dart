/// Pure CSV serialisation of the ledger, used by the More → Export data flow.
///
/// Kept free of Flutter/platform imports so it is trivially unit-testable and
/// so the sign/format conventions live in exactly one place:
/// - dates are `yyyy-MM-dd` (the app's Asia/Kolkata calendar dates);
/// - amounts are major units (rupees) with 2 decimals;
/// - `amount` is the stored positive magnitude, `signed_amount` follows the
///   activity-list convention (expense/transfer/adjustment negative, income
///   and refund positive) via [LedgerTransaction.signedAmount].
library;

import '../domain/models/ledger_transaction.dart';
import '../domain/recurrence.dart' show isoDate;
import 'ledger_repository.dart';

/// RFC 4180-style field escaping: fields containing commas, quotes or line
/// breaks are quoted, with embedded quotes doubled.
String csvField(String? value) {
  final v = value ?? '';
  if (v.contains(',') || v.contains('"') || v.contains('\n') || v.contains('\r')) {
    return '"${v.replaceAll('"', '""')}"';
  }
  return v;
}

/// Minor units → major-unit string with exactly 2 decimals (`124500` → `1245.00`).
String csvAmount(int minorUnits) {
  final sign = minorUnits < 0 ? '-' : '';
  final abs = minorUnits.abs();
  return '$sign${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

String _csvLine(List<String?> fields) => fields.map(csvField).join(',');

/// Header for the transactions CSV, exposed for tests.
const List<String> kTransactionCsvHeader = [
  'date',
  'title',
  'description',
  'kind',
  'amount',
  'signed_amount',
  'currency',
  'source_account',
  'source_sub_account',
  'destination_account',
  'destination_sub_account',
  'tag',
  'recurring',
  'statement_id',
];

/// All (non-deleted) transactions as CSV, newest first — the repository's
/// natural ordering. Account/sub/tag names resolve to their *current* names,
/// falling back to the denormalised label captured at write time.
String transactionsCsv(LedgerRepository repo) {
  final buf = StringBuffer()..writeln(_csvLine(kTransactionCsvHeader));
  for (final t in repo.transactions) {
    buf.writeln(_csvLine([
      isoDate(t.date),
      t.title,
      t.description,
      t.kind.name,
      csvAmount(t.amountMinor),
      csvAmount(t.signedAmount.minorUnits),
      t.currency,
      _accountName(repo, t.source),
      _subName(repo, t.source),
      _accountName(repo, t.destination),
      _subName(repo, t.destination),
      repo.tagById(t.tagId)?.name,
      t.recurringRuleId != null ? 'yes' : 'no',
      t.statementId,
    ]));
  }
  return buf.toString();
}

String? _accountName(LedgerRepository repo, AccountRef? ref) {
  if (ref == null) return null;
  return repo.accountById(ref.accountId)?.name ?? ref.label;
}

String? _subName(LedgerRepository repo, AccountRef? ref) {
  if (ref == null) return null;
  return repo.subById(ref.subAccountId)?.name;
}

/// Header for the accounts CSV, exposed for tests.
const List<String> kAccountCsvHeader = [
  'account',
  'type',
  'institution',
  'sub_account',
  'balance',
  'currency',
  'archived',
];

/// One row per sub-account (balances live at the sub-account level; the
/// account total is their sum). Archived accounts/subs are included and
/// flagged so the export is a complete picture of real money.
String accountsCsv(LedgerRepository repo) {
  final buf = StringBuffer()..writeln(_csvLine(kAccountCsvHeader));
  for (final account in [...repo.accounts, ...repo.archivedAccounts]) {
    final subs = repo.subAccounts.where((s) => s.accountId == account.id);
    for (final s in subs) {
      buf.writeln(_csvLine([
        account.name,
        account.type.label,
        account.institution,
        s.name,
        csvAmount(s.currentBalanceMinor),
        s.currency,
        (account.archived || s.archived) ? 'yes' : 'no',
      ]));
    }
  }
  return buf.toString();
}
