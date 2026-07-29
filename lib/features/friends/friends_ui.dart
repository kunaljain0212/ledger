import 'package:flutter/material.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../data/ledger_repository.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/shared/balance_math.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

/// A round avatar for a friend, initials fallback (there are no photos in R2).
class FriendAvatar extends StatelessWidget {
  const FriendAvatar(this.name, {super.key, this.size = 38});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    return GlyphBadge(
      glyph: initial,
      tone: const [0xFFE4EAF6, 0xFF2A4A7C],
      size: size,
      fontSize: size * 0.42,
    );
  }
}

/// Direction-in-words balance, coloured *and* labelled (never colour alone):
/// "Rohan owes you ₹500" (green) / "You owe Rohan ₹200" (amber) / "Settled up".
class BalanceLine extends StatelessWidget {
  const BalanceLine(this.balance, this.friendName,
      {super.key, this.large = false});
  final FriendBalance balance;
  final String friendName;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final money = Money(balance.netMinor.abs(), currency: balance.currency);
    final (label, color) = switch (balance.netMinor) {
      > 0 => ('$friendName owes you', AppColors.green),
      < 0 => ('You owe $friendName', AppColors.amber),
      _ => ('Settled up', AppColors.textSecondary),
    };
    final amountStyle = large
        ? AppType.serif(34, color: color)
        : AppType.sans(15, weight: FontWeight.w600, color: color, numeric: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: AppType.sans(large ? 13 : 12,
                color: AppColors.textSecondary,
                weight: FontWeight.w500)),
        if (!balance.isSettled) ...[
          SizedBox(height: large ? 4 : 2),
          Text(MoneyFormatter.magnitude(money), style: amountStyle),
        ],
      ],
    );
  }
}

/// Picks one of the user's sub-accounts, returning its ref, via the shared
/// picker sheet. Returns null on cancel.
Future<AccountRef?> pickAccount(
  BuildContext context,
  LedgerRepository repo, {
  String title = 'Pay from',
}) async {
  final items = [
    for (final s in repo.subAccounts)
      if (!s.archived)
        PickerItem(
          id: s.id,
          label: repo.accountById(s.accountId)?.name ?? s.name,
          meta: s.name,
          glyph: (repo.accountById(s.accountId)?.name ?? s.name).isEmpty
              ? '?'
              : (repo.accountById(s.accountId)?.name ?? s.name)[0].toUpperCase(),
        ),
  ];
  final id = await showPickerSheet(context,
      title: title, searchHint: 'Search accounts', items: items);
  if (id == null) return null;
  final sub = repo.subById(id);
  if (sub == null) return null;
  final acct = repo.accountById(sub.accountId);
  return AccountRef(
    accountId: sub.accountId,
    subAccountId: sub.id,
    label: '${acct?.name ?? sub.name} · ${sub.name}',
  );
}
