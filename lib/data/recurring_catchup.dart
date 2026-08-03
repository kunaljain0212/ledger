import 'package:flutter/foundation.dart';

import '../domain/enums.dart';
import '../domain/models/ledger_transaction.dart';
import '../domain/models/recurring_rule.dart';
import '../domain/recurrence.dart';

/// I/O boundary for the catch-up run, so the planner can be unit-tested against
/// a fake. Implementations apply balance effects atomically and persist the
/// rule watermark (see `data/firestore/recurring_catchup_gateway.dart`).
abstract interface class RecurringCatchupGateway {
  /// Whether a transaction with [id] already exists (idempotency guard). Must
  /// see tombstoned/soft-deleted docs too, so a generated-then-deleted
  /// occurrence is never resurrected.
  Future<bool> transactionExists(String id);

  /// Creates [txn], applying its sub-account balance deltas atomically.
  Future<void> createTransaction(LedgerTransaction txn);

  /// Generates the shared expense a shared [rule] owes for [date], under the
  /// deterministic [sharedExpenseId] (so re-runs converge, not duplicate). The
  /// implementation recomputes per-participant shares and writes the SE doc plus
  /// the payer's `t_se_<sharedExpenseId>` ledger entry.
  Future<void> createSharedOccurrence(
    RecurringRule rule,
    String sharedExpenseId,
    DateTime date,
  );

  /// Advances the rule's `lastGeneratedAt` + `nextOccurrence`.
  Future<void> markRuleGenerated(
    String ruleId, {
    required DateTime lastGeneratedAt,
    required DateTime nextOccurrence,
  });
}

/// Why a rule produced no generated transactions.
enum SkipReason {
  /// Rule is not `enabled` (paused / ended / attention).
  notEnabled,

  /// Rule is `reviewBeforeAdding` — queued for manual approval, never auto-run.
  reviewRequired,

  /// A required source/destination sub-account is missing or archived.
  blockedAccount,

  /// Rule ran fine but nothing was due in the window.
  nothingDue,

  /// The rule threw while generating (e.g. failed writer validation); flagged
  /// rather than crashing the whole run.
  error,
}

/// Per-rule result of a catch-up run.
class RuleCatchupResult {
  const RuleCatchupResult(
    this.ruleId, {
    this.created = 0,
    this.skipped,
    this.error,
  });
  final String ruleId;

  /// Occurrences newly generated (excludes ones already present).
  final int created;

  /// Set when the rule generated nothing; null when [created] > 0.
  final SkipReason? skipped;

  /// The exception text when [skipped] == [SkipReason.error]; null otherwise.
  /// Kept out of user-facing copy; the catch block logs the raw value.
  final String? error;
}

/// Summary of a whole catch-up run.
class CatchupReport {
  const CatchupReport(this.results);
  final List<RuleCatchupResult> results;

  static const empty = CatchupReport([]);

  int get created => results.fold(0, (s, r) => s + r.created);

  /// Rules that need user-visible follow-up after catch-up. Raw exception text
  /// deliberately stays on [RuleCatchupResult.error] for logging/diagnostics;
  /// the UI maps these typed reasons to stable, friendly copy.
  List<({String ruleId, SkipReason reason})> get problems => [
    for (final r in results)
      if (r.skipped == SkipReason.error ||
          r.skipped == SkipReason.blockedAccount)
        (ruleId: r.ruleId, reason: r.skipped!),
  ];

  List<String> get blockedRuleIds => [
    for (final r in results)
      if (r.skipped == SkipReason.blockedAccount) r.ruleId,
  ];

  @override
  String toString() =>
      'CatchupReport(created=$created, rules=${results.length})';
}

/// Generates every occurrence a recurring rule owes between its last generation
/// and today, in order, idempotently and atomically.
///
/// **Single-device path.** This runs client-side on app open in place of the
/// `generateRecurring` Cloud Function (which needs the Blaze plan; the project
/// stays on Spark). Because each occurrence has a deterministic id
/// (`t_<ruleId>_<yyyy-MM-dd>`, see [occurrenceTransactionId]) shared with the
/// Cloud Function, it is safe if the function is ever deployed too — whichever
/// runs first wins and the other's existence check skips the duplicate. It is
/// NOT safe against two devices generating concurrently for the same instant,
/// but for a single user on one device the id keeps it correct.
class RecurringCatchupService {
  const RecurringCatchupService(this.gateway);
  final RecurringCatchupGateway gateway;

  /// Runs catch-up for [rules] up to [today] (a Kolkata calendar date; see
  /// [recurrenceToday]). [liveSubAccountIds] is the set of existing,
  /// non-archived sub-account ids — a rule whose source/destination is not in it
  /// is treated as blocked and skipped.
  Future<CatchupReport> run({
    required List<RecurringRule> rules,
    required Set<String> liveSubAccountIds,
    required DateTime today,
  }) async {
    final results = <RuleCatchupResult>[];
    for (final rule in rules) {
      results.add(await _runRule(rule, liveSubAccountIds, today));
    }
    return CatchupReport(results);
  }

  Future<RuleCatchupResult> _runRule(
    RecurringRule rule,
    Set<String> liveSubAccountIds,
    DateTime today,
  ) async {
    // Skip rules that must not auto-generate.
    if (rule.state != RecurringState.enabled) {
      return RuleCatchupResult(rule.id, skipped: SkipReason.notEnabled);
    }
    if (rule.mode != RecurringMode.automatic) {
      return RuleCatchupResult(rule.id, skipped: SkipReason.reviewRequired);
    }
    if (!_accountsLive(rule, liveSubAccountIds)) {
      return RuleCatchupResult(rule.id, skipped: SkipReason.blockedAccount);
    }
    // Custom intervals have no schedule the client can compute; never
    // auto-generate them (recurrence.dart would otherwise treat them as
    // monthly).
    if (rule.interval == RecurringInterval.custom) {
      return RuleCatchupResult(rule.id, skipped: SkipReason.nothingDue);
    }

    final due = plannedOccurrences(rule, today);
    if (due.isEmpty) {
      return RuleCatchupResult(rule.id, skipped: SkipReason.nothingDue);
    }

    try {
      var created = 0;
      DateTime? lastGenerated;
      for (final date in due) {
        // Shared rules generate a shared expense keyed on `t_se_<id>`; personal
        // rules a plain entry keyed on `t_<id>`. Distinct id spaces, same guard.
        final id = rule.isShared
            ? sharedOccurrenceTxnId(rule.id, date)
            : occurrenceTransactionId(rule.id, date);
        lastGenerated =
            date; // watermark advances even over already-present ids
        if (await gateway.transactionExists(id)) continue; // idempotent
        if (rule.isShared) {
          await gateway.createSharedOccurrence(
            rule,
            sharedOccurrenceId(rule.id, date),
            date,
          );
        } else {
          await gateway.createTransaction(_transactionFor(rule, id, date));
        }
        created++;
      }
      // Advance the rule watermark to the last date we accounted for, so the
      // next launch resumes strictly after it.
      if (lastGenerated != null) {
        await gateway.markRuleGenerated(
          rule.id,
          lastGeneratedAt: lastGenerated,
          nextOccurrence: nextOccurrence(
            lastGenerated,
            rule.interval,
            rule.anchorDay,
          ),
        );
      }
      return RuleCatchupResult(rule.id, created: created);
    } catch (e, st) {
      // One misconfigured rule must not abort the whole run. Keep the raw cause
      // in logs; the UI intentionally surfaces only friendly reason-based copy.
      if (kDebugMode) {
        debugPrint('[Ledger] recurring rule ${rule.id} failed: $e\n$st');
      }
      return RuleCatchupResult(
        rule.id,
        skipped: SkipReason.error,
        error: e.toString(),
      );
    }
  }

  /// A rule is runnable only if the sub-accounts it moves money through still
  /// exist and are not archived. Expense needs a source; income/refund need a
  /// destination; transfer needs both.
  bool _accountsLive(RecurringRule rule, Set<String> live) {
    bool ok(AccountRef? ref) => ref != null && live.contains(ref.subAccountId);
    switch (rule.kind) {
      case TransactionKind.expense:
        return ok(rule.source);
      case TransactionKind.income:
      case TransactionKind.refund:
        return ok(rule.destination);
      case TransactionKind.transfer:
        return ok(rule.source) && ok(rule.destination);
      case TransactionKind.adjustment:
      case TransactionKind.settlement:
        return ok(rule.destination);
    }
  }

  LedgerTransaction _transactionFor(
    RecurringRule rule,
    String id,
    DateTime date,
  ) => LedgerTransaction(
    id: id,
    kind: rule.kind,
    title: rule.title,
    amountMinor: rule.amountMinor,
    currency: rule.currency,
    date: date,
    source: rule.source,
    destination: rule.destination,
    tagId: rule.tagId,
    recurringRuleId: rule.id,
    creationSource: CreationSource.recurring,
  );
}

/// A recurring occurrence that is due but, because its rule is
/// `reviewBeforeAdding`, must be manually approved before a transaction is
/// created. Surfaced in the Recurring screen's review queue.
class ReviewOccurrence {
  const ReviewOccurrence(this.rule, this.date);
  final RecurringRule rule;
  final DateTime date;

  /// The deterministic id the approved transaction will get (idempotent).
  String get transactionId => occurrenceTransactionId(rule.id, date);
}

/// The oldest pending occurrence awaiting review for each enabled
/// `reviewBeforeAdding` rule, oldest date first. An occurrence whose generated
/// transaction id is already in [existingTxnIds] is treated as handled and
/// skipped. Only one occurrence per rule is surfaced at a time (approving or
/// dismissing it advances the rule so the next one appears).
List<ReviewOccurrence> reviewQueue(
  List<RecurringRule> rules,
  Set<String> existingTxnIds,
  DateTime today,
) {
  final out = <ReviewOccurrence>[];
  for (final rule in rules) {
    if (rule.mode != RecurringMode.reviewBeforeAdding) continue;
    if (rule.state != RecurringState.enabled) continue;
    // Shared rules are automatic-only; the review card would create a plain
    // personal entry, not a shared expense. Never surface them here.
    if (rule.isShared) continue;
    for (final date in plannedOccurrences(rule, today)) {
      if (existingTxnIds.contains(occurrenceTransactionId(rule.id, date))) {
        continue;
      }
      out.add(ReviewOccurrence(rule, date));
      break; // oldest pending only
    }
  }
  out.sort((a, b) => a.date.compareTo(b.date));
  return out;
}

/// The occurrence dates a rule owes in `(…, today]`, in order — the client
/// planner. Seed: if the rule has generated before, continue after
/// `lastGeneratedAt`; otherwise its first due date is the stored
/// `nextOccurrence`. Respects `endDate` and the runaway cap.
///
/// Kept as a free function so it can be unit-tested independently of the
/// gateway.
List<DateTime> plannedOccurrences(RecurringRule rule, DateTime today) {
  // Custom intervals have no computable schedule — plan nothing for them.
  if (rule.interval == RecurringInterval.custom) return const [];
  final end = dateOnly(today);
  final endDate = rule.endDate == null ? null : dateOnly(rule.endDate!);
  var cursor = rule.lastGeneratedAt != null
      ? nextOccurrence(rule.lastGeneratedAt!, rule.interval, rule.anchorDay)
      : dateOnly(rule.nextOccurrence);

  final out = <DateTime>[];
  var guard = 0;
  while (!cursor.isAfter(end) && guard < kMaxCatchupOccurrences) {
    if (endDate != null && cursor.isAfter(endDate)) break;
    out.add(cursor);
    cursor = nextOccurrence(cursor, rule.interval, rule.anchorDay);
    guard++;
  }
  return out;
}
