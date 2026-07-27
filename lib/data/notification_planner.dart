/// Pure planning of the local reminders the app schedules on open. With the
/// Cloud Functions undeployed everything happens in-app, so late credit-card
/// fees are the real failure mode this covers:
/// - each unpaid statement's due date minus 3 days, and the due day itself;
/// - a single "recurring transactions awaiting review" nudge when the review
///   queue is non-empty.
///
/// All wall-clock times are Asia/Kolkata (the app's single calendar zone —
/// see `domain/recurrence.dart`); the notification service maps them onto the
/// `timezone` package's Asia/Kolkata location when actually scheduling.
library;

import '../core/money/money_formatter.dart';
import '../domain/enums.dart';
import '../domain/recurrence.dart';
import 'ledger_repository.dart';
import 'recurring_catchup.dart';

/// A reminder to be scheduled: a deterministic 31-bit id (so reschedules
/// replace, never duplicate) plus title/body and an IST wall-clock time.
class PlannedNotification {
  const PlannedNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.whenIst,
  });

  final int id;
  final String title;
  final String body;

  /// Wall-clock date+time in Asia/Kolkata.
  final DateTime whenIst;

  @override
  String toString() => 'PlannedNotification($id, $whenIst, $title)';
}

/// Local reminders fire at 09:00 IST — early enough to pay a card the same day.
const int kNotificationHourIst = 9;

/// Deterministic 31-bit notification id from a stable string key (FNV-1a,
/// masked positive so it fits the platforms' 32-bit signed int ids). Dart's
/// `String.hashCode` is not guaranteed stable across releases, so the hash is
/// spelled out here.
int notificationId(String key) {
  var hash = 0x811c9dc5;
  for (final unit in key.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash & 0x7FFFFFFF;
}

/// Id for the "due in 3 days" reminder of a statement.
int statementPreDueNotificationId(String statementId) =>
    notificationId('stmt_pre_$statementId');

/// Id for the due-day reminder of a statement.
int statementDueNotificationId(String statementId) =>
    notificationId('stmt_due_$statementId');

/// Id for the single recurring-review nudge.
final int recurringReviewNotificationId = notificationId('recurring_review');

/// The current wall-clock date+time in Asia/Kolkata (fixed +05:30, no DST),
/// returned as a zone-less DateTime so it compares against other planner
/// wall-clock values by calendar position, never by instant.
/// [now] is injectable for tests.
DateTime istNow([DateTime? now]) {
  final ist = (now ?? DateTime.now())
      .toUtc()
      .add(const Duration(hours: 5, minutes: 30));
  return DateTime(ist.year, ist.month, ist.day, ist.hour, ist.minute, ist.second);
}

/// Plans the full reminder set from the current ledger snapshot. Only
/// future-dated reminders are returned; everything else (already-due
/// statements the user will see on open, past nudges) is dropped.
List<PlannedNotification> planLedgerNotifications(
  LedgerRepository repo, {
  DateTime? now,
}) {
  final nowIst = istNow(now);
  final out = <PlannedNotification>[];

  // (a) Card statement due dates: minus 3 days + due day, unpaid only.
  for (final s in repo.statements) {
    final due = s.dueDate;
    if (due == null) continue;
    if (s.status(now: now ?? DateTime.now()) == StatementStatus.paid) continue;

    final card = repo.accountById(s.cardAccountId);
    final cardLabel = card?.card?.nickname ?? card?.name ?? 'Credit card';
    final remaining = MoneyFormatter.magnitude(s.remaining);

    final preDue = DateTime(due.year, due.month, due.day - 3, kNotificationHourIst);
    if (preDue.isAfter(nowIst)) {
      out.add(PlannedNotification(
        id: statementPreDueNotificationId(s.id),
        title: '$cardLabel payment due in 3 days',
        body: '$remaining due by ${isoDate(due)}. Pay early to avoid late fees.',
        whenIst: preDue,
      ));
    }
    final dueDay = DateTime(due.year, due.month, due.day, kNotificationHourIst);
    if (dueDay.isAfter(nowIst)) {
      out.add(PlannedNotification(
        id: statementDueNotificationId(s.id),
        title: '$cardLabel payment due today',
        body: '$remaining still unpaid. Pay today to avoid late fees.',
        whenIst: dueDay,
      ));
    }
  }

  // (b) Recurring review nudge: next 9:00 IST while the queue is non-empty.
  final queue = reviewQueue(
    repo.recurringRules,
    {for (final t in repo.transactions) t.id},
    recurrenceToday(now),
  );
  if (queue.isNotEmpty) {
    var nudge = DateTime(
        nowIst.year, nowIst.month, nowIst.day, kNotificationHourIst);
    if (!nudge.isAfter(nowIst)) {
      nudge = DateTime(
          nowIst.year, nowIst.month, nowIst.day + 1, kNotificationHourIst);
    }
    final n = queue.length;
    out.add(PlannedNotification(
      id: recurringReviewNotificationId,
      title: 'Recurring transactions awaiting review',
      body: n == 1
          ? '1 recurring transaction is waiting for your review.'
          : '$n recurring transactions are waiting for your review.',
      whenIst: nudge,
    ));
  }

  out.sort((a, b) => a.whenIst.compareTo(b.whenIst));
  return out;
}
