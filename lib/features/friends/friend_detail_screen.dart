import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/firestore/shared_writer.dart';
import '../../data/providers.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/shared/balance_math.dart';
import '../../domain/shared/shared_models.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import 'add_shared_expense_screen.dart';
import 'friend_activity_order.dart';
import 'friends_ui.dart';

/// Friend detail (PRD screen 5): net-first hierarchy — one big balance per
/// currency, then the activity timeline as supporting evidence. Settle up /
/// record payment, dispute, confirm/reject pending settlements.
class FriendDetailScreen extends ConsumerStatefulWidget {
  const FriendDetailScreen({super.key, required this.connectionId});
  final String connectionId;

  @override
  ConsumerState<FriendDetailScreen> createState() => _State();
}

class _State extends ConsumerState<FriendDetailScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.invalidate(sharedLedgerProvider));
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(sharedUserProvider);
    final async = ref.watch(sharedLedgerProvider);
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Any background refetch (entering the screen, or after an action)
            // is visible rather than silent, so numbers never appear to change
            // on their own.
            RefreshBar(active: async.isLoading),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.green,
                onRefresh: () => refreshSharedLedger(ref),
                child: async.when(
                  loading: () => const _DetailSkeleton(),
                  error: (e, _) => ListView(children: [
                    const SizedBox(height: 40),
                    Center(child: Text('$e')),
                  ]),
                  data: (ledger) {
                    final conn = ledger.connections
                        .where((c) => c.id == widget.connectionId)
                        .firstOrNull;
                    if (conn == null || me == null) {
                      return ListView(children: const [
                        SizedBox(height: 40),
                        Center(child: Text('Friend not found')),
                      ]);
                    }
                    return _loaded(context, ledger, conn, me);
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loaded(BuildContext context, SharedLedger ledger, Connection conn,
      SharedUser me) {
    final friendUid = conn.otherUid(me.uid);
    final friendName = conn.displayName(friendUid);
    final expenses = [
      for (final e in ledger.expenses)
        if (e.memberUids.contains(friendUid)) e,
    ]..sort((a, b) => b.date.compareTo(a.date));
    final settlements = [
      for (final s in ledger.settlements)
        if (s.memberUids.contains(friendUid)) s,
    ]..sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    final balances = friendBalances(
      myUid: me.uid,
      friendUid: friendUid,
      expenses: ledger.expenses,
      settlements: ledger.settlements,
    );
    final primary = balances.isEmpty
        ? FriendBalance(currency: Money.ledgerCurrency, netMinor: 0)
        : balances.first;

    final pendingForMe = settlements
        .where((s) => s.isPending && s.initiatorUid != me.uid)
        .toList();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 120),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: GestureDetector(
            onTap: () => context.canPop() ? context.pop() : context.go('/'),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Text('‹', style: TextStyle(fontSize: 17, height: 1, color: AppColors.green)),
              const SizedBox(width: 5),
              Text('Friends', style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.green)),
            ]),
          ),
        ),
        Row(children: [
          FriendAvatar(friendName, size: 46),
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(friendName, style: AppType.sans(18, weight: FontWeight.w600)),
              Text(conn.profileOf(friendUid)?.email ?? '',
                  style: AppType.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
        ]),
        const SizedBox(height: 18),
        _balanceHeader(context, balances, friendName, expenses, me),
        const SizedBox(height: 16),
        _actions(context, conn, me, friendUid, primary),
        if (pendingForMe.isNotEmpty) ...[
          const SizedBox(height: Insets.section),
          const SectionHeader('Awaiting your confirmation'),
          for (final s in pendingForMe) _pendingCard(context, conn, s, me, friendName),
        ],
        const SizedBox(height: Insets.section),
        const SectionHeader('Activity'),
        _activity(context, expenses, settlements, me, friendName),
      ],
    );
  }

  Widget _balanceHeader(
      BuildContext context,
      List<FriendBalance> balances,
      String friendName,
      List<SharedExpense> expenses,
      SharedUser me) {
    if (balances.isEmpty || balances.every((b) => b.isSettled && b.disputedMinor == 0 && b.pendingMinor == 0)) {
      return SurfaceCard(
        padding: const EdgeInsets.all(18),
        child: Text('All settled up', style: AppType.sans(15, weight: FontWeight.w600)),
      );
    }
    return SurfaceCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < balances.length; i++) ...[
            if (i > 0) const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(height: 1, color: AppColors.hairline)),
            BalanceLine(balances[i], friendName, large: i == 0),
            if (balances[i].disputedMinor != 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _reviewLine(
                    Money(balances[i].disputedMinor, currency: balances[i].currency),
                    onTap: () {
                      final expense = expenses.where((expense) =>
                          expense.currency == balances[i].currency &&
                          expense.shares.any((share) =>
                              share.state == ShareState.disputed)).firstOrNull;
                      if (expense != null) _openExpense(context, expense, me);
                    }),
              ),
            if (balances[i].pendingMinor != 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _subLine('Pending',
                    Money(balances[i].pendingMinor.abs(), currency: balances[i].currency),
                    AppColors.textSecondary, 'awaiting confirmation'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _subLine(String label, Money m, Color color, String note) => Row(children: [
        StatusChip(label, bg: AppColors.fill, fg: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text('${MoneyFormatter.magnitude(m)} · $note',
              style: AppType.sans(11.5, color: AppColors.textSecondary)),
        ),
      ]);

  Widget _reviewLine(Money amount, {required VoidCallback onTap}) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.button),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.amberTintBg,
            borderRadius: BorderRadius.circular(Radii.button),
          ),
          child: Row(children: [
            const Icon(Icons.error_outline, size: 18, color: AppColors.amberText),
            const SizedBox(width: 9),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Needs review',
                    style: AppType.sans(12,
                        weight: FontWeight.w600, color: AppColors.amberText)),
                const SizedBox(height: 2),
                Text('${MoneyFormatter.magnitude(amount)} excluded until resolved',
                    style: AppType.sans(10.5, color: AppColors.textSecondary)),
              ]),
            ),
            Text('Review ›',
                style: AppType.sans(11.5,
                    weight: FontWeight.w600, color: AppColors.amberText)),
          ]),
        ),
      );

  Widget _actions(BuildContext context, Connection conn, SharedUser me,
      String friendUid, FriendBalance primary) {
    final iOwe = primary.netMinor < 0;
    return Column(children: [
      Row(children: [
        Expanded(
          child: _btn(iOwe ? 'Settle up' : 'Record payment', primary: true, onTap: () {
            _openSettleSheet(context, conn, me, friendUid, primary, iAmDebtor: iOwe);
          }),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _btn('Add expense', primary: false, onTap: () {
            context.push('/friends/${conn.id}/add-expense');
          }),
        ),
      ]),
    ]);
  }

  Widget _btn(String label, {required bool primary, required VoidCallback onTap}) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: primary ? AppColors.inkCard : AppColors.surface,
            borderRadius: BorderRadius.circular(Radii.button),
            border: primary ? null : Border.all(color: AppColors.hairlineStrong),
          ),
          child: Text(label,
              style: AppType.sans(13,
                  weight: FontWeight.w600,
                  color: primary ? AppColors.textOnInk : AppColors.textPrimary)),
        ),
      );

  Widget _activity(BuildContext context, List<SharedExpense> expenses,
      List<Settlement> settlements, SharedUser me, String friendName) {
    final items = orderFriendActivity(expenses, settlements);
    if (items.isEmpty) {
      return SurfaceCard(
        padding: const EdgeInsets.all(16),
        child: Text('No shared activity yet',
            style: AppType.sans(12.5, color: AppColors.textSecondary)),
      );
    }
    return SurfaceCard(
      clip: true,
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (var i = 0; i < items.length; i++)
          Container(
            decoration: BoxDecoration(
                border: i != items.length - 1
                    ? const Border(bottom: BorderSide(color: AppColors.hairline))
                    : null),
            child: items[i].expense != null
                ? _expenseRow(context, items[i].expense!, me, friendName)
                : _settlementRow(items[i].settlement!, me, friendName),
          ),
      ]),
    );
  }

  Widget _expenseRow(BuildContext context, SharedExpense e, SharedUser me,
      String friendName) {
    final myShare = e.shareFor(me.uid);
    final iCreated = e.creatorId == me.uid;
    final cancelled = e.state == SharedExpenseState.cancelled;
    final disputed = myShare?.state == ShareState.disputed;
    final subtitle = iCreated
        ? 'You paid ${MoneyFormatter.magnitude(Money(e.totalMinor, currency: e.currency))}'
        : '$friendName paid ${MoneyFormatter.magnitude(Money(e.totalMinor, currency: e.currency))}';
    final myShareMoney = Money(myShare?.amountMinor ?? 0, currency: e.currency);

    return InkWell(
      // Opens the same detail screen as Activity. The sheet is a fallback for
      // the brief window before this device reconciles its personal row.
      onTap: cancelled ? null : () => _openExpense(context, e, me),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(e.title,
                      style: AppType.rowTitle.copyWith(
                          decoration: cancelled ? TextDecoration.lineThrough : null),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                if (disputed) ...[
                  const SizedBox(width: 6),
                  StatusChip('Disputed', bg: AppColors.amberTintBg, fg: AppColors.amberText),
                ],
                if (cancelled) ...[
                  const SizedBox(width: 6),
                  StatusChip('Cancelled', bg: AppColors.fill, fg: AppColors.textSecondary),
                ],
              ]),
              const SizedBox(height: 2),
              Text('$subtitle · your share ${MoneyFormatter.magnitude(myShareMoney)}',
                  style: AppType.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
          const Text('›', style: TextStyle(fontSize: 16, color: Color(0xFFC6C9BE))),
        ]),
      ),
    );
  }

  void _openExpense(
      BuildContext context, SharedExpense expense, SharedUser me) {
    final ledgerId = expense.creatorId == me.uid
        ? 't_se_${expense.id}'
        : 't_se_share_${expense.id}_${me.uid}';
    final hasLedgerRow = ref
        .read(ledgerRepositoryProvider)
        .transactions
        .any((transaction) => transaction.id == ledgerId);
    if (hasLedgerRow) {
      context.push('/txn/$ledgerId');
    } else {
      _openExpenseSheet(context, expense, me);
    }
  }

  Widget _settlementRow(Settlement s, SharedUser me, String friendName) {
    final iPaid = s.fromUid == me.uid;
    final label = iPaid
        ? 'You paid $friendName'
        : '$friendName paid you';
    final status = switch (s.state) {
      SettlementState.pending => 'Pending',
      SettlementState.confirmed => 'Settled',
      SettlementState.rejected => 'Rejected',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        Container(
          width: 32, height: 32, alignment: Alignment.center,
          decoration: BoxDecoration(
              color: AppColors.fill, borderRadius: BorderRadius.circular(9)),
          child: Text('↔', style: AppType.sans(15, color: AppColors.neutralFg)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: AppType.rowTitle),
            Text('${MoneyFormatter.magnitude(Money(s.amountMinor, currency: s.currency))} · $status',
                style: AppType.rowMeta),
          ]),
        ),
      ]),
    );
  }

  // ── Dispute / cancel sheet ─────────────────────────────────────────────────

  Future<void> _openExpenseSheet(
      BuildContext context, SharedExpense e, SharedUser me) async {
    final iCreated = e.creatorId == me.uid;
    final myShare = e.shareFor(me.uid);
    final disputed = myShare?.state == ShareState.disputed;
    final settleable = true; // no allocation tracking in R2 bare-min: disputes always allowed pre-settlement
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.canvas,
      barrierColor: AppColors.scrim,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) {
        final noteCtrl = TextEditingController();
        return Padding(
          padding: EdgeInsets.only(
              left: 20, right: 20, top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(e.title, style: AppType.sans(16, weight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('${MoneyFormatter.magnitude(Money(e.totalMinor, currency: e.currency))} · your share ${MoneyFormatter.magnitude(Money(myShare?.amountMinor ?? 0, currency: e.currency))}',
                style: AppType.sans(12.5, color: AppColors.textSecondary)),
            const SizedBox(height: 16),
            if (iCreated && e.isActive) ...[
              _sheetBtn('Edit expense', AppColors.green, () {
                Navigator.pop(ctx);
                context.push(
                  '/friends/${e.connectionId}/add-expense',
                  extra: SharedExpensePrefill(editing: e),
                );
              }),
              const SizedBox(height: 8),
              BusyButton(
                label: 'Cancel this expense',
                color: AppColors.terracotta,
                onTap: () async {
                  final ok = await showLedgerConfirm(
                    ctx,
                    title: 'Cancel this split?',
                    body:
                        'The expense is struck through for both of you, your balance with them is recalculated, and the payment leaves your spending.',
                    confirmLabel: 'Cancel split',
                    keepLabel: 'Keep it',
                  );
                  if (!ok) return;
                  await ref.read(sharedWriterProvider)!.cancelSharedExpense(e);
                  await refreshSharedLedger(ref);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ] else if (disputed) ...[
              Text('You flagged this. Withdraw to restore it to your balance and spending.',
                  style: AppType.sans(12, color: AppColors.textSecondary, height: 1.5)),
              const SizedBox(height: 14),
              BusyButton(
                label: 'Withdraw dispute',
                color: AppColors.green,
                onTap: () async {
                  await ref.read(sharedWriterProvider)!.setShareDispute(e, disputed: false);
                  await refreshSharedLedger(ref);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ] else if (settleable) ...[
              Text('Dispute removes your share from the balance and your spending until resolved.',
                  style: AppType.sans(12, color: AppColors.textSecondary, height: 1.5)),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                style: AppType.sans(14),
                decoration: InputDecoration(
                  hintText: 'Add a note (optional)',
                  filled: true, fillColor: AppColors.surface,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.field),
                      borderSide: const BorderSide(color: AppColors.hairline)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.field),
                      borderSide: const BorderSide(color: AppColors.hairline)),
                ),
              ),
              const SizedBox(height: 14),
              BusyButton(
                label: 'Dispute this share',
                color: AppColors.amber,
                onTap: () async {
                  await ref.read(sharedWriterProvider)!.setShareDispute(e,
                      disputed: true,
                      note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim());
                  await refreshSharedLedger(ref);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ],
          ]),
        );
      },
    );
  }

  // ── Settle sheet ────────────────────────────────────────────────────────────

  Future<void> _openSettleSheet(BuildContext context, Connection conn,
      SharedUser me, String friendUid, FriendBalance balance,
      {required bool iAmDebtor}) async {
    final repo = ref.read(ledgerRepositoryProvider);
    final amountCtrl = TextEditingController(
        text: balance.netMinor == 0 ? '' : (balance.netMinor.abs() / 100).toString());
    SettlementMethod method = SettlementMethod.account;
    AccountRef? account;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.canvas,
      barrierColor: AppColors.scrim,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        int amountMinor() {
          final v = double.tryParse(amountCtrl.text.trim());
          return v == null ? 0 : Money.fromMajor(v).minorUnits;
        }
        final needAccount = method != SettlementMethod.outside;
        final valid = amountMinor() > 0 && (!needAccount || account != null);
        // The "This clears" preview grows with the number of unsettled
        // expenses, so the form scrolls inside a capped height and the action
        // button stays pinned below it instead of being pushed off-screen.
        return Padding(
          padding: EdgeInsets.only(left: 20, right: 20, top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * .8),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(iAmDebtor ? 'Settle up' : 'Record payment received',
                style: AppType.sans(16, weight: FontWeight.w600)),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  TextField(
                    controller: amountCtrl,
                    autofocus: true,
                    onChanged: (_) => setSheet(() {}),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                    style: AppType.serif(30),
                    decoration: InputDecoration(
                      prefixText: '${MoneyFormatter.ledgerSymbol} ',
                      border: const UnderlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  for (final m in SettlementMethod.values)
                    _methodOption(m.label, method == m, () => setSheet(() => method = m)),
                  if (needAccount)
                    _sheetBtn(account?.label ?? (iAmDebtor ? 'Choose account to pay from' : 'Choose account received into'),
                        AppColors.surface, () async {
                      final a = await pickAccount(ctx, repo,
                          title: iAmDebtor ? 'Pay from' : 'Received into');
                      if (a != null) setSheet(() => account = a);
                    }, outline: true),
                  const SizedBox(height: 8),
                  _previewText(me.uid, friendUid, amountMinor(), iAmDebtor, conn),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            BusyButton(
              label: 'Record payment',
              color: AppColors.green,
              enabled: valid,
              onTap: () async {
                await ref.read(sharedWriterProvider)!.recordSettlement(
                      connection: conn,
                      fromUid: iAmDebtor ? me.uid : friendUid,
                      toUid: iAmDebtor ? friendUid : me.uid,
                      amountMinor: amountMinor(),
                      currency: balance.currency,
                      method: method,
                      myAccount: method == SettlementMethod.outside ? null : account,
                    );
                await refreshSharedLedger(ref);
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
            const SizedBox(height: 6),
            Text('The other person confirms before the balance updates.',
                style: AppType.sans(11, color: AppColors.textQuaternary)),
            ]),
          ),
        );
      }),
    );
  }

  Widget _previewText(String meUid, String friendUid, int amount, bool iAmDebtor,
      Connection conn) {
    if (amount <= 0) return const SizedBox.shrink();
    final ledger = ref.read(sharedLedgerProvider).valueOrNull;
    if (ledger == null) return const SizedBox.shrink();
    final payer = iAmDebtor ? meUid : friendUid;
    final allocs = previewAllocation(
      payerUid: payer,
      friendUid: iAmDebtor ? friendUid : meUid,
      amountMinor: amount,
      expenses: ledger.expenses.where((e) => e.memberUids.contains(friendUid)).toList(),
    );
    if (allocs.isEmpty) return const SizedBox.shrink();
    final byId = {for (final e in ledger.expenses) e.id: e.title};
    // Long histories produce dozens of allocations; the sheet only needs the
    // headline (how many expenses, how much) plus the first few lines.
    const maxLines = 3;
    final shown = allocs.take(maxLines).toList();
    final hidden = allocs.length - shown.length;
    final total = allocs.fold(0, (s, a) => s + a.amountMinor);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppColors.fill, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            'This clears ${MoneyFormatter.magnitude(Money(total))} across '
            '${allocs.length} expense${allocs.length == 1 ? '' : 's'}',
            style: AppType.sans(11, color: AppColors.textSecondary, weight: FontWeight.w600)),
        const SizedBox(height: 4),
        for (final a in shown)
          Text('${a.type == AllocationType.offset ? "Offset" : "Pays"} ${MoneyFormatter.magnitude(Money(a.amountMinor))} of ${byId[a.expenseId] ?? "expense"}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppType.sans(12, color: AppColors.textSecondary)),
        if (hidden > 0)
          Text('+$hidden more',
              style: AppType.sans(12, color: AppColors.textTertiary)),
      ]),
    );
  }

  // Rendered only for the confirmer (non-initiator), so buttons always show.
  Widget _pendingCard(BuildContext context, Connection conn, Settlement s,
      SharedUser me, String friendName) {
    final iPay = s.fromUid == me.uid; // "record payment received" by friend
    final amount = MoneyFormatter.magnitude(Money(s.amountMinor, currency: s.currency));
    return SurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            iPay
                ? '$friendName says you paid them $amount'
                : '$friendName recorded a $amount payment to you',
            style: AppType.rowTitle),
        const SizedBox(height: 4),
        Text('Confirm to update the balance, or reject.', style: AppType.rowMeta),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _btn('Confirm', primary: true, onTap: () => _confirm(context, conn, s, me))),
          const SizedBox(width: 8),
          Expanded(
            child: BusyButton(
              label: 'Reject',
              outline: true,
              fontSize: 13,
              onTap: () async {
                await ref.read(sharedWriterProvider)!.rejectSettlement(s);
                await refreshSharedLedger(ref);
              },
            ),
          ),
        ]),
      ]),
    );
  }

  Future<void> _confirm(BuildContext context, Connection conn, Settlement s,
      SharedUser me) async {
    final repo = ref.read(ledgerRepositoryProvider);
    SettlementMethod method = SettlementMethod.account;
    AccountRef? account;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.canvas,
      barrierColor: AppColors.scrim,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final iReceive = s.toUid == me.uid;
        final needAccount = method != SettlementMethod.outside;
        final valid = !needAccount || account != null;
        return Padding(
          padding: EdgeInsets.only(left: 20, right: 20, top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Confirm ${MoneyFormatter.magnitude(Money(s.amountMinor, currency: s.currency))}',
                style: AppType.sans(16, weight: FontWeight.w600)),
            const SizedBox(height: 12),
            for (final m in SettlementMethod.values)
              _methodOption(m.label, method == m, () => setSheet(() => method = m)),
            if (needAccount)
              _sheetBtn(account?.label ?? (iReceive ? 'Account received into' : 'Account paid from'),
                  AppColors.surface, () async {
                final a = await pickAccount(ctx, repo);
                if (a != null) setSheet(() => account = a);
              }, outline: true),
            const SizedBox(height: 14),
            BusyButton(
              label: 'Confirm payment',
              color: AppColors.green,
              enabled: valid,
              onTap: () async {
                await ref.read(sharedWriterProvider)!.confirmSettlement(s,
                    method: method,
                    myAccount: method == SettlementMethod.outside ? null : account);
                await refreshSharedLedger(ref);
                if (ctx.mounted) Navigator.pop(ctx);
              },
            ),
          ]),
        );
      }),
    );
  }

  Widget _methodOption(String label, bool selected, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(children: [
            Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                size: 20, color: selected ? AppColors.green : AppColors.textQuaternary),
            const SizedBox(width: 10),
            Text(label, style: AppType.sans(13.5)),
          ]),
        ),
      );

  Widget _sheetBtn(String label, Color color, VoidCallback onTap,
          {bool outline = false}) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: outline ? AppColors.surface : color,
            borderRadius: BorderRadius.circular(Radii.button),
            border: outline ? Border.all(color: AppColors.hairlineStrong) : null,
          ),
          child: Text(label,
              style: AppType.sans(13.5,
                  weight: FontWeight.w600,
                  color: outline ? AppColors.textPrimary : AppColors.textOnInk)),
        ),
      );
}

/// First-load placeholder: the same shapes the loaded screen uses, so the
/// layout doesn't jump when the real balances arrive.
class _DetailSkeleton extends StatelessWidget {
  const _DetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 120),
      children: [
        Row(children: [
          const ShimmerBox(width: 46, height: 46, radius: 23),
          const SizedBox(width: 13),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
            ShimmerBox(width: 130, height: 16),
            SizedBox(height: 6),
            ShimmerBox(width: 170, height: 12),
          ]),
        ]),
        const SizedBox(height: 18),
        SurfaceCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              ShimmerBox(width: 160, height: 24),
              SizedBox(height: 8),
              ShimmerBox(width: 110, height: 12),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(children: const [
          Expanded(child: ShimmerBox(width: double.infinity, height: 44, radius: Radii.button)),
          SizedBox(width: 8),
          Expanded(child: ShimmerBox(width: double.infinity, height: 44, radius: Radii.button)),
        ]),
        const SizedBox(height: Insets.section),
        const SectionHeader('Activity'),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: const ShimmerRows(rows: 4),
        ),
      ],
    );
  }
}
