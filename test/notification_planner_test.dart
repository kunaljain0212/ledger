import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/notification_planner.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/card_statement.dart';
import 'package:ledger/domain/models/recurring_rule.dart';

void main() {
  // All test clocks are UTC instants; 12:00 UTC == 17:30 IST same day.
  final now = DateTime.utc(2026, 7, 20, 12);

  LedgerRepository repo({
    List<CardStatement> statements = const [],
    List<RecurringRule> rules = const [],
  }) =>
      InMemoryLedgerRepository(LedgerData(
        accounts: const [
          Account(
            id: 'card1',
            name: 'HDFC Regalia',
            type: AccountType.creditCard,
            card: CreditCardInfo(limitMinor: 20000000),
          ),
        ],
        subAccounts: const [],
        tags: const [],
        transactions: const [],
        statements: statements,
        recurringRules: rules,
      ));

  CardStatement statement({
    String id = 'stmt1',
    DateTime? dueDate,
    int paidMinor = 0,
    bool markedPaid = false,
  }) =>
      CardStatement(
        id: id,
        cardAccountId: 'card1',
        periodStart: DateTime(2026, 6, 16),
        periodEnd: DateTime(2026, 7, 15),
        statementMinor: 500000,
        paidMinor: paidMinor,
        markedPaid: markedPaid,
        dueDate: dueDate,
      );

  group('notificationId', () {
    test('is deterministic, positive and 31-bit', () {
      final a = notificationId('stmt_pre_abc');
      expect(a, notificationId('stmt_pre_abc'));
      expect(a, isNonNegative);
      expect(a, lessThanOrEqualTo(0x7FFFFFFF));
      expect(a, isNot(notificationId('stmt_due_abc')));
      expect(statementPreDueNotificationId('s1'),
          isNot(statementDueNotificationId('s1')));
    });
  });

  group('planLedgerNotifications', () {
    test('unpaid statement gets due-3d and due-day reminders at 9:00 IST', () {
      final plan = planLedgerNotifications(
        repo(statements: [statement(dueDate: DateTime(2026, 8, 5))]),
        now: now,
      );
      expect(plan, hasLength(2));
      expect(plan[0].id, statementPreDueNotificationId('stmt1'));
      expect(plan[0].whenIst, DateTime(2026, 8, 2, 9));
      expect(plan[0].title, contains('HDFC Regalia'));
      expect(plan[0].body, contains('₹5,000'));
      expect(plan[1].id, statementDueNotificationId('stmt1'));
      expect(plan[1].whenIst, DateTime(2026, 8, 5, 9));
    });

    test('fully paid or markedPaid statements schedule nothing', () {
      expect(
          planLedgerNotifications(
              repo(statements: [
                statement(dueDate: DateTime(2026, 8, 5), paidMinor: 500000)
              ]),
              now: now),
          isEmpty);
      expect(
          planLedgerNotifications(
              repo(statements: [
                statement(dueDate: DateTime(2026, 8, 5), markedPaid: true)
              ]),
              now: now),
          isEmpty);
    });

    test('past reminder moments are dropped, future ones kept', () {
      // Due 22 Jul: the pre-due moment (19 Jul 09:00 IST) is already past at
      // 20 Jul 17:30 IST, the due-day one (22 Jul 09:00 IST) is not.
      final plan = planLedgerNotifications(
        repo(statements: [statement(dueDate: DateTime(2026, 7, 22))]),
        now: now,
      );
      expect(plan, hasLength(1));
      expect(plan.single.id, statementDueNotificationId('stmt1'));
    });

    test('statements without a due date schedule nothing', () {
      expect(planLedgerNotifications(repo(statements: [statement()]), now: now),
          isEmpty);
    });

    test('non-empty review queue schedules the next-9:00 nudge', () {
      final rule = RecurringRule(
        id: 'rule1',
        kind: TransactionKind.expense,
        title: 'Rent',
        amountMinor: 2500000,
        mode: RecurringMode.reviewBeforeAdding,
        nextOccurrence: DateTime(2026, 7, 1),
      );
      final plan = planLedgerNotifications(repo(rules: [rule]), now: now);
      expect(plan, hasLength(1));
      expect(plan.single.id, recurringReviewNotificationId);
      // 17:30 IST is past 09:00, so the nudge lands tomorrow morning.
      expect(plan.single.whenIst, DateTime(2026, 7, 21, 9));

      // Before 09:00 IST (e.g. 02:00 UTC == 07:30 IST) it lands the same day.
      final early = planLedgerNotifications(repo(rules: [rule]),
          now: DateTime.utc(2026, 7, 20, 2));
      expect(early.single.whenIst, DateTime(2026, 7, 20, 9));
    });

    test('automatic rules do not trigger the review nudge', () {
      final rule = RecurringRule(
        id: 'rule1',
        kind: TransactionKind.expense,
        title: 'Rent',
        amountMinor: 2500000,
        nextOccurrence: DateTime(2026, 7, 1),
      );
      expect(planLedgerNotifications(repo(rules: [rule]), now: now), isEmpty);
    });
  });
}
