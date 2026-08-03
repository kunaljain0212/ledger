import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../widgets/common.dart';
import '../../widgets/money_text.dart';

/// Grouped inventory of every place money or debt sits. Group subtotals never
/// mix assets with liabilities.
class AccountsScreen extends ConsumerStatefulWidget {
  const AccountsScreen({super.key, this.initialFilter = 'All'});

  final String initialFilter;

  @override
  ConsumerState<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends ConsumerState<AccountsScreen> {
  static const _filters = ['All', 'Bank & cash', 'Investments', 'Credit cards'];
  late String _filter = widget.initialFilter;
  String _query = '';
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _matches(Account a) {
    switch (_filter) {
      case 'Bank & cash':
        return a.type == AccountType.bank || a.type == AccountType.cash;
      case 'Investments':
        return a.type == AccountType.investment;
      case 'Credit cards':
        return a.type == AccountType.creditCard;
      default:
        return true;
    }
  }

  bool _queryMatch(Account a) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return a.name.toLowerCase().contains(q) ||
        a.type.label.toLowerCase().contains(q) ||
        (a.institution?.toLowerCase().contains(q) ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final accounts = repo.accounts.where((a) => _matches(a) && _queryMatch(a)).toList();

    final groups = <(String, bool, List<Account>)>[
      ('Bank & cash', false, accounts.where((a) => a.type == AccountType.bank || a.type == AccountType.cash).toList()),
      ('Investments', false, accounts.where((a) => a.type == AccountType.investment).toList()),
      ('Credit cards', true, accounts.where((a) => a.type == AccountType.creditCard).toList()),
      ('Other', false,
          accounts.where((a) => a.type == AccountType.otherAsset || a.type == AccountType.otherLiability).toList()),
    ].where((g) => g.$3.isNotEmpty).toList();

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 116),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('Accounts', style: AppType.screenTitle)),
                _AddButton(),
              ]),
              const SizedBox(height: 14),
              _SearchField(
                hint: 'Search accounts',
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 32,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _filters.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 7),
                  itemBuilder: (_, i) => LedgerChip(_filters[i],
                      selected: _filter == _filters[i],
                      onTap: () => setState(() => _filter = _filters[i])),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 18),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Container(
                padding: const EdgeInsets.all(20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(Radii.card),
                    border: Border.all(color: AppColors.hairline)),
                child: !repo.loaded
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green))
                    : Text(
                        _query.isNotEmpty ? 'No accounts match your search.' : 'No accounts yet.',
                        style: AppType.sans(12.5, color: AppColors.textTertiary)),
              ),
            ),
          for (final g in groups) ...[
            _Group(title: g.$1, isCard: g.$2, accounts: g.$3, repo: repo, hidden: hidden),
            const SizedBox(height: 18),
          ],
          if (repo.archivedAccounts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: _DashedTile(
                  label: 'Archived accounts (${repo.archivedAccounts.length})',
                  onTap: () => _showArchived(context, repo.archivedAccounts)),
            ),
        ],
      ),
    );
  }

  Future<void> _showArchived(BuildContext context, List<Account> archived) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.canvas,
      barrierColor: AppColors.scrim,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Insets.xl, 16, Insets.xl, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Archived accounts', style: AppType.sans(16, weight: FontWeight.w600)),
            const SizedBox(height: 12),
            for (final a in archived)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  GlyphBadge(glyph: a.initial, tone: a.colorTone, size: 32, fontSize: 13),
                  const SizedBox(width: 11),
                  Expanded(child: Text(a.name, style: AppType.rowTitle)),
                  GestureDetector(
                    onTap: () async {
                      await ref.read(accountWriterProvider)?.archive(a.id, archived: false);
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    child: Text('Restore',
                        style: AppType.sans(13, weight: FontWeight.w600, color: AppColors.green)),
                  ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group(
      {required this.title,
      required this.isCard,
      required this.accounts,
      required this.repo,
      required this.hidden});
  final String title;
  final bool isCard;
  final List<Account> accounts;
  final LedgerRepository repo;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    // Cards show the outstanding magnitude; asset groups sum signed balances so
    // an overdrawn account reduces the subtotal instead of inflating it.
    var total = 0;
    for (final a in accounts) {
      final bal = repo.accountBalance(a.id).minorUnits;
      total += isCard ? bal.abs() : bal;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text(title.toUpperCase(), style: AppType.overline)),
              Text(
                  '${isCard ? 'Outstanding ' : ''}${MoneyFormatter.signed(Money(total), hidden: hidden)}',
                  style: AppType.sans(11.5,
                      weight: FontWeight.w500,
                      color: AppColors.textSecondary,
                      numeric: true)),
            ],
          ),
        ),
        for (final a in accounts) ...[
          _AccountCard(account: a, repo: repo, hidden: hidden),
          const SizedBox(height: 9),
        ],
      ]),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.account, required this.repo, required this.hidden});
  final Account account;
  final LedgerRepository repo;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final subs = repo.subsOf(account.id).length;
    final bal = repo.accountBalance(account.id);
    final isCard = account.isCard;
    final limit = account.card?.limitMinor ?? 0;
    final outstanding = bal.minorUnits.abs();
    final util = (isCard && limit > 0) ? outstanding / limit : 0.0;

    return GestureDetector(
      onTap: () => isCard
          ? context.push('/card', extra: account.id)
          : context.push('/account/${account.id}'),
      child: SurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          GlyphBadge(glyph: account.initial, tone: account.colorTone),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(account.name, style: AppType.sans(14, weight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(
                  '${account.type.label} · ${isCard ? (account.card?.dueDay != null ? 'due ${account.card!.dueDay} of month' : 'card') : '$subs sub-account${subs == 1 ? '' : 's'}'}',
                  style: AppType.rowMeta),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            MoneyText(bal.abs,
                hidden: hidden,
                sign: SignMode.none,
                color: isCard ? AppColors.terracotta : AppColors.textPrimary,
                style: AppType.sans(14.5, weight: FontWeight.w600, numeric: true)),
            const SizedBox(height: 2),
            Text(isCard ? 'outstanding' : 'balance', style: AppType.sans(10.5, color: AppColors.textQuaternary)),
          ]),
        ]),
        if (isCard && limit > 0) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: util.clamp(0, 1),
              minHeight: 6,
              backgroundColor: AppColors.fill,
              color: util > .5 ? AppColors.terracotta : AppColors.amber,
            ),
          ),
          const SizedBox(height: 6),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Flexible(
              child: Text('${(util * 100).round()}% of ${MoneyFormatter.magnitude(Money(limit))} limit',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.sans(10.5, color: AppColors.textTertiary, numeric: true)),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text('${MoneyFormatter.magnitude(Money(limit - outstanding))} available',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: AppType.sans(10.5, color: AppColors.textTertiary, numeric: true)),
            ),
          ]),
        ],
      ]),
      ),
    );
  }
}

class _AddButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => context.push('/onboarding'),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: AppColors.inkCard, borderRadius: BorderRadius.circular(Radii.badge)),
        child: Text('+ Add',
            style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.textOnInk)),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.hint, required this.controller, required this.onChanged});
  final String hint;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.button),
          border: Border.all(color: AppColors.hairline)),
      child: Row(children: [
        const Icon(Icons.search, size: 16, color: AppColors.textQuaternary),
        const SizedBox(width: 9),
        Expanded(
          child: TextField(
            controller: controller,
            onChanged: onChanged,
            style: AppType.sans(13.5, weight: FontWeight.w500),
            cursorColor: AppColors.green,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: hint,
              hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary),
            ),
          ),
        ),
        if (controller.text.isNotEmpty)
          GestureDetector(
            onTap: () {
              controller.clear();
              onChanged('');
            },
            child: const Icon(Icons.close, size: 15, color: AppColors.textQuaternary),
          ),
      ]),
    );
  }
}

class _DashedTile extends StatelessWidget {
  const _DashedTile({required this.label, this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.field),
          border: Border.all(color: AppColors.hairlineStrong, style: BorderStyle.solid),
        ),
        child: Text(label,
            style: AppType.sans(12.5, weight: FontWeight.w500, color: AppColors.textSecondary)),
      ),
    );
  }
}
