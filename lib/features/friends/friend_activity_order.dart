import '../../domain/shared/shared_models.dart';

typedef FriendActivityItem = ({
  DateTime createdAt,
  String stableId,
  SharedExpense? expense,
  Settlement? settlement,
});

/// Interleaves expenses and settlements by creation time. The expense's
/// effective financial date stays unchanged, but a newly entered backdated
/// expense should still appear as the newest user action.
List<FriendActivityItem> orderFriendActivity(
  Iterable<SharedExpense> expenses,
  Iterable<Settlement> settlements,
) {
  final items = <FriendActivityItem>[
    for (final expense in expenses)
      (
        createdAt: expense.createdAt ?? expense.date,
        stableId: 'expense:${expense.id}',
        expense: expense,
        settlement: null,
      ),
    for (final settlement in settlements)
      (
        createdAt:
            settlement.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
        stableId: 'settlement:${settlement.id}',
        expense: null,
        settlement: settlement,
      ),
  ];
  items.sort((left, right) {
    final time = right.createdAt.compareTo(left.createdAt);
    return time != 0 ? time : right.stableId.compareTo(left.stableId);
  });
  return items;
}
